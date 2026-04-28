variable "region" {
  description = "AWS region"
  type        = string
  default     = "ap-south-1"
}

variable "environment" {
  description = "Environment for the shared log groups"
  type        = string
  default     = "test"
}
