# End-to-End CI/CD Pipeline for a React App on Amazon EKS

Minor project: a React app is built, tested, scanned, containerized, and deployed to Amazon EKS by a Jenkins pipeline. All infrastructure is created with Terraform.

**Tools:** GitHub, Jenkins, Node.js, React, SonarQube, Trivy, Docker, Docker Hub, Terraform, AWS (VPC, EC2, IAM, EKS), Kubernetes, kubectl.

---

## 1. What is in this repository

```
.
├── app/                      React app (Vite) + Vitest tests + package-lock.json
├── Dockerfile                Multi-stage build -> unprivileged nginx on port 8080
├── nginx.conf                SPA routing + /health endpoint
├── .dockerignore
├── Jenkinsfile               Declarative pipeline (15 stages, rollback, scans)
├── sonar-project.properties  SonarQube settings + coverage report path
├── k8s/                      Namespace, Deployment (2 replicas), LoadBalancer Service
├── terraform/
│   ├── eks/                  VPC + EKS cluster + node group + Jenkins access entry
│   └── tools/                EC2 for Jenkins + SonarQube (IAM role, firewall, setup.sh)
└── README.md
```

Secrets are **not** in this repository:
- Docker Hub login -> Jenkins credential `dockerhub-credentials`
- SonarQube token -> Jenkins credential `sonarqube-token`
- AWS access -> IAM role attached to the Jenkins EC2 instance (no access keys)
- SonarQube database password -> generated on the EC2 at boot, stored only in `/opt/sonarqube/conf/sonar.properties`

---

## 2. Architecture

```mermaid
flowchart LR
    Dev[Developer] -->|git push| GH[GitHub repo]
    GH -->|webhook via tunnel, or poll| J[Jenkins on EC2]
    subgraph EC2["EC2 t3.large (8 GB RAM) - only your IP can connect"]
        J
        SQ[SonarQube + PostgreSQL]
    end
    J -->|npm ci + test + build| App[React app]
    J -->|sonar-scanner| SQ
    SQ -->|webhook to localhost:8080| J
    J -->|docker build + trivy scan + push| DH[Docker Hub]
    J -->|aws eks update-kubeconfig + kubectl apply| EKS
    subgraph AWS["AWS ap-south-1"]
        subgraph VPC["VPC 10.0.0.0/16 (2 AZs)"]
            PUB[Public subnets + NAT Gateway + IGW]
            PRIV[Private subnets]
            EKS[EKS cluster + managed node group]
            LB[LoadBalancer Service -> AWS CLB]
        end
    end
    EKS --> PRIV
    LB --> EKS
    User[User browser] --> LB
```

Pipeline flow:

```
Clean Workspace -> Checkout -> npm ci -> Unit Test -> Build -> SonarQube Scan -> Quality Gate
-> Docker Build -> Trivy Scan -> Docker Push -> Verify AWS CLI -> Connect to EKS -> Deploy
-> Verify Rollout -> Health Check (auto rollback on rollout/health failure)
```

---

## 3. Pinned versions (checked on 25 December 2026)

| Tool | Pinned version | Notes |
|---|---|---|
| EKS Kubernetes | `1.37` | Standard support until 1 Dec 2027 |
| Terraform | `1.17.3` | |
| AWS provider | `6.75.0` | |
| `terraform-aws-modules/vpc/aws` | `6.9.0` | |
| `terraform-aws-modules/eks/aws` | `21.31.0` | Uses v21 input names (`name`, `kubernetes_version`, `addons`, ...) |
| Jenkins | `2.580.3` LTS | Runs on Java 21 |
| SonarQube Community Build | `26.12.0.136340` | Uses local PostgreSQL 16 |
| SonarScanner CLI | `8.5.0.16571` | |
| Node.js | `26.15.1` | Active LTS until Apr 2029 |
| React / Vite | `19.3.1` / `8.4.6` | |
| Vitest / coverage-v8 | `5.1.2` / `5.1.2` | |
| Testing Library (react / jest-dom / user-event) | `16.3.3` / `8.0.0` / `14.6.15` | |
| jsdom | `31.3.0` | |
| nginx image | `nginx/nginx-unprivileged:1.30.9` | Old `nginxinc/` image is archived |
| Trivy | `0.77.0` | |
| AWS CLI v2 | `2.44.7` | |
| kubectl | `1.37.4` | Matches EKS 1.37 |
| Java | OpenJDK 21 | Needed by Jenkins and SonarQube |
| OS | Ubuntu 24.04 LTS AMI | Latest official Canonical AMI is looked up by Terraform |

