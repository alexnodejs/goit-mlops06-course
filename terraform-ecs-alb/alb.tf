# Application Load Balancer — стабільна точка входу.
#
# Навіщо він, якщо таска й так має публічний IP: цей IP змінюється при
# КОЖНОМУ перестворенні таски. ALB дає постійне DNS-імʼя, яке можна дати
# студентам заздалегідь, і вміє розкидати запити між кількома копіями.

resource "aws_security_group" "alb" {
  name        = "${var.project}-alb-sg"
  description = "ALB: HTTP from the internet"
  vpc_id      = aws_vpc.main.id

  ingress {
    description = "HTTP from anywhere"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    description = "All outbound"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project}-alb-sg" }
}

resource "aws_lb" "main" {
  name               = "${var.project}-alb"
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id

  # Явно false, щоб ніхто не увімкнув захист у консолі й потім не зміг
  # виконати terraform destroy.
  enable_deletion_protection = false

  # 60 секунд за замовчуванням; для ResNet18 вистачає з запасом,
  # але велика модель або batch-інференс можуть впертись саме сюди.
  idle_timeout = 60

  tags = { Name = "${var.project}-alb" }
}

resource "aws_lb_target_group" "app" {
  name     = "${var.project}-tg"
  port     = var.container_port
  protocol = "HTTP"
  vpc_id   = aws_vpc.main.id

  # ОБОВʼЯЗКОВО "ip" для Fargate: у режимі awsvpc таска має власний ENI,
  # а не порт на хості. З дефолтним "instance" сервіс просто не зареєструється.
  target_type = "ip"

  # Дефолт — 300 секунд. Саме через нього `terraform destroy` вміє мовчати
  # пʼять хвилин на порожньому місці.
  deregistration_delay = 10

  health_check {
    path     = "/health"
    matcher  = "200"
    protocol = "HTTP"

    interval = 15
    timeout  = 5
    # healthy через ~30 с після першої вдалої відповіді,
    # unhealthy — лише після 45 с поспіль поганих.
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }

  tags = { Name = "${var.project}-tg" }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}
