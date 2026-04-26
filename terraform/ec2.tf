data "aws_ssm_parameter" "al2023_ami" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

resource "aws_instance" "app" {
  ami                    = data.aws_ssm_parameter.al2023_ami.value
  instance_type          = var.instance_type
  subnet_id              = aws_subnet.public.id
  key_name               = var.key_name
  iam_instance_profile   = aws_iam_instance_profile.ec2.name
  vpc_security_group_ids = [aws_security_group.web.id, aws_security_group.ssh.id]

  associate_public_ip_address = true

  user_data = templatefile("${path.module}/user_data.sh.tpl", {
    region          = var.region
    ecr_repo_url    = var.ecr_repo_url
    ecr_account_id  = var.ecr_account_id
    log_group_app   = aws_cloudwatch_log_group.app.name
    log_group_nginx = aws_cloudwatch_log_group.nginx.name
    log_group_mc    = aws_cloudwatch_log_group.memcached.name
  })

  tags = {
    Name = "ted-search-${var.name_suffix}"
  }

  depends_on = [aws_internet_gateway.main]
}
