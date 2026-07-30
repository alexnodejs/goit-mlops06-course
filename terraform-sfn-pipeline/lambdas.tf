# Чотири Lambda-функції — «клей» пайплайну.
#
# Чому саме Lambda, а не ще одна ECS-таска на кожен крок: ці кроки — це
# розпакувати, порахувати хеші, прочитати JSON. Fargate додав би ~2 хвилини
# холодного старту на кожен. Але тренування Lambda не потягне: torch у
# ліміт розпакованого пакета (250 МБ) не влазить навіть близько.
# Звідси й правило: Lambda для I/O-звʼязки, ECS для обчислень.
#
# Функції НЕ в VPC навмисно. Їм потрібні лише публічні ендпоінти S3, ECS і
# Step Functions. У VPC вони отримали б ENI, які на destroy відчіплюються
# по 20-40 хвилин, а без NAT довелося б ставити Interface Endpoints
# по $7.2/місяць за штуку.

locals {
  lambda_steps = {
    validate = {
      timeout = 60
      memory  = 1024 # більше памʼяті = пропорційно більше CPU; zip читається швидше
      env = {
        MAX_ZIP_BYTES = "209715200"
      }
    }
    etl = {
      timeout = 300
      memory  = 2048
      env = {
        HOLDOUT_PREFIX  = "holdout/"
        DATASET_POINTER = "datasets/current.json"
      }
    }
    evaluate = {
      timeout = 60
      memory  = 512
      env = {
        MODEL_POINTER    = "models/current.json"
        MIN_MARGIN       = tostring(var.min_margin)
        MIN_ACCURACY     = tostring(var.min_accuracy)
        MIN_CLASS_RECALL = tostring(var.min_class_recall)
      }
    }
    promote = {
      timeout = 60
      memory  = 512
      env = {
        MODEL_POINTER = "models/current.json"
      }
    }
  }
}

data "archive_file" "step" {
  for_each = local.lambda_steps

  type        = "zip"
  source_file = "${path.module}/../lambdas/${each.key}/handler.py"
  output_path = "${path.module}/.build/${each.key}.zip"
}

# Log group оголошуємо ЯВНО. Якщо цього не зробити, Lambda створить його сама
# з політикою NEVER EXPIRE, Terraform про нього не знатиме, і після destroy
# він лишиться назавжди — накопичуючись з кожним циклом up/down.
resource "aws_cloudwatch_log_group" "lambda" {
  for_each = local.lambda_steps

  name              = "/aws/lambda/${var.project}-${each.key}"
  retention_in_days = var.log_retention_days
}

resource "aws_lambda_function" "step" {
  for_each = local.lambda_steps

  function_name = "${var.project}-${each.key}"
  role          = aws_iam_role.lambda[each.key].arn
  handler       = "handler.handler"
  runtime       = "python3.13"

  # Архітектура Lambda НЕ мусить збігатися з архітектурою ECS-таски: тут
  # чистий Python і boto3 з рантайму, жодних скомпільованих залежностей.
  # arm64 просто дешевший на 20%.
  architectures = ["arm64"]

  timeout     = each.value.timeout
  memory_size = each.value.memory

  filename = data.archive_file.step[each.key].output_path
  # Без цього рядка правки коду НЕ доїжджають у прод — рівно та сама пастка,
  # що й з тегом :latest у образів.
  source_code_hash = data.archive_file.step[each.key].output_base64sha256

  environment {
    variables = merge(each.value.env, { BUCKET = aws_s3_bucket.main.id })
  }

  depends_on = [aws_cloudwatch_log_group.lambda]
}
