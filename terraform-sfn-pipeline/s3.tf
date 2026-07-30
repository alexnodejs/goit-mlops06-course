# Єдиний бакет — і сховище даних, і реєстр моделей.
#
# Розкладка:
#   incoming/batch-N.zip      сюди студент кладе батч — це тригер пайплайну
#   holdout/<клас>/*.jpg      заморожений набір для оцінки, НІКОЛИ не змінюється
#   raw/<batch-id>/<клас>/    розпаковані батчі, незмінні
#   runs/<run-id>/            маніфест і кандидати конкретного прогону
#   models/<версія>/          незмінні артефакти моделей
#   models/current.json       ЄДИНИЙ змінний обʼєкт — вказівник на «Production»
#   datasets/current.json     другий змінний — список накопичених батчів

locals {
  bucket_name = "${var.project}-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket" "main" {
  bucket = local.bucket_name

  # Навчальне демо: destroy має зносити бакет разом із вмістом.
  force_destroy = true

  tags = { Name = local.bucket_name }
}

resource "aws_s3_bucket_public_access_block" "main" {
  bucket = aws_s3_bucket.main.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "main" {
  bucket = aws_s3_bucket.main.id
  rule { object_ownership = "BucketOwnerEnforced" }
}

# SSE-S3, а не SSE-KMS: KMS вимагав би kms:Decrypt у кожної ролі, що читає
# дані, плюс $1/місяць за ключ і оплату за запити — за нульового виграшу тут.
resource "aws_s3_bucket_server_side_encryption_configuration" "main" {
  bucket = aws_s3_bucket.main.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Версіонування вмикаємо заради умовних записів вказівників і можливості
# побачити історію промоцій. Старі версії живуть один день.
resource "aws_s3_bucket_versioning" "main" {
  bucket = aws_s3_bucket.main.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_lifecycle_configuration" "main" {
  bucket     = aws_s3_bucket.main.id
  depends_on = [aws_s3_bucket_versioning.main]

  rule {
    id     = "expire-noncurrent"
    status = "Enabled"
    filter {}

    noncurrent_version_expiration { noncurrent_days = 1 }

    # Обірване multipart-завантаження не видно в консолі, але за нього
    # платять, і воно може заблокувати видалення бакета.
    abort_incomplete_multipart_upload { days_after_initiation = 1 }
  }
}

# ГОЛОВНЕ: вмикає надсилання подій S3 у EventBridge.
#
# В акаунті НЕМАЄ жодного CloudTrail-трейла, тож шлях через data events
# недоступний (і коштував би грошей). Ця опція — безкоштовна, вмикається
# на рівні бакета й не має жодних фільтрів: уся фільтрація живе в правилі.
resource "aws_s3_bucket_notification" "eventbridge" {
  bucket      = aws_s3_bucket.main.id
  eventbridge = true
}

# Вказівник на «поточну продакшн-модель». Створюємо порожнім, щоб перший
# запуск Evaluate не впав на NoSuchKey.
#
# ignore_changes ТУТ ОБОВʼЯЗКОВИЙ. Без нього кожен наступний `terraform apply`
# бачив би різницю (пайплайн уже записав туди справжню модель) і ТИХО
# ВІДКОЧУВАВ БИ промоутовану модель у null.
resource "aws_s3_object" "model_pointer" {
  bucket       = aws_s3_bucket.main.id
  key          = "models/current.json"
  content_type = "application/json"
  content = jsonencode({
    version          = null
    model_key        = null
    sha256           = null
    holdout_accuracy = 0.0
    classes          = []
  })

  lifecycle {
    ignore_changes = [content, etag, content_base64]
  }
}
