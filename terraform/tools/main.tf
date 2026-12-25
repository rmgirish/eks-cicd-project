# ---------------------------------------------------------------------------
# One EC2 instance that runs Jenkins and SonarQube.
# It lives in the default VPC (free) with a public IP and a security group
# that allows traffic only from your IP address.
# ---------------------------------------------------------------------------

# Ubuntu 24.04 LTS (amd64) official image from Canonical.
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# Default VPC and one of its public subnets.
data "aws_vpc" "default" {
  default = true
}

data "aws_subnets" "default" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.default.id]
  }
}

# ---------------------------------------------------------------------------
# Firewall: SSH (22), Jenkins (8080), SonarQube (9000) from your IP only.
# ---------------------------------------------------------------------------
resource "aws_security_group" "cicd" {
  name        = "${var.project_name}-sg"
  description = "Jenkins and SonarQube access from my IP only"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    description = "SSH from my IP"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.my_ip_cidr]
  }

  ingress {
    description = "Jenkins UI from my IP"
    from_port   = 8080
    to_port     = 8080
    protocol    = "tcp"
    cidr_blocks = [var.my_ip_cidr]
  }

  ingress {
    description = "SonarQube UI from my IP"
    from_port   = 9000
    to_port     = 9000
    protocol    = "tcp"
    cidr_blocks = [var.my_ip_cidr]
  }

  # Outbound is open: the server must reach GitHub, Docker Hub, AWS APIs, and package repos.
  egress {
    description = "All outbound traffic"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "${var.project_name}-sg"
  }
}

# ---------------------------------------------------------------------------
# IAM role for the Jenkins EC2 instance (no static AWS keys on the server).
# ---------------------------------------------------------------------------
resource "aws_iam_role" "jenkins" {
  name = var.jenkins_role_name

  # EC2 is allowed to assume this role.
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Principal = { Service = "ec2.amazonaws.com" }
        Action    = "sts:AssumeRole"
      }
    ]
  })

  tags = {
    Name = var.jenkins_role_name
  }
}

# The Jenkins pipeline only needs to find the cluster and write a kubeconfig.
# Real Kubernetes permission comes from the EKS access entry in terraform/eks.
resource "aws_iam_role_policy" "jenkins_eks" {
  name = "eks-describe-cluster"
  role = aws_iam_role.jenkins.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["eks:DescribeCluster", "eks:ListClusters"]
        Resource = "*"
      }
    ]
  })
}

# Instance profile lets EC2 attach the role to the instance.
resource "aws_iam_instance_profile" "jenkins" {
  name = "${var.project_name}-jenkins-profile"
  role = aws_iam_role.jenkins.name
}

# ---------------------------------------------------------------------------
# EC2 instance: 8 GiB RAM, 40 GB disk, 4 GB swap (added by setup.sh).
# The setup script installs Jenkins, SonarQube, Docker, and all pipeline tools.
# ---------------------------------------------------------------------------
resource "aws_instance" "cicd" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.instance_type
  subnet_id                   = tolist(data.aws_subnets.default.ids)[0]
  vpc_security_group_ids      = [aws_security_group.cicd.id]
  iam_instance_profile        = aws_iam_instance_profile.jenkins.name
  key_name                    = var.key_name != "" ? var.key_name : null
  associate_public_ip_address = true

  # Runs once on first boot as root. The script lives in setup.sh (pinned versions inside).
  user_data = file("${path.module}/setup.sh")

  root_block_device {
    volume_size = 40
    volume_type = "gp3"
    encrypted   = true
  }

  # Require IMDSv2 for the instance metadata service (best practice).
  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = {
    Name = "${var.project_name}-jenkins-sonarqube"
  }
}

# Elastic IP keeps the Jenkins/SonarQube address fixed across instance restarts.
resource "aws_eip" "cicd" {
  domain   = "vpc"
  instance = aws_instance.cicd.id

  tags = {
    Name = "${var.project_name}-eip"
  }
}
