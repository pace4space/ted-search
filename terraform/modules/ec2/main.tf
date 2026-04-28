resource "aws_instance" "app" {
  ami                    = var.ami_id
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  key_name               = var.key_name
  iam_instance_profile   = var.iam_instance_profile
  vpc_security_group_ids = var.security_group_ids

  associate_public_ip_address = true

  user_data = templatefile("${path.module}/user_data.sh.tpl", {
    region         = var.region
    ecr_repo_url       = var.ecr_repo_url
    proxy_ecr_repo_url = var.proxy_ecr_repo_url
    ecr_account_id = var.ecr_account_id
    git_repo_url   = var.git_repo_url
    git_branch     = var.git_branch
    image_tag      = var.image_tag
  })

  tags = {
    Name = "ted-search-${var.name_suffix}"
  }
}
