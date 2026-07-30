# Вісім ролей — по одній на кожну роль у пайплайні.
#
# Тема 12 вимагає розділення: training-role, deployment-role, inference-role.
# Тут воно доведене до кінця, і головне обмеження таке:
#
#   ПИСАТИ в models/* може РІВНО ОДНА роль — lambda_promote.
#
# Тренер може класти кандидатів у runs/, але не може оголосити свою модель
# продакшн-моделлю. Промоут — окреме рішення окремої ролі після quality gate.
# Це і є «Immutable Artifacts» зі слайдів, виражене в правах, а не в домовленості.
#
# Імена IAM-ролей ГЛОБАЛЬНІ в межах акаунта, тому префікс var.project обовʼязковий.

locals {
  bucket_arn = aws_s3_bucket.main.arn
}

# ─────────────────────────── хто може приймати ролі ──────────────────────────
data "aws_iam_policy_document" "assume_ecs_task" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "assume_lambda" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "assume_states" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["states.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "assume_events" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
  }
}

# ────────────────────────────── ECS: дві ролі ────────────────────────────────
# execution role — ким працює САМА ECS, поки готує контейнер (тягне образ,
# створює лог-стріми). Код тренера її не бачить.
resource "aws_iam_role" "task_execution" {
  name               = "${var.project}-ecs-execution"
  assume_role_policy = data.aws_iam_policy_document.assume_ecs_task.json
}

