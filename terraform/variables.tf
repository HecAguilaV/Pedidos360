variable "aws_region" {
  description = "Región de AWS donde se desplegará la arquitectura."
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Nombre corto del entorno o laboratorio (ej. ev3, builder-lab)."
  type        = string
  default     = "ev3"
}

variable "vpc_id" {
  description = "ID de VPC existente. Si queda vacío, usa la VPC por defecto de la cuenta."
  type        = string
  default     = ""
}

variable "instance_type" {
  description = "Tipo de instancia EC2 (t3.large recomendado; t3.medium si el lab lo limita)."
  type        = string
  default     = "t3.large"
}

variable "root_volume_size_gb" {
  description = "Tamaño del volumen EBS raíz en GiB (30 GiB recomendado para builds Java + Docker)."
  type        = number
  default     = 30
}

variable "ec2_key_name" {
  description = "Nombre del Key Pair SSH en EC2 (opcional; null si usas solo EC2 Instance Connect)."
  type        = string
  default     = null
}

variable "ssh_cidr_blocks" {
  description = "Rangos IP permitidos para SSH (puerto 22). Se recomienda restringir a tu IP pública /32."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "iam_instance_profile_name" {
  description = "Nombre del Instance Profile existente en el Lab para acceso EC2 -> DynamoDB."
  type        = string
  default     = "LabInstanceProfile"
}

variable "lambda_role_name" {
  description = "Nombre del IAM Role existente en el Lab para ejecución de AWS Lambda."
  type        = string
  default     = "LabRole"
}

variable "lambda_jar_path" {
  description = "Ruta local al shaded JAR compilado de lambda-dual-authorizer."
  type        = string
  default     = "../pedidos360-backend/lambda-dual-authorizer/target/function.jar"
}

variable "backend_repo_url" {
  description = "URL HTTPS del repositorio backend a clonar en la EC2."
  type        = string
  default     = "https://github.com/HecAguilaV/pedidos360-backend.git"
}

variable "frontend_repo_url" {
  description = "URL HTTPS del repositorio frontend a clonar en la EC2."
  type        = string
  default     = "https://github.com/HecAguilaV/pedidos360-frontend.git"
}

variable "git_ref" {
  description = "Rama o tag Git a desplegar (ej. main o v3.0.0)."
  type        = string
  default     = "main"
}

variable "entra_tenant_id" {
  description = "Directory (tenant) ID de Microsoft Entra ID."
  type        = string
}

variable "entra_client_id" {
  description = "Application (client) ID de Microsoft Entra ID."
  type        = string
}

variable "mail_username" {
  description = "Cuenta Gmail usada por notifications-service vía SMTP."
  type        = string
  default     = ""
}

variable "mail_password" {
  description = "App Password de 16 caracteres para SMTP Gmail."
  type        = string
  sensitive   = true
  default     = ""
}

variable "rabbitmq_user" {
  description = "Usuario administrador de RabbitMQ en el clúster HA."
  type        = string
  default     = "p360admin"
}

variable "rabbitmq_pass" {
  description = "Contraseña de RabbitMQ (si queda vacía, configure-lab.sh genera una aleatoria)."
  type        = string
  sensitive   = true
  default     = ""
}

variable "db_password" {
  description = "Contraseña de PostgreSQL en contenedor."
  type        = string
  sensitive   = true
  default     = "postgres"
}

variable "webpay_commerce_code" {
  description = "Código de comercio Transbank Webpay Plus (por defecto integración)."
  type        = string
  default     = "597055555532"
}

variable "create_dynamodb_tables" {
  description = "Crear las 3 tablas DynamoDB vía Terraform (o dejar que analytics-service las cree al arrancar)."
  type        = bool
  default     = true
}