Versions are pinned in: `app/package.json` + `app/package-lock.json`, `Dockerfile`, `terraform/*/versions.tf`, `terraform/eks/main.tf`, `terraform/tools/setup.sh`, `Jenkinsfile`.

---

## 4. Before you start

You need:
- An AWS account and AWS CLI configured on your laptop (`aws configure` with an admin user). **This project costs money while it runs** (see cost section).
- A Docker Hub account. Create a **public** repository named `react-eks-app` (public so EKS nodes can pull the image without a pull secret).
- A GitHub repository with this code (for example `https://github.com/rmgirish/eks-cicd-project`).
- Your current public IP in CIDR form (`x.x.x.x/32`). The default in `terraform/tools/variables.tf` is `223.178.85.107/32`; change it if your IP changes.

> If your Docker Hub username is not `rmgirish`, change `DOCKERHUB_USER` in the `Jenkinsfile` and recreate the Docker Hub repository with the same name `react-eks-app`.

---

## 5. Setup steps (in order)

### Step 1 - Create the Jenkins + SonarQube server (Terraform)

```bash
cd terraform/tools
terraform init
terraform plan          # review: 1 EC2, 1 EIP, 1 security group, 1 IAM role/profile. No NAT, no cluster yet.
terraform apply
```

This creates a `t3.large` (8 GiB RAM) Ubuntu 24.04 instance with a fixed Elastic IP. On first boot, `setup.sh` installs Docker, Node.js, Jenkins, SonarQube + PostgreSQL, Trivy, AWS CLI, kubectl, Terraform, and SonarScanner. Wait about 5 minutes, then check the log if needed:

```bash
ssh -i <your-key.pem> ubuntu@<elastic-ip>    # or use EC2 Instance Connect in the console
tail -f /var/log/cloud-init-output.log        # should end with "SETUP DONE"
```

Terraform outputs `jenkins_url` (port 8080) and `sonarqube_url` (port 9000). These ports are open **only to your IP**.

### Step 2 - Unlock Jenkins

1. Open `http://<elastic-ip>:8080`.
2. Get the initial admin password on the server:
   ```bash
   sudo cat /var/lib/jenkins/secrets/initialAdminPassword
   ```
3. Create the admin user. Install the plugins below.

**Jenkins plugins to install** (Manage Jenkins -> Plugins):

| Plugin ID | Why |
|---|---|
| `workflow-aggregator` (Pipeline) | Declarative pipeline support |
| `git` | Checkout from GitHub |
| `github` | GitHub webhook trigger |
| `sonarqube` (SonarQube Scanner) | `withSonarQubeEnv` and `waitForQualityGate` |
| `credentials-binding` | Inject Docker Hub and SonarQube secrets |
| `ws-cleanup` | `cleanWs()` stage |
| `docker-workflow` (Docker Pipeline) | Optional; the pipeline calls `docker` with `sh`, but this plugin is handy |

Restart Jenkins after installation: `sudo systemctl restart jenkins`.

### Step 3 - Configure SonarQube

1. Open `http://<elastic-ip>:9000`. Log in as `admin` / `admin`, then set a new password (save it).
2. Create the project: Projects -> Create project -> Manual -> Project key `react-eks-app`, display name `React EKS App`. Use the default **Sonar way** quality gate.
3. Create a token: My Account -> Security -> Generate token, name `jenkins-token`, copy it once.
4. Add the webhook: Administration -> Configuration -> Webhooks -> Create:
   - Name: `jenkins`
   - URL: `http://localhost:8080/sonarqube-webhook/`
   - Why localhost works: SonarQube and Jenkins run on the **same EC2**. SonarQube calls Jenkins over the local loopback interface, so the firewall never sees it.

### Step 4 - Add Jenkins credentials

Manage Jenkins -> Credentials -> System -> Global credentials -> Add Credentials:

| Credential ID | Kind | Value |
|---|---|---|
| `dockerhub-credentials` | Username with password | Docker Hub username + access token (or password) |
| `sonarqube-token` | Secret text | The SonarQube token from Step 3 |

