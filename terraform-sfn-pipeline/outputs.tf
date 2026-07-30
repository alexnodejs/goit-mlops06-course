output "bucket" {
  description = "Бакет даних і реєстру моделей"
  value       = aws_s3_bucket.main.id
}

output "state_machine_arn" {
  description = "ARN state machine (make watch-pipeline)"
  value       = aws_sfn_state_machine.pipeline.arn
}

output "console_url" {
  description = "Граф виконань у консолі — головна демонстраційна поверхня уроку"
  value       = "https://${var.aws_region}.console.aws.amazon.com/states/home?region=${var.aws_region}#/statemachines/view/${aws_sfn_state_machine.pipeline.arn}"
}

output "trainer_image" {
  description = "Образ тренера. Тег — хеш вмісту training/"
  value       = local.trainer_ref
}

output "upload_command" {
  description = "Як запустити пайплайн вручну"
  value       = "aws s3 cp batch.zip s3://${aws_s3_bucket.main.id}/incoming/ --profile ${var.aws_profile}"
}

output "quality_gate" {
  description = "Умови промоції моделі"
  value       = "точність >= поточна + ${var.min_margin}, і >= ${var.min_accuracy}, і min recall по класах >= ${var.min_class_recall}"
}
