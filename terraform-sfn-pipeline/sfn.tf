# State machine — серце Теми 10.
#
# Визначення лежить в окремому файлі state_machine.asl.json, а не інлайном
# у jsonencode: так у нього читабельні діфи, працює підсвітка синтаксису,
# і `terraform fmt -check` не свариться на величезний вкладений блок.

resource "aws_cloudwatch_log_group" "sfn" {
  name              = "/aws/vendedlogs/states/${var.project}"
  retention_in_days = var.log_retention_days
}

locals {
  state_machine = templatefile("${path.module}/state_machine.asl.json", {
    validate_arn = aws_lambda_function.step["validate"].arn
    etl_arn      = aws_lambda_function.step["etl"].arn
    evaluate_arn = aws_lambda_function.step["evaluate"].arn
    promote_arn  = aws_lambda_function.step["promote"].arn

    cluster_arn         = aws_ecs_cluster.pipeline.arn
    task_definition_arn = aws_ecs_task_definition.trainer.arn
    container_name      = "trainer"
    subnets             = jsonencode(aws_subnet.public[*].id)
    security_group      = aws_security_group.task.id

    learning_rates  = jsonencode(var.learning_rates)
    max_concurrency = length(var.learning_rates)

    inference_cluster = var.inference_cluster_name
    inference_service = var.inference_service_name
  })
}

# jsondecode тут не заради значення, а заради ПЕРЕВІРКИ: якщо в шаблоні
# зламався JSON, apply впаде на етапі plan із зрозумілою помилкою, а не
# через хвилину на боці AWS.
resource "aws_sfn_state_machine" "pipeline" {
  name       = var.project
  role_arn   = aws_iam_role.sfn.arn
  type       = "STANDARD" # Express не підтримує .sync і обмежений 5 хвилинами
  definition = jsonencode(jsondecode(local.state_machine))

  logging_configuration {
    # Суфікс ":*" обовʼязковий, інакше apply падає з InvalidArn.
    log_destination        = "${aws_cloudwatch_log_group.sfn.arn}:*"
    include_execution_data = true
    level                  = "ALL"
  }

  # Дає карту сервісу в консолі — на проєкторі виглядає переконливо,
  # 100 тис. трейсів на місяць безкоштовні.
  tracing_configuration {
    enabled = true
  }

  tags = { Name = var.project }
}
