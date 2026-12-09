data "aws_iam_role" "lambda_role" {
  name = var.lambda_role_name
}

resource "aws_lambda_function" "jwt_authorizer" {
  function_name    = "pedidos360-jwt-authorizer-${var.environment}"
  role             = data.aws_iam_role.lambda_role.arn
  handler          = "com.lambda.validador.AuthorizerHandler::handleRequest"
  runtime          = "java21"
  memory_size      = 512
  timeout          = 15
  filename         = var.lambda_jar_path
  source_code_hash = filebase64sha256(var.lambda_jar_path)

  environment {
    variables = {
      JWT_ISSUER     = "https://login.microsoftonline.com/${var.entra_tenant_id}/v2.0"
      JWT_AUDIENCE   = "api://${var.entra_client_id},${var.entra_client_id}"
      COGNITO_ISSUER = "https://cognito-idp.${var.aws_region}.amazonaws.com/${aws_cognito_user_pool.customers.id}"
    }
  }
}

# =============================================================================
# 1. FRONTEND API GATEWAY (HTTPS SPA -> Nginx :80, sin rutas backend)
# =============================================================================
resource "aws_apigatewayv2_api" "frontend" {
  name          = "pedidos360-frontend-api-${var.environment}"
  protocol_type = "HTTP"
  description   = "Pedidos360 Frontend SPA API Gateway HTTPS -> Nginx :80 (solo frontend, sin rutas backend)"
}

resource "aws_apigatewayv2_stage" "frontend_default" {
  api_id      = aws_apigatewayv2_api.frontend.id
  name        = "$default"
  auto_deploy = true
}

resource "aws_apigatewayv2_integration" "spa_root" {
  api_id                 = aws_apigatewayv2_api.frontend.id
  integration_type       = "HTTP_PROXY"
  integration_method     = "GET"
  integration_uri        = "http://${aws_eip.pedidos360.public_ip}:80/"
  payload_format_version = "1.0"
}

resource "aws_apigatewayv2_route" "spa_root" {
  api_id             = aws_apigatewayv2_api.frontend.id
  route_key          = "GET /"
  authorization_type = "NONE"
  target             = "integrations/${aws_apigatewayv2_integration.spa_root.id}"
}

resource "aws_apigatewayv2_integration" "spa_proxy" {
  api_id                 = aws_apigatewayv2_api.frontend.id
  integration_type       = "HTTP_PROXY"
  integration_method     = "ANY"
  integration_uri        = "http://${aws_eip.pedidos360.public_ip}:80/{proxy}"
  payload_format_version = "1.0"
}

resource "aws_apigatewayv2_route" "spa_proxy" {
  api_id             = aws_apigatewayv2_api.frontend.id
  route_key          = "ANY /{proxy+}"
  authorization_type = "NONE"
  target             = "integrations/${aws_apigatewayv2_integration.spa_proxy.id}"
}

# =============================================================================
# 2. BACKEND API GATEWAY (Directo a microservicios :8081-:8088 + CORS + JWT)
# =============================================================================
resource "aws_apigatewayv2_api" "backend" {
  name          = "pedidos360-backend-api-${var.environment}"
  protocol_type = "HTTP"
  description   = "Pedidos360 Backend API Gateway directo a microservicios 8081-8088 en Elastic IP (sin proxy Nginx)"

  cors_configuration {
    allow_origins = [
      aws_apigatewayv2_api.frontend.api_endpoint,
      "http://${aws_eip.pedidos360.public_ip}",
      "http://localhost:4200",
    ]
    allow_methods = ["GET", "POST", "PUT", "DELETE", "PATCH", "OPTIONS"]
    allow_headers = ["Authorization", "Content-Type", "X-User-Id", "X-Requested-With"]
    max_age       = 300
  }
}

resource "aws_apigatewayv2_stage" "backend_default" {
  api_id      = aws_apigatewayv2_api.backend.id
  name        = "$default"
  auto_deploy = true
}

resource "aws_apigatewayv2_authorizer" "dual_jwt" {
  api_id                            = aws_apigatewayv2_api.backend.id
  authorizer_type                   = "REQUEST"
  authorizer_uri                    = aws_lambda_function.jwt_authorizer.invoke_arn
  identity_sources                  = ["$request.header.Authorization"]
  name                              = "lambda-dual-authorizer"
  authorizer_payload_format_version = "2.0"
  enable_simple_responses           = true
  authorizer_result_ttl_in_seconds  = 0
}