resource "aws_iam_role_policy_attachment" "task_execution" {
  role       = aws_iam_role.task_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# task role — ким працює КОД тренера. Саме сюди дають доступ до даних.
resource "aws_iam_role" "trainer_task" {
  name               = "${var.project}-trainer-task"
  assume_role_policy = data.aws_iam_policy_document.assume_ecs_task.json
}

data "aws_iam_policy_document" "trainer_task" {
  statement {
    sid       = "ReadTrainingData"
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/raw/*", "${local.bucket_arn}/holdout/*", "${local.bucket_arn}/runs/*"]
  }
  statement {
    sid       = "WriteCandidatesOnly"
    actions   = ["s3:PutObject"]
    resources = ["${local.bucket_arn}/runs/*"]
  }
  statement {
    sid = "ListBucket"
    # s3:ListBucket береться від АРНа БАКЕТА, а s3:GetObject — від АРНа
    # ОБʼЄКТА. Плутанина між ними — класика.
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
  }
}

resource "aws_iam_role_policy" "trainer_task" {
  name   = "${var.project}-trainer-task"
  role   = aws_iam_role.trainer_task.id
  policy = data.aws_iam_policy_document.trainer_task.json
}

# ──────────────────────────── Lambda: чотири ролі ────────────────────────────
resource "aws_iam_role" "lambda" {
  for_each = toset(["validate", "etl", "evaluate", "promote"])

  name               = "${var.project}-lambda-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.assume_lambda.json
}

resource "aws_iam_role_policy_attachment" "lambda_logs" {
  for_each = aws_iam_role.lambda

  role       = each.value.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole"
}

data "aws_iam_policy_document" "lambda_validate" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/incoming/*"]
  }
}

data "aws_iam_policy_document" "lambda_etl" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/incoming/*", "${local.bucket_arn}/datasets/*"]
  }
  statement {
    actions   = ["s3:PutObject"]
    resources = ["${local.bucket_arn}/raw/*", "${local.bucket_arn}/runs/*", "${local.bucket_arn}/datasets/*"]
  }
  statement {
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
  }
}

data "aws_iam_policy_document" "lambda_evaluate" {
  statement {
    # Лише читання. Оцінювач нічого не змінює — рішення ухвалює, застосовує інший.
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/runs/*", "${local.bucket_arn}/models/*"]
  }
  statement {
    actions   = ["s3:ListBucket"]
    resources = [local.bucket_arn]
  }
}

data "aws_iam_policy_document" "lambda_promote" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${local.bucket_arn}/runs/*", "${local.bucket_arn}/models/*"]
  }
  statement {
    sid = "OnlyRoleAllowedToWriteModels"
    # ЄДИНА роль у системі, яка може писати в models/.
    actions   = ["s3:PutObject"]
    resources = ["${local.bucket_arn}/models/*"]
  }
}

resource "aws_iam_role_policy" "lambda" {
  for_each = {
    validate = data.aws_iam_policy_document.lambda_validate.json
    etl      = data.aws_iam_policy_document.lambda_etl.json
    evaluate = data.aws_iam_policy_document.lambda_evaluate.json
    promote  = data.aws_iam_policy_document.lambda_promote.json
  }

  name   = "${var.project}-lambda-${each.key}"
  role   = aws_iam_role.lambda[each.key].id
  policy = each.value
}

# ─────────────────────────── Step Functions: одна роль ───────────────────────
resource "aws_iam_role" "sfn" {
  name               = "${var.project}-sfn"
  assume_role_policy = data.aws_iam_policy_document.assume_states.json
}

data "aws_iam_policy_document" "sfn" {
  statement {
    sid       = "InvokeLambdas"
    actions   = ["lambda:InvokeFunction"]
    resources = [for f in aws_lambda_function.step : f.arn]
  }

  statement {
    sid       = "RunTrainer"
    actions   = ["ecs:RunTask"]
    resources = ["${aws_ecs_task_definition.trainer.arn_without_revision}:*", aws_ecs_task_definition.trainer.arn_without_revision]
  }

  statement {
    sid = "ManageTrainerTasks"
    # ARN конкретної таски наперед невідомий, тож "*" з умовою на кластер.
    actions   = ["ecs:StopTask", "ecs:DescribeTasks"]
    resources = ["*"]
  }

  statement {
    sid       = "PassTaskRoles"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.task_execution.arn, aws_iam_role.trainer_task.arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["ecs-tasks.amazonaws.com"]
    }
  }

  statement {
    sid = "SyncIntegrationManagedRule"
    # Без цього ПЕРШИЙ ЖЕ запуск .sync падає: Step Functions створює на
    # дефолтній шині керовану правилу, щоб дізнатись про завершення таски.
    actions   = ["events:PutTargets", "events:PutRule", "events:DescribeRule"]
    resources = ["arn:aws:events:${var.aws_region}:${data.aws_caller_identity.current.account_id}:rule/StepFunctionsGetEventsForECSTaskRule"]
  }

  statement {
    sid     = "DeployInferenceService"
    actions = ["ecs:UpdateService", "ecs:DescribeServices"]
    resources = [
      "arn:aws:ecs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:service/${var.inference_cluster_name}/${var.inference_service_name}"
    ]
  }

  statement {
    sid = "StateMachineLogging"
    # Це один із небагатьох випадків, коли Resource: "*" справді необхідний —
    # API доставки логів не підтримує звуження ресурсу.
    actions = [
      "logs:CreateLogDelivery", "logs:GetLogDelivery", "logs:UpdateLogDelivery",
      "logs:DeleteLogDelivery", "logs:ListLogDeliveries", "logs:PutResourcePolicy",
      "logs:DescribeResourcePolicies", "logs:DescribeLogGroups",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "XRay"
    actions   = ["xray:PutTraceSegments", "xray:PutTelemetryRecords", "xray:GetSamplingRules", "xray:GetSamplingTargets"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "sfn" {
  name   = "${var.project}-sfn"
  role   = aws_iam_role.sfn.id
  policy = data.aws_iam_policy_document.sfn.json
}

# ───────────────────────── EventBridge: одна роль ────────────────────────────
resource "aws_iam_role" "events" {
  name               = "${var.project}-events"
  assume_role_policy = data.aws_iam_policy_document.assume_events.json
}

data "aws_iam_policy_document" "events" {
  statement {
    actions   = ["states:StartExecution"]
    resources = [aws_sfn_state_machine.pipeline.arn]
  }
}

resource "aws_iam_role_policy" "events" {
  name   = "${var.project}-events"
  role   = aws_iam_role.events.id
  policy = data.aws_iam_policy_document.events.json
}
