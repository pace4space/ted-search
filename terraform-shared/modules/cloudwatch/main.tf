resource "aws_cloudwatch_log_group" "app" {
  name              = "/ted-search/${var.environment}/app"
  retention_in_days = 14

  tags = {
    Name = "ted-search-app-logs-${var.environment}"
  }
}

resource "aws_cloudwatch_log_group" "nginx" {
  name              = "/ted-search/${var.environment}/nginx"
  retention_in_days = 14

  tags = {
    Name = "ted-search-nginx-logs-${var.environment}"
  }
}

resource "aws_cloudwatch_log_group" "memcached" {
  name              = "/ted-search/${var.environment}/memcached"
  retention_in_days = 14

  tags = {
    Name = "ted-search-memcached-logs-${var.environment}"
  }
}