resource "aws_lambda_permission" "apigw_invoke" {
  statement_id  = "AllowExecutionFromBackendAPIGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.jwt_authorizer.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.backend.execution_arn}/authorizers/${aws_apigatewayv2_authorizer.dual_jwt.id}"
}

locals {
  # Explicit HTTP methods and concrete paths (zero {proxy+} wildcards, no ANY)
  # API Gateway HTTP API built-in CORS responds 204 to OPTIONS without hitting Lambda
  backend_routes = {
    # pedidos-service (:8081)
    pedidos_get          = { method = "GET",    path = "/api/v1/pedidos",                      target = "/api/v1/pedidos",                      port = 8081, auth = true }
    pedidos_post         = { method = "POST",   path = "/api/v1/pedidos",                      target = "/api/v1/pedidos",                      port = 8081, auth = true }
    pedidos_id_get       = { method = "GET",    path = "/api/v1/pedidos/{id}",                 target = "/api/v1/pedidos/{id}",                 port = 8081, auth = true }
    pedidos_id_delete    = { method = "DELETE", path = "/api/v1/pedidos/{id}",                 target = "/api/v1/pedidos/{id}",                 port = 8081, auth = true }
    pedidos_ops_status   = { method = "GET",    path = "/api/v1/pedidos/ops/listener/status",  target = "/api/v1/pedidos/ops/listener/status",  port = 8081, auth = true }
    pedidos_ops_stop     = { method = "POST",   path = "/api/v1/pedidos/ops/listener/stop",    target = "/api/v1/pedidos/ops/listener/stop",    port = 8081, auth = true }
    pedidos_ops_start    = { method = "POST",   path = "/api/v1/pedidos/ops/listener/start",   target = "/api/v1/pedidos/ops/listener/start",   port = 8081, auth = true }

    # productos-service (:8082)
    productos_get        = { method = "GET",    path = "/api/v1/productos",                    target = "/api/v1/productos",                    port = 8082, auth = false }
    productos_id_get     = { method = "GET",    path = "/api/v1/productos/{id}",               target = "/api/v1/productos/{id}",               port = 8082, auth = false }
    productos_vista_post = { method = "POST",   path = "/api/v1/productos/{id}/vista",         target = "/api/v1/productos/{id}/vista",         port = 8082, auth = false }
    productos_post       = { method = "POST",   path = "/api/v1/productos",                    target = "/api/v1/productos",                    port = 8082, auth = true }
    productos_id_put     = { method = "PUT",    path = "/api/v1/productos/{id}",               target = "/api/v1/productos/{id}",               port = 8082, auth = true }
    productos_stock_put  = { method = "PUT",    path = "/api/v1/productos/{id}/stock",         target = "/api/v1/productos/{id}/stock",         port = 8082, auth = true }
    productos_id_delete  = { method = "DELETE", path = "/api/v1/productos/{id}",               target = "/api/v1/productos/{id}",               port = 8082, auth = true }
    productos_ops_status = { method = "GET",    path = "/api/v1/productos/ops/listener/status",target = "/api/v1/productos/ops/listener/status",port = 8082, auth = true }
    productos_ops_stop   = { method = "POST",   path = "/api/v1/productos/ops/listener/stop",  target = "/api/v1/productos/ops/listener/stop",  port = 8082, auth = true }
    productos_ops_start  = { method = "POST",   path = "/api/v1/productos/ops/listener/start", target = "/api/v1/productos/ops/listener/start", port = 8082, auth = true }

    # carrito-service (:8083)
    auth_me_get          = { method = "GET",    path = "/api/v1/auth/me",                      target = "/api/v1/auth/me",                      port = 8083, auth = true }
    carrito_get          = { method = "GET",    path = "/api/v1/carrito",                      target = "/api/v1/carrito",                      port = 8083, auth = true }
    carrito_delete       = { method = "DELETE", path = "/api/v1/carrito",                      target = "/api/v1/carrito",                      port = 8083, auth = true }
    carrito_items_post   = { method = "POST",   path = "/api/v1/carrito/items",                target = "/api/v1/carrito/items",                port = 8083, auth = true }
    carrito_items_put    = { method = "PUT",    path = "/api/v1/carrito/items/{id}",           target = "/api/v1/carrito/items/{id}",           port = 8083, auth = true }
    carrito_items_delete = { method = "DELETE", path = "/api/v1/carrito/items/{id}",           target = "/api/v1/carrito/items/{id}",           port = 8083, auth = true }
    carrito_ops_status   = { method = "GET",    path = "/api/v1/carrito/ops/listener/status",  target = "/api/v1/carrito/ops/listener/status",  port = 8083, auth = true }
    carrito_ops_stop     = { method = "POST",   path = "/api/v1/carrito/ops/listener/stop",    target = "/api/v1/carrito/ops/listener/stop",    port = 8083, auth = true }
    carrito_ops_start    = { method = "POST",   path = "/api/v1/carrito/ops/listener/start",   target = "/api/v1/carrito/ops/listener/start",   port = 8083, auth = true }

    # notifications-service (:8084)
    notif_status_get     = { method = "GET",    path = "/api/v1/notificaciones/status",        target = "/api/v1/notificaciones/status",        port = 8084, auth = true }
    notif_enviar_post    = { method = "POST",   path = "/api/v1/notificaciones/enviar",        target = "/api/v1/notificaciones/enviar",        port = 8084, auth = true }
    email_post           = { method = "POST",   path = "/api/email/enviar",                    target = "/api/email/enviar",                    port = 8084, auth = false }
    notif_ops_status     = { method = "GET",    path = "/api/v1/notificaciones/ops/listener/status", target = "/api/v1/notificaciones/ops/listener/status", port = 8084, auth = true }
    notif_ops_stop       = { method = "POST",   path = "/api/v1/notificaciones/ops/listener/stop",   target = "/api/v1/notificaciones/ops/listener/stop",   port = 8084, auth = true }
    notif_ops_start      = { method = "POST",   path = "/api/v1/notificaciones/ops/listener/start",  target = "/api/v1/notificaciones/ops/listener/start",  port = 8084, auth = true }

    # envios-service (:8085)
    envios_get           = { method = "GET",    path = "/api/v1/envios",                       target = "/api/v1/envios",                       port = 8085, auth = true }
    envios_tracking_get  = { method = "GET",    path = "/api/v1/envios/tracking/{numeroGuia}", target = "/api/v1/envios/tracking/{numeroGuia}", port = 8085, auth = false }
    envios_orden_get     = { method = "GET",    path = "/api/v1/envios/orden/{orderId}",       target = "/api/v1/envios/orden/{orderId}",       port = 8085, auth = true }
    envios_estado_put    = { method = "PUT",    path = "/api/v1/envios/{id}/estado",           target = "/api/v1/envios/{id}/estado",           port = 8085, auth = true }
    envios_ops_status    = { method = "GET",    path = "/api/v1/envios/ops/listener/status",   target = "/api/v1/envios/ops/listener/status",   port = 8085, auth = true }
    envios_ops_stop      = { method = "POST",   path = "/api/v1/envios/ops/listener/stop",     target = "/api/v1/envios/ops/listener/stop",     port = 8085, auth = true }
    envios_ops_start     = { method = "POST",   path = "/api/v1/envios/ops/listener/start",    target = "/api/v1/envios/ops/listener/start",    port = 8085, auth = true }

    # pagos-service (:8086)
    pagos_get            = { method = "GET",    path = "/api/v1/pagos",                        target = "/api/v1/pagos",                        port = 8086, auth = true }
    pagos_id_get         = { method = "GET",    path = "/api/v1/pagos/{id}",                   target = "/api/v1/pagos/{id}",                   port = 8086, auth = true }
    pagos_orden_get      = { method = "GET",    path = "/api/v1/pagos/orden/{orderId}",        target = "/api/v1/pagos/orden/{orderId}",        port = 8086, auth = true }
    pagos_procesar_post  = { method = "POST",   path = "/api/v1/pagos/procesar",               target = "/api/v1/pagos/procesar",               port = 8086, auth = true }
    pagos_status_get     = { method = "GET",    path = "/api/v1/pagos/status",                 target = "/api/v1/pagos/status",                 port = 8086, auth = true }
    pagos_wp_iniciar     = { method = "POST",   path = "/api/v1/pagos/webpay/iniciar",         target = "/api/v1/pagos/webpay/iniciar",         port = 8086, auth = true }
    pagos_wp_commit      = { method = "POST",   path = "/api/v1/pagos/webpay/commit",          target = "/api/v1/pagos/webpay/commit",          port = 8086, auth = true }
    pagos_af_validar     = { method = "POST",   path = "/api/v1/pagos/antifraude/validar",     target = "/api/v1/pagos/antifraude/validar",     port = 8086, auth = false }
    pagos_af_alertas     = { method = "GET",    path = "/api/v1/pagos/antifraude/alertas",     target = "/api/v1/pagos/antifraude/alertas",     port = 8086, auth = false }
    pagos_af_estados     = { method = "GET",    path = "/api/v1/pagos/antifraude/estados",     target = "/api/v1/pagos/antifraude/estados",     port = 8086, auth = false }
    pagos_af_unblock     = { method = "POST",   path = "/api/v1/pagos/antifraude/desbloquear/{entityKey}", target = "/api/v1/pagos/antifraude/desbloquear/{entityKey}", port = 8086, auth = true }
    pagos_ops_status     = { method = "GET",    path = "/api/v1/pagos/ops/listener/status",    target = "/api/v1/pagos/ops/listener/status",    port = 8086, auth = true }
    pagos_ops_stop       = { method = "POST",   path = "/api/v1/pagos/ops/listener/stop",      target = "/api/v1/pagos/ops/listener/stop",      port = 8086, auth = true }
    pagos_ops_start      = { method = "POST",   path = "/api/v1/pagos/ops/listener/start",     target = "/api/v1/pagos/ops/listener/start",     port = 8086, auth = true }
    rabbit_queues_get    = { method = "GET",    path = "/api/v1/pagos/ops/rabbitmq/queues",    target = "/api/v1/pagos/ops/rabbitmq/queues",    port = 8086, auth = true }
    rabbit_queues_post   = { method = "POST",   path = "/api/v1/pagos/ops/rabbitmq/queues",    target = "/api/v1/pagos/ops/rabbitmq/queues",    port = 8086, auth = true }
    rabbit_queues_del    = { method = "DELETE", path = "/api/v1/pagos/ops/rabbitmq/queues/{name}", target = "/api/v1/pagos/ops/rabbitmq/queues/{name}", port = 8086, auth = true }
    rabbit_exch_post     = { method = "POST",   path = "/api/v1/pagos/ops/rabbitmq/exchanges", target = "/api/v1/pagos/ops/rabbitmq/exchanges", port = 8086, auth = true }
    rabbit_exch_del      = { method = "DELETE", path = "/api/v1/pagos/ops/rabbitmq/exchanges/{name}", target = "/api/v1/pagos/ops/rabbitmq/exchanges/{name}", port = 8086, auth = true }
    rabbit_bind_post     = { method = "POST",   path = "/api/v1/pagos/ops/rabbitmq/bindings",  target = "/api/v1/pagos/ops/rabbitmq/bindings",  port = 8086, auth = true }

    # analytics-recommendations-service (:8087)
    analytics_recs_get   = { method = "GET",    path = "/api/v1/analytics/recomendaciones",    target = "/api/v1/analytics/recomendaciones",    port = 8087, auth = false }
    analytics_metrics    = { method = "GET",    path = "/api/v1/analytics/metrics",            target = "/api/v1/analytics/metrics",            port = 8087, auth = false }
    analytics_inter      = { method = "POST",   path = "/api/v1/analytics/interacciones",      target = "/api/v1/analytics/interacciones",      port = 8087, auth = false }
    analytics_load       = { method = "POST",   path = "/api/v1/analytics/load-test",          target = "/api/v1/analytics/load-test",          port = 8087, auth = true }
    kafka_topics_get     = { method = "GET",    path = "/api/v1/kafka/admin/topics",           target = "/api/v1/kafka/admin/topics",           port = 8087, auth = true }
    kafka_topics_post    = { method = "POST",   path = "/api/v1/kafka/admin/topics",           target = "/api/v1/kafka/admin/topics",           port = 8087, auth = true }
    kafka_topics_put     = { method = "PUT",    path = "/api/v1/kafka/admin/topics/{name}",    target = "/api/v1/kafka/admin/topics/{name}",    port = 8087, auth = true }
    kafka_topics_del     = { method = "DELETE", path = "/api/v1/kafka/admin/topics/{name}",    target = "/api/v1/kafka/admin/topics/{name}",    port = 8087, auth = true }
    kafka_groups_get     = { method = "GET",    path = "/api/v1/kafka/admin/consumer-groups",  target = "/api/v1/kafka/admin/consumer-groups",  port = 8087, auth = true }
    kafka_dlt_get        = { method = "GET",    path = "/api/v1/kafka/admin/dlt/{topic}",      target = "/api/v1/kafka/admin/dlt/{topic}",      port = 8087, auth = true }
    kafka_dlt_reprocess  = { method = "POST",   path = "/api/v1/kafka/admin/dlt/{topic}/reprocess", target = "/api/v1/kafka/admin/dlt/{topic}/reprocess", port = 8087, auth = true }

    # cupones-service (:8088)
    cupones_version_get  = { method = "GET",    path = "/api/v1/cupones/version",              target = "/api/v1/cupones/version",              port = 8088, auth = false }
    cupones_activos_get  = { method = "GET",    path = "/api/v1/cupones/activos",              target = "/api/v1/cupones/activos",              port = 8088, auth = false }
    cupones_validar_post = { method = "POST",   path = "/api/v1/cupones/validar",              target = "/api/v1/cupones/validar",              port = 8088, auth = true }
    cupones_sugerido_get = { method = "GET",    path = "/api/v1/cupones/sugerido",             target = "/api/v1/cupones/sugerido",             port = 8088, auth = true }
    cupones_get          = { method = "GET",    path = "/api/v1/cupones",                      target = "/api/v1/cupones",                      port = 8088, auth = true }
    cupones_post         = { method = "POST",   path = "/api/v1/cupones",                      target = "/api/v1/cupones",                      port = 8088, auth = true }
    cupones_id_put       = { method = "PUT",    path = "/api/v1/cupones/{id}",                 target = "/api/v1/cupones/{id}",                 port = 8088, auth = true }
    cupones_id_delete    = { method = "DELETE", path = "/api/v1/cupones/{id}",                 target = "/api/v1/cupones/{id}",                 port = 8088, auth = true }
    cupones_redenc_get   = { method = "GET",    path = "/api/v1/cupones/redenciones",          target = "/api/v1/cupones/redenciones",          port = 8088, auth = true }
    cupones_bloq_get     = { method = "GET",    path = "/api/v1/cupones/bloqueos",             target = "/api/v1/cupones/bloqueos",             port = 8088, auth = true }
    cupones_bloq_del     = { method = "DELETE", path = "/api/v1/cupones/bloqueos/{entityKey}", target = "/api/v1/cupones/bloqueos/{entityKey}", port = 8088, auth = true }
    cupones_ops_status   = { method = "GET",    path = "/api/v1/cupones/ops/listener/status",  target = "/api/v1/cupones/ops/listener/status",  port = 8088, auth = true }
    cupones_ops_stop     = { method = "POST",   path = "/api/v1/cupones/ops/listener/stop",    target = "/api/v1/cupones/ops/listener/stop",    port = 8088, auth = true }
    cupones_ops_start    = { method = "POST",   path = "/api/v1/cupones/ops/listener/start",   target = "/api/v1/cupones/ops/listener/start",   port = 8088, auth = true }
  }
}

resource "aws_apigatewayv2_integration" "backend" {
  for_each = local.backend_routes

  api_id                 = aws_apigatewayv2_api.backend.id
  integration_type       = "HTTP_PROXY"
  integration_method     = "ANY"
  integration_uri        = "http://${aws_eip.pedidos360.public_ip}:${each.value.port}${each.value.target}"
  payload_format_version = "1.0"
}

resource "aws_apigatewayv2_route" "backend" {
  for_each = local.backend_routes

  api_id             = aws_apigatewayv2_api.backend.id
  route_key          = "${each.value.method} ${each.value.path}"
  authorization_type = each.value.auth ? "CUSTOM" : "NONE"
  authorizer_id      = each.value.auth ? aws_apigatewayv2_authorizer.dual_jwt.id : null
  target             = "integrations/${aws_apigatewayv2_integration.backend[each.key].id}"
}
