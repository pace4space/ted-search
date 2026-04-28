module "cloudwatch" {
  source = "./modules/cloudwatch"

  environment = var.environment
}
