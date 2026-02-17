terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
}

# --- ACM Certificate ---
resource "aws_acm_certificate" "cert" {
  domain_name       = var.domain_name
  validation_method = "DNS"

  lifecycle {
    create_before_destroy = true
  }

  tags = { Name = "intermodular-cert" }
}

# --- Application Load Balancer ---
resource "aws_lb" "main" {
  name               = "intermodular-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.sg_alb.id]
  subnets            = [aws_default_subnet.default_az1.id, aws_default_subnet.default_az2.id]

  tags = { Name = "intermodular-alb" }
}

resource "aws_lb_target_group" "swarm_http" {
  name     = "swarm-http-tg"
  port     = 80
  protocol = "HTTP"
  vpc_id   = aws_default_vpc.default.id

  health_check {
    path                = "/"
    protocol            = "HTTP"
    matcher             = "200-399"
    interval            = 30
    timeout             = 5
    healthy_threshold   = 3
    unhealthy_threshold = 3
  }
}

resource "aws_lb_target_group_attachment" "manager" {
  target_group_arn = aws_lb_target_group.swarm_http.arn
  target_id        = aws_instance.manager.id
  port             = 80
}

# Add workers to TG as well if needed, or just the manager if it's the ingress
resource "aws_lb_target_group_attachment" "workers" {
  count            = 2
  target_group_arn = aws_lb_target_group.swarm_http.arn
  target_id        = aws_instance.workers[count.index].id
  port             = 80
}

resource "aws_lb_listener" "https" {
  load_balancer_arn = aws_lb.main.arn
  port              = "443"
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-2016-08"
  certificate_arn   = aws_acm_certificate.cert.arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.swarm_http.arn
  }
}

resource "aws_lb_listener" "http_redirect" {
  load_balancer_arn = aws_lb.main.arn
  port              = "80"
  protocol          = "HTTP"

  default_action {
    type = "redirect"
    redirect {
      port        = "443"
      protocol    = "HTTPS"
      status_code = "HTTP_301"
    }
  }
}

# --- Default VPC & Networking ---
resource "aws_default_vpc" "default" {}

resource "aws_default_subnet" "default_az1" {
  availability_zone = "${var.aws_region}a"
}

resource "aws_default_subnet" "default_az2" {
  availability_zone = "${var.aws_region}b"
}

# --- Debian 13 AMI ---
data "aws_ami" "debian13" {
  most_recent = true
  owners      = ["136693071363"] # Debian Official

  filter {
    name   = "name"
    values = ["debian-13-amd64-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# --- SSH Key Generation ---
resource "tls_private_key" "main" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "aws_key_pair" "generated_key" {
  key_name   = "intermodular-key"
  public_key = tls_private_key.main.public_key_openssh
}

resource "local_file" "private_key" {
  content         = tls_private_key.main.private_key_pem
  filename        = "${path.module}/intermodular-key.pem"
  file_permission = "0600"
}

# --- Ansible Inventory ---
resource "local_file" "ansible_inventory" {
  content = templatefile("${path.module}/inventory.tftpl", {
    manager_ip  = aws_instance.manager.public_ip
    worker_ips  = aws_instance.workers[*].public_ip
    private_key = local_file.private_key.filename
  })
  filename = "${path.module}/../ansible/inventory.ini"
}

# --- Security Groups ---

# 1. Swarm Instances SG
resource "aws_security_group" "sg_swarm" {
  name        = "sg-swarm"
  description = "Security Group for Swarm Nodes"
  vpc_id      = aws_default_vpc.default.id

  # Inbound: SSH from anywhere
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Inbound: Port 80 from self
  ingress {
    from_port = 80
    to_port   = 80
    protocol  = "tcp"
    self      = true
  }

  # Inbound: Port 80 from ALB SG
  ingress {
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.sg_alb.id]
  }

  # Inbound: Swarm control plane (TCP 2377) from self
  ingress {
    from_port = 2377
    to_port   = 2377
    protocol  = "tcp"
    self      = true
  }

  # Inbound: Node discovery/communication (UDP 4789, TCP/UDP 7946) from self
  ingress {
    from_port = 4789
    to_port   = 4789
    protocol  = "udp"
    self      = true
  }
  ingress {
    from_port = 7946
    to_port   = 7946
    protocol  = "tcp"
    self      = true
  }
  ingress {
    from_port = 7946
    to_port   = 7946
    protocol  = "udp"
    self      = true
  }

  # Outbound: All traffic
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# 2. EFS SG
resource "aws_security_group" "sg_efs" {
  name        = "sg-efs"
  description = "Security Group for EFS Shared Storage"
  vpc_id      = aws_default_vpc.default.id

  # Inbound: NFS (2049) from Swarm SG
  ingress {
    from_port       = 2049
    to_port         = 2049
    protocol        = "tcp"
    security_groups = [aws_security_group.sg_swarm.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# 3. ALB SG
resource "aws_security_group" "sg_alb" {
  name        = "sg-alb"
  description = "Security Group for Application Load Balancer"
  vpc_id      = aws_default_vpc.default.id

  # Inbound: HTTPS (443) from anywhere
  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  # Outbound: HTTP (80) to Swarm SG
  egress {
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.sg_swarm.id]
  }
}

# --- EFS ---
resource "aws_efs_file_system" "shared_data" {
  creation_token = "intermodular-efs"
  tags           = { Name = "intermodular-efs" }
}

resource "aws_efs_mount_target" "mount" {
  file_system_id  = aws_efs_file_system.shared_data.id
  subnet_id       = aws_default_subnet.default_az1.id
  security_groups = [aws_security_group.sg_efs.id]
}

# --- EC2 Instances ---
resource "aws_instance" "manager" {
  ami                    = data.aws_ami.debian13.id
  instance_type          = var.instance_type
  subnet_id              = aws_default_subnet.default_az1.id
  vpc_security_group_ids = [aws_security_group.sg_swarm.id]
  key_name               = aws_key_pair.generated_key.key_name
  tags                   = { Name = "swarm-manager", Role = "manager" }
}

resource "aws_instance" "workers" {
  count                  = 2
  ami                    = data.aws_ami.debian13.id
  instance_type          = var.instance_type
  subnet_id              = aws_default_subnet.default_az1.id
  vpc_security_group_ids = [aws_security_group.sg_swarm.id]
  key_name               = aws_key_pair.generated_key.key_name
  tags                   = { Name = "swarm-worker-${count.index}", Role = "worker" }
}
