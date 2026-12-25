variable "region" {
  description = "AWS region for the Jenkins/SonarQube server"
  type        = string
  default     = "ap-south-1"
}

variable "project_name" {
  description = "Short name used in resource names and tags"
  type        = string
  default     = "eks-cicd"
}

variable "my_ip_cidr" {
  description = "Your public IP in CIDR form. Only this IP can open SSH, Jenkins, and SonarQube."
  type        = string
  default     = "223.178.85.107/32"

  validation {
    condition     = can(cidrhost(var.my_ip_cidr, 0)) && endswith(var.my_ip_cidr, "/32")
    error_message = "my_ip_cidr must be one IP address with /32, for example 1.2.3.4/32."
  }
}

variable "instance_type" {
  description = "EC2 instance type for Jenkins + SonarQube (t3.large has 8 GiB RAM)"
  type        = string
  default     = "t3.large"
}

variable "jenkins_role_name" {
  description = "IAM role name for the Jenkins EC2. The EKS stack adds an access entry for this role."
  type        = string
  default     = "eks-cicd-jenkins-role"
}

variable "key_name" {
  description = "Optional existing EC2 key pair name for SSH. Leave empty to use EC2 Instance Connect."
  type        = string
  default     = ""
}