There is **no AWS credential in Jenkins**. The pipeline uses the IAM role attached to the EC2 instance (`aws sts get-caller-identity` shows that role).

### Step 5 - Connect Jenkins to SonarQube and GitHub

1. Manage Jenkins -> System -> **SonarQube servers**:
   - Name: `sonarqube` (must match `SONAR_SERVER_NAME` in the Jenkinsfile)
   - Server URL: `http://localhost:9000`
   - Credentials: `sonarqube-token`
   - Tick **Enable injection of SonarQube server configuration as build environment variables**
2. GitHub webhook (optional but recommended for automatic builds):
   - Repository -> Settings -> Webhooks -> Add webhook.
   - Payload URL: your tunnel URL + `/github-webhook/` (see Section 6 for why a tunnel is needed).
   - Content type: `application/json`. Secret: optional (if you set one, add it to the Jenkins GitHub plugin settings).
   - Events: `push`.
   - Without a webhook, add **Poll SCM** (`* * * * *` or `H/5 * * * *`) in the job as a fallback. It works through the firewall because Jenkins makes outbound requests.

### Step 6 - Create the Jenkins job

1. New Item -> **Pipeline** -> name `react-eks-app`.
2. Build Triggers: tick **GitHub hook trigger for GITScm polling** (and/or Poll SCM).
3. Pipeline:
   - Definition: **Pipeline script from SCM**
   - SCM: Git, Repository URL: `https://github.com/rmgirish/eks-cicd-project` (public repo; add a GitHub credential if private)
   - Branch: `*/main`
   - Script Path: `Jenkinsfile`
4. Save. The first run will fail at "Connect to EKS" until Step 7 is done.

### Step 7 - Create the EKS stack (Terraform)

Apply this **after** Step 1, because the EKS stack looks up the Jenkins role (`eks-cicd-jenkins-role`) and adds an access entry for it. This step starts the main AWS cost (EKS control plane + nodes + NAT Gateway).

```bash
cd terraform/eks
terraform init
terraform plan          # review: VPC, 2 public + 2 private subnets, IGW, 1 NAT GW, 2 route tables,
                        # EKS 1.37 cluster, managed node group (t3.medium), access entry for Jenkins role
terraform apply
```

This creates:
- VPC `10.0.0.0/16`, 2 AZs
- Public subnets `10.0.101.0/24`, `10.0.102.0/24` (LoadBalancer + NAT Gateway)
- Private subnets `10.0.1.0/24`, `10.0.2.0/24` (EKS nodes)
- Internet Gateway and **one** NAT Gateway (shared by both AZs to save cost)
- Route tables (public -> IGW, private -> NAT)
- EKS cluster 1.37 with public endpoint and access entries only (`authentication_mode = "API"`)
- Managed node group: AL2023, `t3.medium`, min 1 / desired 1 / max 3 (set `node_desired_size = 2` for one node in each AZ)
- An EKS access entry for the Jenkins IAM role with `AmazonEKSClusterAdminPolicy` on the cluster

### Step 8 - Run the pipeline and open the app

1. Click **Build Now** in Jenkins. Watch each stage.
2. Get the public URL of the LoadBalancer Service (wait 2-3 minutes after Deploy for AWS to create it):
   ```bash
   aws eks update-kubeconfig --region ap-south-1 --name eks-cicd-cluster
   kubectl get svc -n react-app          # EXTERNAL-IP is the app URL
   curl http://<external-ip>/health      # -> ok
   ```

---

## 6. Firewall and webhooks (important)

The security group allows ports 22, 8080 (Jenkins), and 9000 (SonarQube) **only from your IP** (`my_ip_cidr`). This is good security, but it means GitHub's servers and SonarQube Cloud cannot reach Jenkins directly from the internet.

