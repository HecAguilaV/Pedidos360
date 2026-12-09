data "aws_vpc" "selected" {
  default = var.vpc_id == "" ? true : null
  id      = var.vpc_id != "" ? var.vpc_id : null
}

data "aws_subnets" "selected" {
  filter {
    name   = "vpc-id"
    values = [data.aws_vpc.selected.id]
  }
}

data "aws_ami" "al2023" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["al2023-ami-2023*-x86_64"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }

  filter {
    name   = "root-device-type"
    values = ["ebs"]
  }
}

data "aws_iam_instance_profile" "ec2_profile" {
  name = var.iam_instance_profile_name
}

locals {
  first_subnet_id = sort(data.aws_subnets.selected.ids)[0]

  ingress_rules = {
    ssh = {
      from_port   = 22
      to_port     = 22
      cidr_blocks = var.ssh_cidr_blocks
      description = "Para administracion remota EC2"
    }
    http = {
      from_port   = 80
      to_port     = 80
      cidr_blocks = ["0.0.0.0/0"]
      description = "Frontend Angular SPA (Nginx sin proxy backend)"
    }
    microservices_direct = {
      from_port   = 8081
      to_port     = 8088
      cidr_blocks = ["0.0.0.0/0"]
      description = "Microservicios backend directos para API Gateway, Postman, Webpay y WS 8087"
    }
    kafka_ui = {
      from_port   = 8090
      to_port     = 8090
      cidr_blocks = ["0.0.0.0/0"]
      description = "Kafka-UI monitoreo de brokers, topicos y particiones"
    }
    rabbitmq_ui_1 = {
      from_port   = 15672
      to_port     = 15672
      cidr_blocks = ["0.0.0.0/0"]
      description = "RabbitMQ Management UI nodo 1"
    }
    rabbitmq_ui_2 = {
      from_port   = 15673
      to_port     = 15673
      cidr_blocks = ["0.0.0.0/0"]
      description = "RabbitMQ Management UI nodo 2 cluster HA"
    }
  }
}

resource "aws_security_group" "pedidos360" {
  name        = "pedidos360-${var.environment}"
  description = "Reglas de entrada para Pedidos360 (Nginx SPA, Microservicios 8081-8088, Kafka-UI, RabbitMQ HA)"
  vpc_id      = data.aws_vpc.selected.id

  dynamic "ingress" {
    for_each = local.ingress_rules
    content {
      description = ingress.value.description
      from_port   = ingress.value.from_port
      to_port     = ingress.value.to_port
      protocol    = "tcp"
      cidr_blocks = ingress.value.cidr_blocks
    }
  }

  egress {
    description = "Salida irrestricta"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = {
    Name = "pedidos360-${var.environment}"
  }
}

# Se reserva antes que la EC2 para conocer la IP en API Gateway y user_data sin ciclos.
resource "aws_eip" "pedidos360" {
  domain = "vpc"

  tags = {
    Name = "pedidos360-${var.environment}-eip"
  }
}

resource "aws_instance" "pedidos360" {
  ami                         = data.aws_ami.al2023.id
  instance_type               = var.instance_type
  subnet_id                   = local.first_subnet_id
  vpc_security_group_ids      = [aws_security_group.pedidos360.id]
  iam_instance_profile        = data.aws_iam_instance_profile.ec2_profile.name
  key_name                    = var.ec2_key_name
  associate_public_ip_address = true

  root_block_device {
    volume_size           = var.root_volume_size_gb
    volume_type           = "gp3"
    delete_on_termination = true
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  user_data = templatefile("${path.module}/templates/user_data.sh.tftpl", {
    backend_repo_url     = var.backend_repo_url
    frontend_repo_url    = var.frontend_repo_url
    git_ref              = var.git_ref
    aws_region           = var.aws_region
    public_origin        = aws_apigatewayv2_api.gateway.api_endpoint
    ec2_public_ip        = aws_eip.pedidos360.public_ip
    db_password          = replace(var.db_password, "'", "'\\''")
    rabbitmq_user        = var.rabbitmq_user
    rabbitmq_pass        = replace(var.rabbitmq_pass, "'", "'\\''")
    mail_username        = var.mail_username
    mail_password        = replace(var.mail_password, "'", "'\\''")
    entra_tenant_id      = var.entra_tenant_id
    entra_client_id      = var.entra_client_id
    cognito_user_pool_id = aws_cognito_user_pool.customers.id
    cognito_client_id    = aws_cognito_user_pool_client.spa.id
    cognito_domain       = "https://${aws_cognito_user_pool_domain.main.domain}.auth.${var.aws_region}.amazoncognito.com"
    webpay_commerce_code = var.webpay_commerce_code
  })

  tags = {
    Name = "pedidos360-${var.environment}"
  }
}

resource "aws_eip_association" "pedidos360" {
  instance_id   = aws_instance.pedidos360.id
  allocation_id = aws_eip.pedidos360.id
}
