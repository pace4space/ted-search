variable "name_suffix" {
  description = "Suffix appended to all resource names"
  type        = string
}

variable "ami_id" {
  description = "AMI ID for the EC2 instance"
  type        = string
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
}

variable "subnet_id" {
  description = "Subnet ID to launch the instance in"
  type        = string
}

variable "key_name" {
  description = "Name of an existing EC2 key pair for SSH access"
  type        = string
}

variable "iam_instance_profile" {
  description = "IAM instance profile name"
  type        = string
}

variable "security_group_ids" {
  description = "List of security group IDs to attach"
  type        = list(string)
}

variable "region" {
  description = "AWS region"
  type        = string
}

variable "ecr_repo_url" {
  description = "Full ECR repository URL for the app image (without tag)"
  type        = string
}

variable "proxy_ecr_repo_url" {
  description = "Full ECR repository URL for the proxy image (without tag)"
  type        = string
}

variable "ecr_account_id" {
  description = "AWS account ID that owns the ECR repository"
  type        = string
}

variable "git_repo_url" {
  description = "Git repository URL (with credentials embedded)"
  type        = string
  sensitive   = true
}

variable "git_branch" {
  description = "Git branch to clone"
  type        = string
}

variable "image_tag" {
  description = "Build-specific image tag for ECR pulls (e.g. 42). When set, pulls app-<tag> and proxy-<tag> instead of generic :app/:proxy"
  type        = string
  default     = ""
}
