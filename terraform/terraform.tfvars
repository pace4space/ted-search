region         = "ap-south-1"
name_suffix    = "itai"
environment    = "dev"
instance_type  = "t3a.micro"
key_name       = "Keeper-Console_training"
ecr_repo_url   = "277207922209.dkr.ecr.ap-south-1.amazonaws.com/ted-search-project"
ecr_account_id = "277207922209"

allowed_ssh_cidrs = [
  "77.125.0.91/32",
  "46.120.109.16/32",
]
