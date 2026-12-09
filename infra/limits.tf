# Freio de gastos: ao atingir 100% do orçamento, o AWS Budgets anexa uma
# política que bloqueia novas execuções. Não é um teto rígido: os dados de
# custo chegam com horas de atraso.

variable "admin_user" {
  type        = string
  description = "Nome do usuário IAM que você usa no console"
}

resource "aws_iam_policy" "freeze" {
  name = "${local.name}-freeze"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Deny"
      Action = [
        "lambda:InvokeFunction",
        "s3:PutObject",
        "athena:StartQueryExecution",
        "glue:StartJobRun",
        "glue:StartCrawler",
        "glue:CreateSession"
      ]
      Resource = "*"
    }]
  })
}

resource "aws_iam_role" "budget_action" {
  name = "${local.name}-budget-action"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Action    = "sts:AssumeRole"
      Principal = { Service = "budgets.amazonaws.com" }
    }]
  })
}

resource "aws_iam_role_policy" "budget_action" {
  name = "attach-freeze"
  role = aws_iam_role.budget_action.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "iam:AttachRolePolicy",
        "iam:DetachRolePolicy",
        "iam:AttachUserPolicy",
        "iam:DetachUserPolicy"
      ]
      Resource = "*"
      Condition = {
        ArnEquals = { "iam:PolicyARN" = aws_iam_policy.freeze.arn }
      }
    }]
  })
}

resource "aws_budgets_budget_action" "freeze" {
  budget_name        = aws_budgets_budget.monthly.name
  action_type        = "APPLY_IAM_POLICY"
  approval_model     = "AUTOMATIC"
  notification_type  = "ACTUAL"
  execution_role_arn = aws_iam_role.budget_action.arn

  action_threshold {
    action_threshold_type  = "PERCENTAGE"
    action_threshold_value = 100
  }

  definition {
    iam_action_definition {
      policy_arn = aws_iam_policy.freeze.arn
      roles      = [aws_iam_role.lambda.name]
      users      = [var.admin_user]
    }
  }

  subscriber {
    address           = var.alert_email
    subscription_type = "EMAIL"
  }

  depends_on = [aws_iam_role_policy.budget_action]
}
