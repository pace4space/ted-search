output "instance_public_ip" {
  description = "Public IP of the EC2 instance"
  value       = module.ec2.public_ip
}

output "ssh_command" {
  description = "SSH connection command"
  value       = "ssh -i ~/.ssh/${var.key_name}.pem ec2-user@${module.ec2.public_ip}"
}

output "app_url" {
  description = "Application URL"
  value       = "http://${module.ec2.public_ip}"
}

output "instance_id" {
  description = "EC2 instance ID"
  value       = module.ec2.instance_id
}
