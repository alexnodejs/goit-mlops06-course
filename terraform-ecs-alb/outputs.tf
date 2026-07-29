# Виводи. Переглянути після apply: terraform output

output "app_url" {
  description = "Головна адреса сервісу. Схема саме http:// — TLS тут немає"
  value       = "http://${aws_lb.main.dns_name}"
}

output "endpoints" {
  description = "Куди тикати"
  value = {
    ui      = "http://${aws_lb.main.dns_name}/"
    docs    = "http://${aws_lb.main.dns_name}/docs"
    health  = "http://${aws_lb.main.dns_name}/health"
    predict = "http://${aws_lb.main.dns_name}/predict"
  }
}

output "curl_example" {
  description = "Готова команда для термінала"
  value       = "curl -F \"file=@app/static/sample.jpg\" http://${aws_lb.main.dns_name}/predict"
}

output "image" {
  description = "Образ, який зараз розгорнуто. Тег — хеш вмісту app/"
  value       = local.image_ref
}

output "ecr_repository_url" {
  description = "URL ECR-репозиторію"
  value       = aws_ecr_repository.app.repository_url
}

output "log_group" {
  description = "CloudWatch log group з логами контейнера (make logs)"
  value       = aws_cloudwatch_log_group.app.name
}

output "cpu_architecture" {
  description = "Архітектура, під яку зібрано образ і запущено таску"
  value       = var.cpu_architecture
}

output "teardown" {
  description = "Як це все вимкнути"
  value       = "make down   # ≈ $0.10/год, поки працює"
}
