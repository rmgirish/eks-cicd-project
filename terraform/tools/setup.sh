#!/bin/bash
# ---------------------------------------------------------------------------
# One-time setup script for the Jenkins + SonarQube EC2 instance (Ubuntu 24.04).
# EC2 user data runs this file as root on the first boot.
# Output is saved in /var/log/cloud-init-output.log
# It installs every prerequisite from the project PDF and every pipeline tool.
# No secrets are in this file: the SonarQube database password is generated here
# on the server and stays in /opt/sonarqube/conf/sonar.properties (root-only).
# ---------------------------------------------------------------------------
set -euxo pipefail
export DEBIAN_FRONTEND=noninteractive

# ---- Pinned versions (checked December 2026) ----
NODE_VERSION="26.15.1"              # Active LTS
JENKINS_VERSION="2.580.3"           # LTS
SONARQUBE_VERSION="26.12.0.136340"  # Community Build
SONAR_SCANNER_VERSION="8.5.0.16571" # SonarScanner CLI
TRIVY_VERSION="0.77.0"
KUBECTL_VERSION="1.37.4"            # matches EKS 1.37
TERRAFORM_VERSION="1.17.3"
AWSCLI_VERSION="2.44.7"

# ---------- 1. Basic packages + Java 21 (needed by Jenkins and SonarQube) ----------
apt-get update -y
apt-get install -y \
  ca-certificates curl gnupg unzip tar xz-utils git jq openssl \
  postgresql postgresql-contrib openjdk-21-jdk-headless

# ---------- 2. Add 4 GB swap ----------
# Jenkins + SonarQube + a Docker build can use more than 8 GB RAM, so swap is a safety net.
if ! swapon --show | grep -q '/swapfile'; then
  fallocate -l 4G /swapfile
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  echo '/swapfile none swap sw 0 0' >> /etc/fstab
fi

# ---------- 3. Kernel limits for SonarQube (Elasticsearch) ----------
sysctl -w vm.max_map_count=524288
sysctl -w fs.file-max=131072
echo 'vm.max_map_count=524288' >> /etc/sysctl.conf
echo 'fs.file-max=131072' >> /etc/sysctl.conf

# ---------- 4. Node.js (official tarball, pinned) ----------
curl -fsSL "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" -o /tmp/node.tar.xz
tar -xJf /tmp/node.tar.xz -C /usr/local --strip-components=1
rm /tmp/node.tar.xz

# ---------- 5. Docker Engine (official Docker apt repository) ----------
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc
echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  > /etc/apt/sources.list.d/docker.list
apt-get update -y
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker

# ---------- 6. AWS CLI v2 ----------
curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64-${AWSCLI_VERSION}.zip" -o /tmp/awscliv2.zip
unzip -q /tmp/awscliv2.zip -d /tmp
/tmp/aws/install
rm -rf /tmp/awscliv2.zip /tmp/aws

# ---------- 7. kubectl ----------
curl -fsSL "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/amd64/kubectl" -o /usr/local/bin/kubectl
chmod +x /usr/local/bin/kubectl

# ---------- 8. Terraform ----------
curl -fsSL "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_amd64.zip" -o /tmp/terraform.zip
unzip -q -o /tmp/terraform.zip -d /usr/local/bin
chmod +x /usr/local/bin/terraform
rm /tmp/terraform.zip

# ---------- 9. Trivy ----------
curl -fsSL "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" -o /tmp/trivy.tar.gz
tar -xzf /tmp/trivy.tar.gz -C /usr/local/bin trivy
chmod +x /usr/local/bin/trivy
rm /tmp/trivy.tar.gz

# ---------- 10. SonarScanner CLI ----------
curl -fsSL "https://binaries.sonarsource.com/Distribution/sonar-scanner-cli/sonar-scanner-cli-${SONAR_SCANNER_VERSION}-linux-x64.zip" -o /tmp/sonar-scanner.zip
unzip -q /tmp/sonar-scanner.zip -d /opt
mv "/opt/sonar-scanner-${SONAR_SCANNER_VERSION}-linux-x64" /opt/sonar-scanner
ln -sf /opt/sonar-scanner/bin/sonar-scanner /usr/local/bin/sonar-scanner
rm /tmp/sonar-scanner.zip

# ---------- 11. Jenkins (pinned war file + systemd service) ----------
id -u jenkins >/dev/null 2>&1 || \
  useradd --system --home-dir /var/lib/jenkins --create-home --shell /usr/sbin/nologin jenkins
# Let the jenkins user run Docker commands.
usermod -aG docker jenkins

mkdir -p /opt/jenkins
curl -fsSL "https://get.jenkins.io/war-stable/${JENKINS_VERSION}/jenkins.war" -o /opt/jenkins/jenkins.war
chown -R jenkins:jenkins /var/lib/jenkins

cat > /etc/systemd/system/jenkins.service <<'EOF'
[Unit]
Description=Jenkins CI Server
After=network-online.target docker.service
Wants=network-online.target

[Service]
Type=simple
User=jenkins
Group=jenkins
Environment=JENKINS_HOME=/var/lib/jenkins
Environment=JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
ExecStart=/usr/bin/java -jar /opt/jenkins/jenkins.war --httpPort=8080
Restart=on-failure
RestartSec=10

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now jenkins

# ---------- 12. PostgreSQL database for SonarQube ----------
DB_PASSWORD="$(openssl rand -hex 16)"
sudo -u postgres psql -c "CREATE ROLE sonarqube LOGIN PASSWORD '${DB_PASSWORD}';"
sudo -u postgres psql -c "CREATE DATABASE sonarqube OWNER sonarqube;"

# ---------- 13. SonarQube Community Build (pinned zip + systemd service) ----------
id -u sonarqube >/dev/null 2>&1 || \
  useradd --system --home-dir /opt/sonarqube --shell /usr/sbin/nologin sonarqube

curl -fsSL "https://binaries.sonarsource.com/Distribution/sonarqube/sonarqube-${SONARQUBE_VERSION}.zip" -o /tmp/sonarqube.zip
unzip -q /tmp/sonarqube.zip -d /opt
mv "/opt/sonarqube-${SONARQUBE_VERSION}" /opt/sonarqube
rm /tmp/sonarqube.zip

# Point SonarQube to the local PostgreSQL database.
cat >> /opt/sonarqube/conf/sonar.properties <<EOF
sonar.jdbc.url=jdbc:postgresql://localhost:5432/sonarqube
sonar.jdbc.username=sonarqube
sonar.jdbc.password=${DB_PASSWORD}
EOF
chown -R sonarqube:sonarqube /opt/sonarqube
chmod 600 /opt/sonarqube/conf/sonar.properties

cat > /etc/systemd/system/sonarqube.service <<'EOF'
[Unit]
Description=SonarQube Community Build
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
Type=simple
User=sonarqube
Group=sonarqube
Environment=JAVA_HOME=/usr/lib/jvm/java-21-openjdk-amd64
ExecStart=/opt/sonarqube/bin/linux-x86-64/sonar.sh console
Restart=on-failure
RestartSec=10
LimitNOFILE=131072
LimitNPROC=8192
TimeoutStartSec=900

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable --now sonarqube

# ---------- 14. Quick check that the tools on PATH ----------
java -version
node --version
npm --version
docker --version
aws --version
kubectl version --client
terraform version
trivy --version
sonar-scanner --version

echo "SETUP DONE: Jenkins is on :8080 and SonarQube is on :9000 (wait ~3 minutes for SonarQube to start)."
