# Власний ECS-кластер пайплайну. Порожній кластер коштує $0 — платимо лише
# за час роботи тренувальних тасок (~2.5 хв на прогін).

resource "aws_ecs_cluster" "pipeline" {
  name = "${var.project}-cluster"
}

resource "aws_cloudwatch_log_group" "trainer" {
  name              = "/ecs/${var.project}-trainer"
  retention_in_days = var.log_retention_days
}

resource "aws_ecs_task_definition" "trainer" {
  family                   = "${var.project}-trainer"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.task_execution.arn
  task_role_arn            = aws_iam_role.trainer_task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = var.cpu_architecture
  }

  container_definitions = jsonencode([
    {
      name      = "trainer"
      image     = local.trainer_ref
      essential = true

      environment = [
        # Fargate НЕ віддає AWS_REGION, а IMDS там немає — без цього
        # boto3 падає з NoRegionError. Найчастіша причина «чомусь не працює».
        { name = "AWS_REGION", value = var.aws_region },
        { name = "AWS_DEFAULT_REGION", value = var.aws_region },
        { name = "AWS_EC2_METADATA_DISABLED", value = "true" },

        # Тут НЕ 1, на відміну від образу інференсу: тренер має 2 vCPU,
        # і з одним потоком ми платили б за два ядра, використовуючи одне.
        { name = "OMP_NUM_THREADS", value = tostring(var.task_cpu / 1024) },
        { name = "LOCAL_OUT", value = "/tmp/candidate" },
      ]

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.trainer.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "trainer"
        }
      }
    }
  ])

  depends_on = [null_resource.trainer_build_push]
}