- **SonarQube webhook:** no problem. SonarQube runs on the same EC2 as Jenkins, so the webhook URL is `http://localhost:8080/sonarqube-webhook/`. The request stays on the machine.
- **GitHub webhook:** GitHub cannot open a connection to your EC2. The solution is an **outbound tunnel** started from the EC2 (no inbound port is opened):

  **Option A - Smee (simplest, free):**
  1. Open `https://smee.io/new` and copy the channel URL.
  2. On the EC2, run a relay that forwards Smee events to local Jenkins:
     ```bash
     npx --yes smee-client --url https://smee.io/<channel-id> --target http://localhost:8080/github-webhook/
     ```
     (Run it under `systemd` or `tmux` to keep it alive. Node.js is already installed.)
  3. In GitHub, set the webhook Payload URL to `https://smee.io/<channel-id>`.

  **Option B - Cloudflare Quick Tunnel:** run `cloudflared tunnel --url http://localhost:8080` on the EC2. It prints a public `https://...trycloudflare.com` URL (it changes on restart). Use `https://<tunnel-url>/github-webhook/` in GitHub. Only the Jenkins URL is exposed; SonarQube stays private.

  **Option C - Poll SCM:** no webhook at all. Jenkins checks GitHub every few minutes from the inside out. Simple and safe, with a small delay.

  Do **not** open port 8080 to `0.0.0.0/0`. It would expose Jenkins to attacks, and GitHub's IP ranges change.

---

## 7. Jenkins pipeline stages

| # | Stage | What it does | Why |
|---|---|---|---|
| 1 | Clean Workspace | `cleanWs()` | Removes old workspace files so stale build output cannot hide errors |
| 2 | Checkout | `checkout scm`; builds image tag `<BUILD_NUMBER>-<short git sha>` | Reproducible source and traceable image tags |
| 3 | npm ci | `npm ci` in `app/` | Installs exact versions from `package-lock.json` |
| 4 | Unit Test | `npm run test:coverage` (Vitest + RTL) | Fails the build on broken tests; writes `app/coverage/lcov.info` |
| 5 | Build | `npm run build` | Creates the production bundle; fails on build errors |
| 6 | SonarQube Scan | `sonar-scanner` via `withSonarQubeEnv('sonarqube')` | Static analysis and coverage report to SonarQube |
| 7 | Quality Gate | `waitForQualityGate abortPipeline: true` (10 min timeout) | Stops the pipeline if the SonarQube gate fails |
| 8 | Docker Build | `docker build -t <repo>:<build-sha> -t <repo>:latest .` | Builds nginx image; two tags so `latest` is not the only tag |
| 9 | Trivy Scan | `trivy image --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1` | Fails on HIGH/CRITICAL vulnerabilities that have a fix |
| 10 | Docker Push | `docker login` with credential, push both tags, logout | Publishes the image to Docker Hub |
| 11 | Verify AWS CLI | `aws --version`, `aws sts get-caller-identity` | Confirms the EC2 instance role works; no static keys |
| 12 | Connect to EKS | `aws eks update-kubeconfig ...`, `kubectl get nodes` | Points kubectl at the cluster |
| 13 | Deploy | Applies namespace + Service, replaces `__IMAGE__` in the Deployment with the new tag, applies it | Rolling update with the new image |
| 14 | Verify Rollout | `kubectl rollout status --timeout=180s`; on error -> `rollout undo` + fail build | Automatic rollback if the new pods never become ready |
| 15 | Health Check | `kubectl port-forward svc/... 18080:80` then `curl /health` and check SPA fallback; on error -> `rollout undo` + fail build | Checks the running app, not only the rollout state |

**Rollback:** `rollbackDeployment()` runs `kubectl rollout undo deployment/react-app -n react-app` and waits for the old version to be ready. The Deployment keeps 5 revisions (`revisionHistoryLimit: 5`) so the previous image is always available. On the very first deploy there is no old revision, so the undo command is ignored, but the build still fails.

---

## 8. Kubernetes manifests

- **Namespace `react-app`**: separates the demo from system pods.
- **Deployment `react-app`**: 2 replicas, `maxUnavailable: 0` / `maxSurge: 1` rolling update, readiness and liveness probes on `GET /health` (port 8080), requests `50m` CPU / `64Mi` memory, limits `250m` / `128Mi`, runs as non-root with all Linux capabilities dropped.
- **Service `react-app`**: type `LoadBalancer`, port 80 -> targetPort 8080 (`http`). EKS creates an AWS Classic Load Balancer in the public subnets (Terraform adds the `kubernetes.io/role/elb` subnet tag).

The image tag is injected by the Jenkinsfile with `sed "s|__IMAGE__|$IMAGE_REPO:$IMAGE_TAG|g"`; the manifest in Git never contains a real tag or secret.

