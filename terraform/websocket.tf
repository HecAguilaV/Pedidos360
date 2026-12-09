# ==============================================================================
# PEDIDOS360 - AWS WEBSOCKET SERVERLESS (Unidad 3 - Guia Telemetria Tiempo Real)
# Kafka -> DynamoDB -> DynamoDB Streams -> Lambda Streams -> API GW WebSocket (wss://)
# ==============================================================================

resource "aws_dynamodb_table" "conexiones_websocket" {
  name         = "ConexionesWebSocket"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "connectionId"

  attribute {
    name = "connectionId"
    type = "S"
  }

  tags = {
    Project = "Pedidos360"
    Unit    = "Unidad3-WebSocket"
  }
}

resource "aws_apigatewayv2_api" "websocket_api" {
  name                       = "pedidos360-websocket-api"
  protocol_type              = "WEBSOCKET"
  route_selection_expression = "$request.body.action"
}

resource "aws_apigatewayv2_stage" "websocket_prod" {
  api_id      = aws_apigatewayv2_api.websocket_api.id
  name        = "prod"
  auto_deploy = true
}

resource "aws_lambda_function" "ws_mensajero" {
  function_name = "pedidos360-ws-mensajero"
  role          = var.lab_role_arn
  handler       = "lambda_function.lambda_handler"
  runtime       = "python3.12"
  filename      = "${path.module}/../pedidos360-backend/lambda-websocket/mensajero.zip"
  timeout       = 10
  memory_size   = 256

  environment {
    variables = {
      CONNECTIONS_TABLE = aws_dynamodb_table.conexiones_websocket.name
      METRICS_URL       = "${aws_apigatewayv2_api.backend.api_endpoint}/api/v1/analytics/metrics"
    }
  }
}

resource "aws_apigatewayv2_integration" "ws_mensajero_integration" {
  api_id           = aws_apigatewayv2_api.websocket_api.id
  integration_type = "AWS_PROXY"
  integration_uri  = aws_lambda_function.ws_mensajero.invoke_arn
}

resource "aws_apigatewayv2_route" "ws_connect" {
  api_id    = aws_apigatewayv2_api.websocket_api.id
  route_key = "$connect"
  target    = "integrations/${aws_apigatewayv2_integration.ws_mensajero_integration.id}"
}

resource "aws_apigatewayv2_route" "ws_disconnect" {
  api_id    = aws_apigatewayv2_api.websocket_api.id
  route_key = "$disconnect"
  target    = "integrations/${aws_apigatewayv2_integration.ws_mensajero_integration.id}"
}

resource "aws_apigatewayv2_route" "ws_default" {
  api_id    = aws_apigatewayv2_api.websocket_api.id
  route_key = "$default"
  target    = "integrations/${aws_apigatewayv2_integration.ws_mensajero_integration.id}"
}

resource "aws_lambda_permission" "ws_apigw_invoke" {
  statement_id  = "apigw-ws-invoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.ws_mensajero.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.websocket_api.execution_arn}/*"
}

resource "aws_lambda_function" "ws_streams" {
  function_name = "pedidos360-ws-streams"
  role          = var.lab_role_arn
  handler       = "lambda_function.lambda_handler"
  runtime       = "python3.12"
  filename      = "${path.module}/../pedidos360-backend/lambda-websocket/streams.zip"
  timeout       = 15
  memory_size   = 256

  environment {
    variables = {
      CONNECTIONS_TABLE = aws_dynamodb_table.conexiones_websocket.name
      WS_CALLBACK_URL   = "https://${aws_apigatewayv2_api.websocket_api.id}.execute-api.${var.aws_region}.amazonaws.com/${aws_apigatewayv2_stage.websocket_prod.name}"
      METRICS_URL       = "${aws_apigatewayv2_api.backend.api_endpoint}/api/v1/analytics/metrics"
    }
  }
}

resource "aws_lambda_event_source_mapping" "interacciones_stream" {
  count             = var.create_dynamodb_tables ? 1 : 0
  event_source_arn  = aws_dynamodb_table.analytics["Pedidos360_Interacciones"].stream_arn
  function_name     = aws_lambda_function.ws_streams.arn
  starting_position = "LATEST"
  batch_size        = 10
}

resource "aws_lambda_event_source_mapping" "alertas_fraude_stream" {
  count             = var.create_dynamodb_tables ? 1 : 0
  event_source_arn  = aws_dynamodb_table.analytics["Pedidos360_AlertasFraude"].stream_arn
  function_name     = aws_lambda_function.ws_streams.arn
  starting_position = "LATEST"
  batch_size        = 10
}
