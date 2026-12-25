# ---------------------------------------------------------------------------
# EKS stack: VPC (2 AZs, public + private subnets, 1 NAT Gateway), EKS cluster,
# managed node group, and an access entry for the Jenkins IAM role.
# Apply terraform/tools first: this stack looks up the Jenkins role by name.
# ---------------------------------------------------------------------------

# Pick the first two Availability Zones in the region.
data "aws_availability_zones" "available" {
  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, 2)
}

# The Jenkins role created in terraform/tools.
data "aws_iam_role" "jenkins" {
  name = var.jenkins_role_name
}

# ---------------------------------------------------------------------------
# VPC: 2 public subnets (LoadBalancer + NAT) and 2 private subnets (EKS nodes).
# One NAT Gateway is shared by both AZs to keep the cost down.
# ---------------------------------------------------------------------------
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name = "${var.cluster_name}-vpc"
  cidr = "10.0.0.0/16"

  azs             = local.azs
  public_subnets  = ["10.0.101.0/24", "10.0.102.0/24"]
  private_subnets = ["10.0.1.0/24", "10.0.2.0/24"]

  enable_nat_gateway = true
  single_nat_gateway = true

  enable_dns_hostnames = true
  enable_dns_support   = true

  # Tags that tell EKS which subnets can host public (LoadBalancer) and internal load balancers.
  public_subnet_tags = {
    "kubernetes.io/role/elb"                    = 1
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }

  private_subnet_tags = {
    "kubernetes.io/role/internal-elb"           = 1
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }

  tags = {
    Project = "eks-cicd"
  }
}

# ---------------------------------------------------------------------------
# EKS cluster + managed node group + Jenkins access entry
# ---------------------------------------------------------------------------
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.31.0"

  name               = var.cluster_name
  kubernetes_version = var.kubernetes_version

  # Public API endpoint, so the Jenkins EC2 (in the default VPC) can reach it.
  endpoint_public_access = true

  # Access entries only (the old aws-auth ConfigMap is not used).
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true

  # Never move to paid extended support automatically.
  upgrade_policy = {
    support_type = "STANDARD"
  }

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # Core EKS add-ons. The CNI must exist before the nodes start.
  addons = {
    vpc-cni = {
      before_compute = true
    }
    kube-proxy = {}
    coredns    = {}
  }

  # Managed node group in the private subnets (Amazon Linux 2023 AMI).
  eks_managed_node_groups = {
    default = {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = [var.node_instance_type]
      min_size       = var.node_min_size
      max_size       = var.node_max_size
      desired_size   = var.node_desired_size
    }
  }

  # Give the Jenkins IAM role admin access to the cluster (needed for kubectl apply).
  access_entries = {
    jenkins = {
      principal_arn = data.aws_iam_role.jenkins.arn

      policy_associations = {
        admin = {
          policy_arn = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = {
            type = "cluster"
          }
        }
      }
    }
  }

  tags = {
    Project = "eks-cicd"
  }
}
