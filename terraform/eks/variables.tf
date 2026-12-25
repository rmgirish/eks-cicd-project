variable "region" {
  description = "AWS region for the EKS stack"
  type        = string
  default     = "ap-south-1"
}

variable "cluster_name" {
  description = "EKS cluster name. Must match EKS_CLUSTER_NAME in the Jenkinsfile."
  type        = string
  default     = "eks-cicd-cluster"
}

variable "kubernetes_version" {
  description = "EKS Kubernetes version (1.37 is in standard support until 1 Dec 2027)"
  type        = string
  default     = "1.37"
}

variable "jenkins_role_name" {
  description = "IAM role name of the Jenkins EC2 (created in terraform/tools). Apply terraform/tools first."
  type        = string
  default     = "eks-cicd-jenkins-role"
}

variable "node_instance_type" {
  description = "EC2 type for the managed node group"
  type        = string
  default     = "t3.medium"
}

variable "node_desired_size" {
  description = "Number of worker nodes. 1 keeps cost low; use 2 for one node in each AZ."
  type        = number
  default     = 1
}

variable "node_min_size" {
  description = "Minimum number of worker nodes"
  type        = number
  default     = 1
}

variable "node_max_size" {
  description = "Maximum number of worker nodes"
  type        = number
  default     = 3
}
