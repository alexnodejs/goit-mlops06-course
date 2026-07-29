# ECS Fargate: кластер, ролі, опис завдання та сервіс за балансувальником.

resource "aws_ecs_cluster" "main" {
  name = "${var.project}-cluster"
}

resource "aws_cloudwatch_log_group" "app" {
  name = "/ecs/${var.project}"
  # Один день: це навчальне демо, платити за зберігання логів немає сенсу.
  retention_in_days = var.log_retention_days
}

# ─────────────────────────────── IAM ────────────────────────────────────────
# Тут ДВІ різні ролі, і плутати їх — найпоширеніша помилка:
#
#   execution role — ким працює САМА ECS, поки готує контейнер до запуску:
#                    тягне образ з ECR, створює лог-стріми. Ваш код її не бачить.
#   task role      — ким працює ВАШ КОД усередині контейнера. Саме сюди
#                    додають доступ до S3, DynamoDB тощо.
data "aws_iam_policy_document" "ecs_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "execution" {
  # Увага: імена IAM-ролей ГЛОБАЛЬНІ в межах акаунта. Саме тому префікс
  # проєкту тут обовʼязковий — інакше цей модуль конфліктував би з іншими.
  name               = "${var.project}-ecs-execution-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json
}

resource "aws_iam_role_policy_attachment" "execution" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role" "task" {
  name               = "${var.project}-ecs-task-role"
  assume_role_policy = data.aws_iam_policy_document.ecs_assume.json
}

# Дозволи для ECS Exec (`make shell`). У Fargate немає SSH і немає хоста,
# куди можна зайти, — потрапити всередину таски можна лише через SSM-канал,
# і саме ці чотири дії його відкривають.
data "aws_iam_policy_document" "ecs_exec" {
  statement {
    actions = [
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "ecs_exec" {
  name   = "${var.project}-ecs-exec"
  role   = aws_iam_role.task.id
  policy = data.aws_iam_policy_document.ecs_exec.json
}

# ─────────────────────────── Мережева безпека ───────────────────────────────
resource "aws_security_group" "task" {
  name        = "${var.project}-task-sg"
  description = "Fargate task: traffic only from the ALB"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "App port from ALB only"
    from_port   = var.container_port
    to_port     = var.container_port
    protocol    = "tcp"
    # Не 0.0.0.0/0. Хоч таска й має публічний IP, достукатись до неї
    # напряму, в обхід балансувальника, не можна.
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    description = "All outbound (ECR, CloudWatch, SSM)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project}-task-sg" }
}

# ──────────────────────────── Опис завдання ─────────────────────────────────
resource "aws_ecs_task_definition" "app" {
  family                   = "${var.project}-task"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = var.task_cpu
  memory                   = var.task_memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task.arn

  runtime_platform {
    operating_system_family = "LINUX"
    # Приїжджає з Makefile за результатом uname -m. ARM64 (Graviton) на 20%
    # дешевший, і на Apple Silicon образ під нього збирається без емуляції.
    cpu_architecture = var.cpu_architecture
  }

  container_definitions = jsonencode([
    {
      name = "model-api"
      # Тег — хеш вмісту, тож будь-яка зміна коду створює НОВУ ревізію
      # завдання, і ECS реально розкочує оновлення (див. ecr.tf).
      image     = local.image_ref
      essential = true

      portMappings = [{
        containerPort = var.container_port
        protocol      = "tcp"
      }]

      environment = [
        # REDIS_URL тут навмисно НЕМАЄ: на Fargate сервіс переходить на кеш
        # у памʼяті. Той самий образ, інша конфігурація — 12-factor.
        { name = "TOP_K", value = "3" },
        { name = "MAX_UPLOAD_BYTES", value = "10485760" },
        # torch рахує кількість потоків по CPU хоста, а не по квоті таски.
        { name = "OMP_NUM_THREADS", value = "1" },
      ]

      # ECS НЕ використовує HEALTHCHECK з Dockerfile — його треба описати тут.
      # У slim-образі немає ні curl, ні wget, тому перевіряємо через Python.
      healthCheck = {
        command  = ["CMD-SHELL", "python -c \"import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:${var.container_port}/health', timeout=4).status == 200 else 1)\""]
        interval = 30
        timeout  = 5
        retries  = 3
        # Запас на завантаження torch і моделі при холодному старті.
        startPeriod = 90
      }

      logConfiguration = {
        logDriver = "awslogs"
        options = {
          "awslogs-group"         = aws_cloudwatch_log_group.app.name
          "awslogs-region"        = var.aws_region
          "awslogs-stream-prefix" = "model-api"
        }
      }
    }
  ])
}

# ──────────────────────────────── Сервіс ────────────────────────────────────
resource "aws_ecs_service" "app" {
  name            = "${var.project}-service"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.app.arn
  desired_count   = var.desired_count
  launch_type     = "FARGATE"

  # Дозволяє `make shell` зайти всередину живого контейнера.
  enable_execute_command = true

  # Дає destroy знести сервіс, навіть якщо він застряг у невдалому деплої.
  force_delete = true

  network_configuration {
    subnets         = aws_subnet.public[*].id
    security_groups = [aws_security_group.task.id]
    # ОБОВʼЯЗКОВО true. Без публічного IP і без NAT Gateway таска не зможе
    # витягнути образ з ECR і помре з CannotPullContainerError хвилини за три.
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.app.arn
    # Мусить точно збігатися з іменем контейнера в task definition.
    container_name = "model-api"
    container_port = var.container_port
  }

  # Скільки часу ALB НЕ вбиває таску, навіть якщо health check не проходить.
  # Образ ~400 МБ у стиснутому вигляді тягнеться 30-60 с, потім ще
  # завантаження torch і моделі. Зі стандартними 60 с балансувальник убивав
  # би таску просто посеред завантаження образу — і так по колу, вічно.
  health_check_grace_period_seconds = 180

  # desired_count = 1 і 0% мінімуму: під час оновлення стару таску спочатку
  # гасять, потім піднімають нову. Це дає коротку паузу, зате не подвоює
  # рахунок. Для продакшну робили б навпаки.
  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100

  # Якщо новий образ не піднімається — ECS сам відкотиться замість того,
  # щоб висіти в невдалому деплої, поки не закінчиться таймаут.
  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  # Ключова річ для чесної «однієї команди»: apply завершується не тоді,
  # коли AWS прийняв запит, а коли сервіс реально віддає 200 через ALB.
  wait_for_steady_state = true

  timeouts {
    create = "15m"
    update = "15m"
    delete = "15m"
  }

  # aws_lb_listener тут ОБОВʼЯЗКОВО. Без нього apply падає секунд через
  # тридцять з InvalidParameterException: target group ... does not have
  # an associated load balancer.
  depends_on = [
    aws_lb_listener.http,
    null_resource.docker_build_push,
    aws_iam_role_policy_attachment.execution,
  ]
}