---

## 9. Cost (estimate, ap-south-1, December 2026)

Prices are approximate and were **not** checked against the live AWS price list. Run `terraform plan` and check the AWS Pricing Calculator / pricing page before you apply.

| Resource | Approximate hourly cost |
|---|---|
| EKS control plane | $0.10/hr |
| 1 × t3.medium node | ~$0.08/hr |
| Jenkins/SonarQube EC2 t3.large | ~$0.17/hr |
| NAT Gateway (1, plus data) | ~$0.06/hr |
| Classic Load Balancer | ~$0.03/hr |
| EBS volumes, Elastic IP (attached = free) | ~$0.01/hr |

**Total: about $0.45/hr (roughly $10-12 per day, $300-350 per month) while everything runs.** EKS and NAT Gateway bill every hour, even with no traffic. Destroy the stacks when you are not using them. One node and one NAT Gateway are used by default to keep the cost low.

---

## 10. Troubleshooting

| Problem | Fix |
|---|---|
| Cannot open Jenkins or SonarQube | Check your public IP: `curl ifconfig.me` and update `my_ip_cidr` in `terraform/tools/variables.tf`, then `terraform apply` in `terraform/tools`. |
| Setup script failed | `sudo tail -n 100 /var/log/cloud-init-output.log`. Check that the instance has internet access (default VPC + public IP). |
| Jenkins says "No such property: env" or pipeline syntax error | The job must use **Pipeline script from SCM** with Script Path `Jenkinsfile`. |
| Quality Gate stage waits 10 minutes and fails | The SonarQube webhook URL must be exactly `http://localhost:8080/sonarqube-webhook/`. Check that SonarQube scan stage passed and `app/../.scannerwork/report-task.txt` was created in the workspace. Check the token credential in the SonarQube server config. |
| `withSonarQubeEnv: SonarQube installation not found` | Name mismatch: the SonarQube server in Jenkins must be named `sonarqube`. |
| Trivy fails the build | A new HIGH/CRITICAL CVE exists in the base image or a dependency. Update the image tag in `Dockerfile` (for example to a newer `nginx/nginx-unprivileged` patch) or update npm packages. Do not remove the scan. |
| `docker: permission denied` on the Jenkins server | The `jenkins` user is not in the `docker` group: `sudo usermod -aG docker jenkins && sudo systemctl restart jenkins`. |
| `npm ci` fails | `package-lock.json` is missing or out of date. Run `npm install` in `app/` and commit the lock file. |
| `kubectl` says `Unauthorized` or `Forbidden` | The access entry is missing or not ready yet. Apply `terraform/eks` (it creates the access entry for `eks-cicd-jenkins-role`), wait 1-2 minutes, and confirm `aws sts get-caller-identity` on the EC2 shows that role. |
| Pods `ImagePullBackOff` | Docker Hub repository must be **public** (or add an `imagePullSecret`). Check the image tag in `kubectl describe pod -n react-app`. |
| `kubectl rollout status` times out | `kubectl -n react-app describe pod`, `kubectl -n react-app logs deploy/react-app`. Check probes and resource limits. The pipeline rolls back automatically. |
| Service `EXTERNAL-IP` stays `<pending>` | Wait 2-3 minutes. Check subnet tags (`kubernetes.io/role/elb`) and that the cluster name in the tags matches. Check `kubectl -n react-app describe svc react-app`. |
| SonarQube page does not load | Wait 2-3 minutes after boot. `sudo journalctl -u sonarqube -n 100`; `free -h` (swap should exist). |
| GitHub webhook shows timeouts | Expected: GitHub cannot reach your private IP. Use a tunnel (Section 6) or Poll SCM. |

Useful commands:

```bash
sudo journalctl -u jenkins -n 50      # Jenkins logs on the EC2
sudo journalctl -u sonarqube -n 50    # SonarQube logs
docker logs <container-id>            # container logs
kubectl -n react-app get all,svc
kubectl -n react-app describe pod -l app=react-app
```

---

## 11. Teardown (do this in this order)

The LoadBalancer Service creates an AWS load balancer **outside Terraform**. Delete it first, or `terraform destroy` will fail on the VPC and the load balancer will keep billing.

