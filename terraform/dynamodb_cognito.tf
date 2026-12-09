locals {
  dynamodb_tables = {
    Pedidos360_Interacciones = {
      hash_key       = "clientId"
      hash_type      = "S"
      range_key      = "timestamp"
      range_type     = "N"
      stream_enabled = true
    }
    Pedidos360_Recomendaciones = {
      hash_key       = "clientId"
      hash_type      = "S"
      range_key      = "rankPosition"
      range_type     = "N"
      stream_enabled = false
    }
    Pedidos360_AlertasFraude = {
      hash_key       = "clientId"
      hash_type      = "S"
      range_key      = "timestamp"
      range_type     = "N"
      stream_enabled = true
    }
  }
}

resource "aws_dynamodb_table" "analytics" {
  for_each = var.create_dynamodb_tables ? local.dynamodb_tables : {}

  name             = each.key
  billing_mode     = "PAY_PER_REQUEST"
  hash_key         = each.value.hash_key
  range_key        = each.value.range_key
  stream_enabled   = each.value.stream_enabled
  stream_view_type = each.value.stream_enabled ? "NEW_IMAGE" : null

  attribute {
    name = each.value.hash_key
    type = each.value.hash_type
  }

  attribute {
    name = each.value.range_key
    type = each.value.range_type
  }
}

resource "random_id" "cognito_suffix" {
  byte_length = 4
}

resource "aws_cognito_user_pool" "customers" {
  name                     = "pedidos360-customers-${var.environment}"
  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]

  password_policy {
    minimum_length    = 8
    require_lowercase = true
    require_uppercase = true
    require_numbers   = true
    require_symbols   = true
  }

  admin_create_user_config {
    allow_admin_create_user_only = false
  }
}

resource "aws_cognito_user_group" "administrador" {
  name         = "Administrador"
  user_pool_id = aws_cognito_user_pool.customers.id
  description  = "Grupo administrativo opcional en Cognito"
}

resource "aws_cognito_user_pool_domain" "main" {
  domain       = "pedidos360-${var.environment}-${random_id.cognito_suffix.hex}"
  user_pool_id = aws_cognito_user_pool.customers.id
}

resource "aws_cognito_user_pool_client" "spa" {
  name         = "Pedidos360-App-spa"
  user_pool_id = aws_cognito_user_pool.customers.id

  generate_secret                      = false
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid", "profile", "email"]
  supported_identity_providers         = ["COGNITO"]

  callback_urls = [
    "http://localhost:4200/login",
    "${aws_apigatewayv2_api.frontend.api_endpoint}/login",
  ]

  logout_urls = [
    "http://localhost:4200",
    aws_apigatewayv2_api.frontend.api_endpoint,
  ]

  explicit_auth_flows = [
    "ALLOW_USER_PASSWORD_AUTH",
    "ALLOW_REFRESH_TOKEN_AUTH",
    "ALLOW_USER_SRP_AUTH",
  ]
}
