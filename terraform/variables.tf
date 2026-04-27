variable "region" {
  description = "AWS region"
  type        = string
  default     = "ap-south-1"
}

variable "name_suffix" {
  description = "Suffix appended to all resource names (e.g. itai, guy)"
  type        = string
}

variable "environment" {
  description = "Environment tag (dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidr" {
  description = "CIDR block for the public subnet"
  type        = string
  default     = "10.0.1.0/24"
}

variable "instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3a.micro"
}

variable "key_name" {
  description = "Name of an existing EC2 key pair for SSH access"
  type        = string
}

variable "allowed_ssh_cidrs" {
  description = "List of CIDR blocks allowed SSH access to the EC2 instance"
  type        = list(string)
  default     = []
}

variable "ecr_repo_url" {
  description = "Full ECR repository URL (without tag)"
  type        = string
}

variable "ecr_account_id" {
  description = "AWS account ID that owns the ECR repository"
  type        = string
}

variable "ami_id" {
  description = "AMI ID for the EC2 instance (AL2023)"
  type        = string
  default     = "ami-0e12ffc2dd465f6e4"
}

variable "git_repo_url" {
  description = "HTTPS URL of the GitLab repo to clone on the EC2 instance"
  type        = string
  default     = "https://gitlab.com/junkins1/ted-search.git"
}

variable "git_branch" {
  description = "Git branch to clone"
  type        = string
  default     = "main"
}

variable "git_deploy_token" {
  description = "GitLab deploy token"
  type        = string
  sensitive   = true
}

variable "git_deploy_value" {
  description = "GitLab deploy value"
  type        = string
  sensitive   = true
}