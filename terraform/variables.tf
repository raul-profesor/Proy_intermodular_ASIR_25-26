variable "aws_region" {
  default = "us-east-1"
}

variable "instance_type" {
  default = "t3.small"
}

variable "domain_name" {
  description = "The domain name for the certificate"
  type        = string
}
