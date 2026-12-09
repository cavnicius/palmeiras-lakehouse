# Kill switch: quando o orçamento chega a 100% ou o uso foge do normal, uma
# Lambda zera a concorrência da ingestão, desliga o agendamento, desativa o
# workgroup do Athena e para jobs e sessões do Glue. Diferente do freio do
# limits.tf, ele também interrompe o que é automático ou já está rodando.

resource "aws_sns_topic" "killswitch" {
  name = "${local.name}-killswitch"
}

resource "aws_sns_topic_policy" "killswitch" {
  arn = aws_sns_topic.killswitch.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = ["budgets.amazonaws.com", "cloudwatch.amazonaws.com"] }
      Action    = "SNS:Publish"
      Resource  = aws_sns_topic.killswitch.arn
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
      }
    }]
  })
}

resource "aws_sns_topic_subscription" "killswitch_email" {
  topic_arn = aws_sns_topic.killswitch.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

data "archive_file" "killswitch" {
  type        = "zip"
  source_file = "${path.module}/../src/killswitch/killswitch.py"
  output_path = "${path.module}/build/killswitch.zip"
}

resource "aws_iam_role" "killswitch" {
  name = "${local.name}-killswitch"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "lambda.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy_attachment" "killswitch_logs" {
  role       = aws_iam_role.killswitch.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

resource "aws_iam_role_policy" "killswitch" {
  name = "killswitch"
  role = aws_iam_role.killswitch.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "lambda:PutFunctionConcurrency"
        Resource = aws_lambda_function.ingestion.arn
      },
      {
        Effect   = "Allow"
        Action   = "events:DisableRule"
        Resource = aws_cloudwatch_event_rule.weekly.arn
      },
      {
        Effect   = "Allow"
        Action   = "athena:UpdateWorkGroup"
        Resource = aws_athena_workgroup.lake.arn
      },
      {
        Effect = "Allow"
        Action = [
          "glue:GetJobs",
          "glue:GetJobRuns",
          "glue:BatchStopJobRun",
          "glue:ListSessions",
          "glue:StopSession"
        ]
        Resource = "*"
      }
    ]
  })
}

resource "aws_lambda_function" "killswitch" {
  function_name    = "${local.name}-killswitch"
  role             = aws_iam_role.killswitch.arn
  runtime          = "python3.12"
  handler          = "killswitch.lambda_handler"
  filename         = data.archive_file.killswitch.output_path
  source_code_hash = data.archive_file.killswitch.output_base64sha256
  timeout          = 60

  environment {
    variables = {
      INGESTION_FUNCTION = aws_lambda_function.ingestion.function_name
      SCHEDULE_RULE      = aws_cloudwatch_event_rule.weekly.name
      WORKGROUP          = aws_athena_workgroup.lake.name
      GLUE_PREFIX        = local.name
    }
  }
}

resource "aws_sns_topic_subscription" "killswitch_lambda" {
  topic_arn = aws_sns_topic.killswitch.arn
  protocol  = "lambda"
  endpoint  = aws_lambda_function.killswitch.arn
}

resource "aws_lambda_permission" "sns" {
  statement_id  = "AllowSNS"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.killswitch.function_name
  principal     = "sns.amazonaws.com"
  source_arn    = aws_sns_topic.killswitch.arn
}

# Alarmes de uso: as métricas chegam em minutos, enquanto os dados de custo
# do Budgets atrasam horas. Disparam o kill switch antes do custo aparecer.

resource "aws_cloudwatch_metric_alarm" "ingestion_runaway" {
  alarm_name          = "${local.name}-ingestion-runaway"
  alarm_description   = "Ingestão roda 1x por semana; mais de 5 execuções em 1 hora é anormal."
  namespace           = "AWS/Lambda"
  metric_name         = "Invocations"
  dimensions          = { FunctionName = aws_lambda_function.ingestion.function_name }
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 5
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.killswitch.arn]
}

resource "aws_cloudwatch_metric_alarm" "athena_runaway" {
  alarm_name          = "${local.name}-athena-runaway"
  alarm_description   = "Mais de 5 GB lidos pelo Athena em 1 hora (US$ 0,025); os dados do projeto têm poucos MB."
  namespace           = "AWS/Athena"
  metric_name         = "ProcessedBytes"
  dimensions          = { WorkGroup = aws_athena_workgroup.lake.name }
  statistic           = "Sum"
  period              = 3600
  evaluation_periods  = 1
  threshold           = 5368709120
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.killswitch.arn]
}

# Proteção permanente do seu usuário: sem consultas no workgroup "primary"
# (que não tem limite) e sem sessões interativas do Glue.
resource "aws_iam_policy" "guardrails" {
  name = "${local.name}-guardrails"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Deny"
        Action   = "athena:StartQueryExecution"
        Resource = "arn:aws:athena:${var.region}:${data.aws_caller_identity.current.account_id}:workgroup/primary"
      },
      {
        Effect   = "Deny"
        Action   = "glue:CreateSession"
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_user_policy_attachment" "guardrails" {
  user       = var.admin_user
  policy_arn = aws_iam_policy.guardrails.arn
}

output "killswitch" { value = aws_lambda_function.killswitch.function_name }
