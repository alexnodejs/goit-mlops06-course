# Власна мережа пайплайну. Порожня VPC, IGW і сабнети коштують $0/год —
# тому «самостійний модуль» тут не дорожчий за «спільну мережу», зате
# знімає залежність від того, чи піднятий стек Теми 3.

data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = { Name = "${var.project}-vpc" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "${var.project}-igw" }
}

resource "aws_subnet" "public" {
  count = length(var.public_subnet_cidrs)

  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = data.aws_availability_zones.available.names[count.index]
  map_public_ip_on_launch = true

  tags = { Name = "${var.project}-public-${count.index + 1}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }

  tags = { Name = "${var.project}-public-rt" }
}

resource "aws_route_table_association" "public" {
  count = length(aws_subnet.public)

  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# S3 Gateway Endpoint: трафік до S3 іде всередині мережі AWS, а не через
# інтернет-шлюз. Коштує $0/год і не тарифікує оброблені дані — на відміну
# від Interface Endpoint, який коштував би $7.2/місяць за штуку.
# Тренер качає сотні зображень із S3, тож це якраз доречно.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.public.id]

  tags = { Name = "${var.project}-s3-endpoint" }
}

resource "aws_security_group" "task" {
  name        = "${var.project}-task-sg"
  description = "Trainer task: outbound only"
  vpc_id      = aws_vpc.main.id

  # Вхідних правил немає взагалі: тренер нікому не служить, він лише
  # качає дані й вивантажує результат.
  egress {
    description = "All outbound (ECR, S3, CloudWatch)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.project}-task-sg" }
}
