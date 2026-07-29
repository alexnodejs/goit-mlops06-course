# Усі змінні мають значення за замовчуванням — `terraform apply` працює без аргументів.

variable "aws_profile" {
  description = "Профіль AWS CLI. Увага: профілю 'goit' не існує, правильний — 'goit-aws-mds'"
  type        = string
  default     = "goit-aws-mds"
}

variable "aws_region" {
  description = "Регіон AWS"
  type        = string
  default     = "eu-central-1"
}

variable "project" {
  description = "Префікс імен усіх ресурсів. Мусить бути унікальним у межах акаунта: IAM-ролі глобальні"
  type        = string
  default     = "goit-mlops06"
}

# --- Мережа ----------------------------------------------------------------
# Окрема VPC, а не default. 10.3.0.0/16 обрано, щоб не плутатись з модулями
# репозиторію goit-aws-cloud-basics: там уже зайняті 10.0, 10.1 та 10.2.
variable "vpc_cidr" {
  description = "CIDR власної VPC"
  type        = string
  default     = "10.3.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "CIDR публічних сабнетів. Потрібні саме два: ALB вимагає мінімум дві AZ"
  type        = list(string)
  default     = ["10.3.1.0/24", "10.3.2.0/24"]
}

# --- Контейнер -------------------------------------------------------------
variable "container_port" {
  description = "Порт, який слухає uvicorn у контейнері"
  type        = number
  default     = 8000
}

variable "task_cpu" {
  description = "CPU-одиниці таски Fargate (1024 = 1 vCPU). Менше 512 torch стартує дуже довго"
  type        = number
  default     = 1024
}

variable "task_memory" {
  description = "Памʼять таски в МБ. torch + ResNet18 не влазять у 512"
  type        = number
  default     = 2048
}

variable "desired_count" {
  description = "Скільки копій сервісу тримати. Спробуйте 2 — і подивіться на served_by на сторінці"
  type        = number
  default     = 1
}

# --- Архітектура -----------------------------------------------------------
# Передається з Makefile за результатом `uname -m`. Збирати й запускати на
# ОДНІЙ архітектурі — найпростіший спосіб уникнути емуляції та падінь torch
# з "Illegal instruction".
variable "cpu_architecture" {
  description = "Архітектура Fargate: ARM64 (дешевше на 20%) або X86_64"
  type        = string
  default     = "ARM64"

  validation {
    condition     = contains(["ARM64", "X86_64"], var.cpu_architecture)
    error_message = "cpu_architecture має бути ARM64 або X86_64."
  }
}

variable "docker_platform" {
  description = "Платформа для docker build. Мусить відповідати cpu_architecture"
  type        = string
  default     = "linux/arm64"
}

# --- Різне -----------------------------------------------------------------
variable "log_retention_days" {
  description = "Скільки днів тримати логи. 1 день — щоб не платити за навчальне демо"
  type        = number
  default     = 1
}

variable "budget_email" {
  description = "Email для алерту про витрати. Порожньо — бюджет не створюється"
  type        = string
  default     = ""
}

variable "budget_limit_usd" {
  description = "Місячний ліміт витрат для алерту, USD"
  type        = number
  default     = 5
}
