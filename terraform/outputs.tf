output "manager_public_ip" {
  value = aws_instance.manager.public_ip
}

output "worker_public_ips" {
  value = aws_instance.workers[*].public_ip
}

output "efs_id" {
  value = aws_efs_file_system.shared_data.id
}

output "debian_ami_id" {
  value = data.aws_ami.debian13.id
}

output "private_key_path" {
  value = local_file.private_key.filename
}

output "alb_dns_name" {
  value = aws_lb.main.dns_name
}

output "certificate_arn" {
  value = aws_acm_certificate.cert.arn
}

output "acm_validation_records" {
  value = {
    for dvo in aws_acm_certificate.cert.domain_validation_options : dvo.domain_name => {
      name  = dvo.resource_record_name
      type  = dvo.resource_record_type
      value = dvo.resource_record_value
    }
  }
  description = "CNAME records to be added to the external DNS provider for ACM validation."
}
