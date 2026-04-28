provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "ted-search"
      ManagedBy = "terraform"
    }
  }
}
