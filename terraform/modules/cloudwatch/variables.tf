variable "name_suffix" {
  description = "Suffix appended to all resource names"
  type        = string
}

variable "environment" {
  description = "Environment tag (dev, staging, prod)"
  type        = string
}
