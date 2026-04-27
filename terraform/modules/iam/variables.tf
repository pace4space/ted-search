variable "name_suffix" {
  description = "Suffix appended to all resource names"
  type        = string
}

variable "region" {
  description = "AWS region"
  type        = string
}

variable "environment" {
  description = "Environment tag (dev, staging, prod)"
  type        = string
}

variable "ecr_account_id" {
  description = "AWS account ID that owns the ECR repository"
  type        = string
}
