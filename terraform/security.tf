resource "aws_security_group" "web" {
  name        = "ted-search-web-${var.name_suffix}"
  description = "Allow HTTP traffic from anywhere"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "ted-search-web-sg-${var.name_suffix}"
  }
}

resource "aws_vpc_security_group_ingress_rule" "http" {
  security_group_id = aws_security_group.web.id
  cidr_ipv4         = "0.0.0.0/0"
  from_port         = 80
  to_port           = 80
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "web_all" {
  security_group_id = aws_security_group.web.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}

resource "aws_security_group" "ssh" {
  name        = "ted-search-ssh-${var.name_suffix}"
  description = "Allow SSH from specific IPs"
  vpc_id      = aws_vpc.main.id

  tags = {
    Name = "ted-search-ssh-sg-${var.name_suffix}"
  }
}

resource "aws_vpc_security_group_ingress_rule" "ssh" {
  for_each = toset(var.allowed_ssh_cidrs)

  security_group_id = aws_security_group.ssh.id
  cidr_ipv4         = each.value
  from_port         = 22
  to_port           = 22
  ip_protocol       = "tcp"
}

resource "aws_vpc_security_group_egress_rule" "ssh_all" {
  security_group_id = aws_security_group.ssh.id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "-1"
}
