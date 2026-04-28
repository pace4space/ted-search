terraform {
  required_version = ">= 1.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  backend "s3" {
    bucket       = "itai-guy-ted-search-bucket"
    key          = "terraform/shared/terraform.tfstate"
    region       = "ap-south-1"
    use_lockfile = true
  }
}