```bash
# 1. Connect kubectl from your laptop (or run this on the Jenkins EC2)
aws eks update-kubeconfig --region ap-south-1 --name eks-cicd-cluster

# 2. Delete the LoadBalancer Service FIRST and wait for the load balancer to be removed
kubectl delete -f k8s/service.yaml
kubectl get svc -n react-app                 # wait until react-app is gone / external-ip released
# (optional: check in the AWS console under EC2 -> Load Balancers that the CLB is deleted; this takes 1-2 min)

# 3. Delete the rest of the Kubernetes objects
kubectl delete -f k8s/deployment.yaml -f k8s/namespace.yaml

# 4. Destroy the EKS stack (VPC, subnets, NAT, IGW, EKS cluster, node group, IAM)
cd terraform/eks && terraform destroy

# 5. Destroy the Jenkins/SonarQube EC2, EIP, security group, and IAM role
cd ../tools && terraform destroy
```

If `terraform destroy` in `terraform/eks` still fails on VPC dependencies, a LoadBalancer from the Service is probably still deleting. Wait 2 minutes and run `terraform destroy` again.

---

## 12. Interview questions and answers

**1. Explain the full CI/CD flow in one minute.**
A push to GitHub triggers Jenkins. Jenkins cleans the workspace, checks out the code, installs dependencies with `npm ci`, runs unit tests with coverage, builds the React bundle, sends code and coverage to SonarQube, and stops if the quality gate fails. Then it builds a Docker image tagged with the build number and Git commit, scans it with Trivy, and pushes it to Docker Hub. Finally it gets a kubeconfig from AWS using the EC2 instance role, applies the Kubernetes manifests, verifies the rollout, and calls `/health`. If rollout or health fails, it rolls back automatically.

**2. Why `npm ci` and not `npm install`?**
`npm ci` installs exactly the versions in `package-lock.json` and fails if the lock file does not match `package.json`. `npm install` can change the lock file. For CI, `npm ci` is faster and repeatable.

**3. Why a multi-stage Dockerfile?**
Stage 1 has Node.js and builds the app. Stage 2 only copies `dist/` into an nginx image. The final image has no Node.js, npm, source code, or dev dependencies, so the image is small and has fewer vulnerabilities.

**4. Why unprivileged nginx on port 8080?**
The container runs as a non-root user (uid 101). A non-root process cannot bind port 80 (a privileged port), so nginx listens on 8080 and the Service maps port 80 to 8080. If an attacker breaks into the process, they do not have root in the container.

**5. What does the SonarQube quality gate do?**
After analysis, SonarQube compares the project against rules (for example "no new blocker issues" and "new code coverage above 80%"). When the analysis is done, SonarQube calls the Jenkins webhook. `waitForQualityGate` waits for that result and fails the pipeline if the gate failed. The code never reaches Docker build or production.

**6. Why is the SonarQube webhook `localhost`?**
SonarQube and Jenkins are on the same EC2 instance. The webhook is a call from SonarQube to Jenkins, so it can use the loopback interface. The security group does not need to allow it.

**7. How does the GitHub webhook reach Jenkins behind a firewall that allows only my IP?**
It does not reach it directly. GitHub cannot open a connection to my private security group. I run an outbound tunnel (Smee or Cloudflare Tunnel) from the EC2, so the connection starts from inside. GitHub sends events to the tunnel, and the tunnel forwards them to localhost:8080. Alternatively, Poll SCM lets Jenkins check GitHub from the inside.

**8. How does Jenkins get AWS access without access keys?**
The EC2 instance has an IAM role attached (instance profile). The AWS CLI and SDK get temporary credentials from the instance metadata service (IMDSv2). The role has `eks:DescribeCluster`, and an EKS access entry maps the role to Kubernetes admin permissions. No long-lived key exists on disk or in Jenkins.

**9. What is an EKS access entry, and why not the `aws-auth` ConfigMap?**
An access entry is the EKS API resource that connects an IAM principal (the Jenkins role) to Kubernetes permissions through a managed policy such as `AmazonEKSClusterAdminPolicy`. AWS marks the `aws-auth` ConfigMap as deprecated. The cluster uses `authentication_mode = "API"`, so all access is managed by access entries created with Terraform.

