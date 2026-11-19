# One HTTP API + one Lambda for everything dynamic:
#   POST /lead   quote form          -> sks-leads    + email
#   POST /hit    page-view beacon    -> sks-stats    (daily counters, no cookies)
#   GET  /stats  visitor report      <- sks-stats
#   GET  /slots  open booking times  <- sks-bookings
#   POST /book   claim a slot        -> sks-bookings + email (conditional write: no double booking)

resource "aws_dynamodb_table" "leads" {
  name         = "sks-leads"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"
  attribute {
    name = "id"
    type = "S"
  }
  point_in_time_recovery {
    enabled = true
  }
  server_side_encryption {
    enabled = true
  }
}

resource "aws_dynamodb_table" "stats" {
  name         = "sks-stats"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk" # site
  range_key    = "sk" # YYYY-MM-DD#/path
  attribute {
    name = "pk"
    type = "S"
  }
  attribute {
    name = "sk"
    type = "S"
  }
  server_side_encryption {
    enabled = true
  }
}

resource "aws_dynamodb_table" "bookings" {
  name         = "sks-bookings"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk" # site#barber#date
  range_key    = "sk" # HH:MM
  attribute {
    name = "pk"
    type = "S"
  }
  attribute {
    name = "sk"
    type = "S"
  }
  ttl {
    attribute_name = "expires_at" # demo bookings clean themselves up after 30 days
    enabled        = true
  }
  point_in_time_recovery {
    enabled = true
  }
  server_side_encryption {
    enabled = true
  }
}

resource "aws_sns_topic" "alerts" {
  name = "sks-alerts"
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.lead_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.lead_email
}

data "archive_file" "api" {
  type        = "zip"
  source_file = "${path.module}/lambda/api.py"
  output_path = "${path.module}/.build/api.zip"
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "api" {
  name               = "sks-api"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "api" {
  statement {
    sid       = "Leads"
    actions   = ["dynamodb:PutItem"]
    resources = [aws_dynamodb_table.leads.arn]
  }
  statement {
    sid       = "Stats"
    actions   = ["dynamodb:UpdateItem", "dynamodb:Query"]
    resources = [aws_dynamodb_table.stats.arn]
  }
  statement {
    sid       = "Bookings"
    actions   = ["dynamodb:PutItem", "dynamodb:Query"]
    resources = [aws_dynamodb_table.bookings.arn]
  }
  statement {
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
  }
  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.api.arn}:*"]
  }
}

resource "aws_iam_role_policy" "api" {
  name   = "api"
  role   = aws_iam_role.api.id
  policy = data.aws_iam_policy_document.api.json
}

resource "aws_cloudwatch_log_group" "api" {
  name              = "/aws/lambda/sks-api"
  retention_in_days = 30
}

resource "aws_lambda_function" "api" {
  function_name    = "sks-api"
  role             = aws_iam_role.api.arn
  runtime          = "python3.12"
  handler          = "api.handler"
  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256
  timeout          = 10
  memory_size      = 256
  environment {
    variables = {
      LEADS_TABLE    = aws_dynamodb_table.leads.name
      STATS_TABLE    = aws_dynamodb_table.stats.name
      BOOKINGS_TABLE = aws_dynamodb_table.bookings.name
      TOPIC          = aws_sns_topic.alerts.arn
      SITES          = join(",", concat(["studio"], keys(var.clients)))
    }
  }
  depends_on = [aws_cloudwatch_log_group.api, aws_iam_role_policy.api]
}

resource "aws_apigatewayv2_api" "api" {
  name          = "sks-api"
  protocol_type = "HTTP"
  # Any origin: these endpoints are public forms and counters by design (throttled below), and client sites
  # on free CloudFront addresses can't be listed here without a dependency loop.
  cors_configuration {
    allow_origins = ["*"]
    allow_methods = ["GET", "POST"]
    allow_headers = ["content-type"]
    max_age       = 3600
  }
}

resource "aws_apigatewayv2_integration" "api" {
  api_id                 = aws_apigatewayv2_api.api.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
}

locals {
  routes = ["POST /lead", "POST /hit", "GET /stats", "GET /slots", "POST /book"]
}

resource "aws_apigatewayv2_route" "r" {
  for_each  = toset(local.routes)
  api_id    = aws_apigatewayv2_api.api.id
  route_key = each.value
  target    = "integrations/${aws_apigatewayv2_integration.api.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.api.id
  name        = "$default"
  auto_deploy = true
  default_route_settings {
    throttling_burst_limit = 20
    throttling_rate_limit  = 10
  }
  # Forms that write get a much tighter limit than page views.
  dynamic "route_settings" {
    for_each = toset(["POST /lead", "POST /book"])
    content {
      route_key              = route_settings.value
      throttling_burst_limit = 5
      throttling_rate_limit  = 1
    }
  }
  depends_on = [aws_apigatewayv2_route.r]
}

resource "aws_lambda_permission" "api" {
  statement_id  = "AllowHttpApi"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.api.execution_arn}/*/*"
}
