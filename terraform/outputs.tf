output "frontend_https_url" {
  description = "URL pública HTTPS del Frontend API Gateway (SPA Nginx :80) — registrar en Entra ID y Cognito."
  value       = aws_apigatewayv2_api.frontend.api_endpoint
}

output "backend_https_url" {
  description = "URL pública HTTPS del Backend API Gateway (rutas directas :8081-:8088 con Lambda JWT y CORS)."
  value       = aws_apigatewayv2_api.backend.api_endpoint
}

output "ec2_instance_id" {
  description = "ID de la instancia EC2 creada."
  value       = aws_instance.pedidos360.id
}

output "ec2_elastic_ip" {
  description = "Elastic IP pública asignada a la instancia EC2."
  value       = aws_eip.pedidos360.public_ip
}

output "websocket_wss_url" {
  description = "URL WSS segura de AWS API Gateway WebSocket (conectada a DynamoDB Streams + Lambda)."
  value       = "${aws_apigatewayv2_api.websocket_api.api_endpoint}/${aws_apigatewayv2_stage.websocket_prod.name}"
}

output "ws_live_http_url" {
  description = "Monitor WebSocket público directo a ws://<ElasticIP>:8087/ws/analytics (sin proxy Nginx)."
  value       = "http://${aws_eip.pedidos360.public_ip}/ws-live"
}

output "kafka_ui_url" {
  description = "URL de Kafka-UI (3 brokers HA)."
  value       = "http://${aws_eip.pedidos360.public_ip}:8090"
}

output "rabbitmq_ui_urls" {
  description = "URLs de RabbitMQ Management UI (nodos 1 y 2 en clúster HA)."
  value = [
    "http://${aws_eip.pedidos360.public_ip}:15672",
    "http://${aws_eip.pedidos360.public_ip}:15673",
  ]
}

output "cognito_user_pool_id" {
  description = "User Pool ID generado en AWS Cognito."
  value       = aws_cognito_user_pool.customers.id
}

output "cognito_app_client_id" {
  description = "App Client ID SPA generado en AWS Cognito."
  value       = aws_cognito_user_pool_client.spa.id
}

output "cognito_hosted_ui_domain" {
  description = "Dominio Hosted UI completo de AWS Cognito."
  value       = "https://${aws_cognito_user_pool_domain.main.domain}.auth.${var.aws_region}.amazoncognito.com"
}

output "lambda_authorizer_arn" {
  description = "ARN de la función Lambda dual JWT authorizer."
  value       = aws_lambda_function.jwt_authorizer.arn
}

output "dynamodb_tables" {
  description = "Nombres de tablas DynamoDB creadas por Terraform."
  value       = keys(aws_dynamodb_table.analytics)
}
