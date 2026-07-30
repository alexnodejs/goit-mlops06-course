# Тригер: новий .zip у incoming/ запускає state machine.

resource "aws_cloudwatch_event_rule" "new_batch" {
  name        = "${var.project}-new-batch"
  description = "Новий батч у incoming/ → запуск пайплайну дотренування"

  # ДВІ ПАСТКИ, НА ЯКИХ ЛЕГКО ЗАГОРІТИ:
  #
  # 1. Тут НЕМАЄ фільтра за detail.reason. Архів на кілька десятків мегабайтів
  #    AWS CLI завантажує multipart, і подія приходить із reason =
  #    CompleteMultipartUpload, а не PutObject. Фільтр за "PutObject" тихо
  #    зʼїдав би рівно ті батчі, які нас цікавлять.
  #
  # 2. Масив у EventBridge — це АБО, а не І. Запис
  #       "key": [{"prefix": "incoming/"}, {"suffix": ".zip"}]
  #    означає «будь-що в incoming/ АБО будь-який .zip де завгодно».
  #    Потрібен саме wildcard. Він враховує регістр: batch-1.ZIP не спрацює.
  event_pattern = jsonencode({
    source        = ["aws.s3"]
    "detail-type" = ["Object Created"]
    detail = {
      bucket = { name = [aws_s3_bucket.main.id] }
      object = { key = [{ wildcard = "incoming/*.zip" }] }
    }
  })

  depends_on = [aws_s3_bucket_notification.eventbridge]
}

# Куди діваються події, які не вдалося доставити. Безкоштовно в межах
# free tier, і відповідає на питання «а якщо ціль недоступна?».
resource "aws_sqs_queue" "dlq" {
  name                      = "${var.project}-dlq"
  message_retention_seconds = 86400
}

resource "aws_sqs_queue_policy" "dlq" {
  queue_url = aws_sqs_queue.dlq.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "events.amazonaws.com" }
      Action    = "sqs:SendMessage"
      Resource  = aws_sqs_queue.dlq.arn
      Condition = {
        ArnEquals = { "aws:SourceArn" = aws_cloudwatch_event_rule.new_batch.arn }
      }
    }]
  })
}

resource "aws_cloudwatch_event_target" "sfn" {
  rule     = aws_cloudwatch_event_rule.new_batch.name
  arn      = aws_sfn_state_machine.pipeline.arn
  role_arn = aws_iam_role.events.arn

  dead_letter_config {
    arn = aws_sqs_queue.dlq.arn
  }
}