**10. How do image tags prevent deploying the wrong version?**
Each build tags the image with `<BUILD_NUMBER>-<short git sha>` and pushes `latest` only as a convenience. The Deployment uses the unique tag, so the image in the cluster can be traced to a Jenkins build and a Git commit, and `kubectl rollout undo` returns to a specific older image.

**11. What happens when Trivy finds a vulnerability?**
The Trivy stage runs with `--severity HIGH,CRITICAL --ignore-unfixed --exit-code 1`. If a fixable HIGH or CRITICAL vulnerability exists, Trivy exits with code 1 and the pipeline stops before `docker push`. `--ignore-unfixed` avoids blocking the build on CVEs that have no fix yet.

**12. How does the pipeline roll back, and when can rollback not help?**
Before the update, the old ReplicaSet stays in the Deployment history. If `kubectl rollout status` fails (new pods do not become ready within 180 seconds) or the `/health` check fails, Jenkins runs `kubectl rollout undo`, which switches the Deployment back to the previous ReplicaSet, waits for it to be ready, and fails the build. On the first deploy there is no old version to return to. A bad manifest change (for example a wrong namespace) can also fail before any rollout starts.

**13. Why one NAT Gateway instead of one per AZ?**
A NAT Gateway costs money per hour and per GB. One shared NAT Gateway is cheap enough for a student project. In production, one NAT per AZ avoids a single point of failure for private subnet outbound traffic.

**14. Why are the EKS nodes in private subnets and the LoadBalancer in public subnets?**
Nodes do not need public IPs; they reach the internet through the NAT Gateway for image pulls and updates. Only the LoadBalancer is public. Subnet tags (`kubernetes.io/role/elb`) tell EKS where to place the LoadBalancer.

**15. Why must the Service be deleted before `terraform destroy`?**
The LoadBalancer was created by Kubernetes through the AWS cloud provider integration, not by Terraform, so it is not in Terraform state. While it exists it holds the subnets and security groups, so VPC destroy fails. Deleting the Service tells Kubernetes to delete the load balancer. Then Terraform can delete the VPC.

---

## 13. Local verification status

Checked on the developer machine (Windows, Node 24.16.0, Docker 29.8.2, Terraform 1.17.3):

| Check | Result |
|---|---|
| `npm ci` in `app/` | Passed |
| `npm run test:coverage` | 5 tests passed, 100% statements/branches/functions/lines on `App.jsx` |
| `npm run build` | Passed (Vite production build) |
| `docker build` | Passed (Node 26.15.1 build -> nginx unprivileged runtime) |
| Container runtime check | `/health` returns `200 ok`; unknown path returns `index.html` (SPA); process runs as uid 101 (`nginx`) |
| `terraform fmt -check` + `terraform validate` (both stacks) | Passed |
| Trivy scan of the built image (local, Trivy 0.77.0) | See the note below |

Not verified locally (needs a live AWS account and running servers):
- `terraform plan`/`apply` against your AWS account and real costs
- `setup.sh` running on a real EC2 instance and the Ubuntu package names at boot
- Jenkins pipeline run, plugin behavior, SonarQube scan and quality gate webhook
- EKS access entry, real deployment, rollout, health check, and rollback on the cluster
- GitHub webhook tunnel

**Trivy note:** the Alpine-based nginx image failed the local Trivy scan because of HIGH busybox CVEs that already have fixes. The Dockerfile therefore uses the Debian-based `nginx/nginx-unprivileged:1.30.9` tag. Check the local result in Section 13.1 below.

### 13.1 Trivy scan result

Trivy 0.77.0 was run locally with the same flags as the pipeline (`--severity HIGH,CRITICAL --ignore-unfixed --exit-code 1`):

- `nginx/nginx-unprivileged:1.30.6-alpine` -> **FAILED**: 9 HIGH (fixable) busybox CVEs. The pipeline would have stopped here, so the Dockerfile was changed to a newer base image.
- `nginx/nginx-unprivileged:1.30.9-alpine` -> still **FAILED** on fixable busybox HIGH CVEs.
- `nginx/nginx-unprivileged:1.30.9` (Debian) -> the local scan did **not finish** because the Trivy Java DB download stalled on this network. This image is what the Dockerfile uses now. Run the pipeline once to confirm; if Trivy reports a new fixable HIGH/CRITICAL CVE, bump the `nginx/nginx-unprivileged` patch tag in `Dockerfile` and run again.
