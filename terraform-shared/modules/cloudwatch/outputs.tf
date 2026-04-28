output "app_log_group_name" {
  value = aws_cloudwatch_log_group.app.name
}

output "nginx_log_group_name" {
  value = aws_cloudwatch_log_group.nginx.name
}

output "memcached_log_group_name" {
  value = aws_cloudwatch_log_group.memcached.name
}
