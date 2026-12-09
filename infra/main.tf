terraform {
  required_version = ">= 1.5"
  required_providers {
    aws     = { source = "hashicorp/aws", version = "~> 5.0" }
    archive = { source = "hashicorp/archive", version = "~> 2.0" }
  }
}

provider "aws" {
  region = var.region
}

variable "region" { default = "us-east-1" }
variable "season" { default = "2026" }
variable "alert_email" { type = string }
variable "token_parameter" { default = "/palmeiras/football-data-token" }

data "aws_caller_identity" "current" {}

locals {
  name = "palmeiras-lakehouse"
}

resource "aws_s3_bucket" "lake" {
  bucket = "${local.name}-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket_public_access_block" "lake" {
  bucket                  = aws_s3_bucket.lake.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "archive_file" "ingestion" {
  type        = "zip"
  source_file = "${path.module}/../src/ingestion/handler.py"
  output_path = "${path.module}/build/ingestion.zip"
}

resource "aws_iam_role" "lambda" {
  name = "${local.name}-ingestion"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "logs" {
  role       = aws_iam_role.lambda.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "ingestion" {
  name = "ingestion"
  role = aws_iam_role.lambda.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "s3:PutObject"
        Resource = "${aws_s3_bucket.lake.arn}/bronze/*"
      },
      {
        Effect   = "Allow"
        Action   = "ssm:GetParameter"
        Resource = "arn:aws:ssm:${var.region}:${data.aws_caller_identity.current.account_id}:parameter${var.token_parameter}"
      }
    ]
  })
}

resource "aws_lambda_function" "ingestion" {
  function_name    = "${local.name}-ingestion"
  role             = aws_iam_role.lambda.arn
  runtime          = "python3.12"
  handler          = "handler.lambda_handler"
  filename         = data.archive_file.ingestion.output_path
  source_code_hash = data.archive_file.ingestion.output_base64sha256
  timeout          = 60

  environment {
    variables = {
      BUCKET          = aws_s3_bucket.lake.bucket
      SEASON          = var.season
      TOKEN_PARAMETER = var.token_parameter
    }
  }
}

# Semanal: a temporada 2026 já terminou.
resource "aws_cloudwatch_event_rule" "weekly" {
  name                = "${local.name}-weekly"
  schedule_expression = "cron(0 12 ? * MON *)"
}

resource "aws_cloudwatch_event_target" "ingestion" {
  rule = aws_cloudwatch_event_rule.weekly.name
  arn  = aws_lambda_function.ingestion.arn
}

resource "aws_lambda_permission" "events" {
  statement_id  = "AllowEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.ingestion.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.weekly.arn
}

resource "aws_budgets_budget" "monthly" {
  name         = "${local.name}-monthly"
  budget_type  = "COST"
  limit_amount = "5"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 50
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.alert_email]
  }

  # Em 100%, o SNS aciona o kill switch (killswitch.tf).
  notification {
    comparison_operator       = "GREATER_THAN"
    threshold                 = 100
    threshold_type            = "PERCENTAGE"
    notification_type         = "ACTUAL"
    subscriber_sns_topic_arns = [aws_sns_topic.killswitch.arn]
  }

  depends_on = [aws_sns_topic_policy.killswitch]
}

output "bucket" { value = aws_s3_bucket.lake.bucket }
output "lambda" { value = aws_lambda_function.ingestion.function_name }
