locals {
  git_repo_base = var.git_repo_url != "" ? var.git_repo_url : "https://gitlab.com/junkins1/ted-search.git"

  git_repo_url_with_creds = var.git_deploy_token != "" && var.git_deploy_value != "" ? (
    replace(
      local.git_repo_base,
      "https://",
      "https://${var.git_deploy_token}:${var.git_deploy_value}@"
    )
  ) : local.git_repo_base
}

module "vpc" {
  source = "./modules/vpc"

  name_suffix        = var.name_suffix
  vpc_cidr           = var.vpc_cidr
  public_subnet_cidr = var.public_subnet_cidr
}

module "security" {
  source = "./modules/security"

  name_suffix       = var.name_suffix
  vpc_id            = module.vpc.vpc_id
  allowed_ssh_cidrs = var.allowed_ssh_cidrs
}

module "iam" {
  source = "./modules/iam"

  name_suffix    = var.name_suffix
  region         = var.region
  environment    = var.environment
  ecr_account_id = var.ecr_account_id
}

module "ec2" {
  source = "./modules/ec2"

  name_suffix          = var.name_suffix
  ami_id               = var.ami_id
  instance_type        = var.instance_type
  subnet_id            = module.vpc.public_subnet_id
  key_name             = var.key_name
  iam_instance_profile = module.iam.instance_profile_name
  security_group_ids   = [module.security.web_sg_id, module.security.ssh_sg_id]
  region               = var.region
  ecr_repo_url         = var.ecr_repo_url
  ecr_account_id       = var.ecr_account_id
  git_repo_url         = local.git_repo_url_with_creds
  git_branch           = var.git_branch
  image_tag            = var.image_tag
}

module "cloudwatch" {
  source = "./modules/cloudwatch"

  name_suffix = var.name_suffix
  environment = var.environment
}
