# Усі змінні мають значення за замовчуванням — `terraform apply` працює без аргументів.

variable "aws_profile" {
  description = "Профіль AWS CLI. Профілю 'goit' не існує, правильний — 'goit-aws-mds'"
  type        = string
  default     = "goit-aws-mds"
}

variable "aws_region" {
  description = "Регіон AWS"
  type        = string
  default     = "eu-central-1"
}

variable "project" {
  description = "Префікс імен. IAM-ролі глобальні в акаунті, тож він обовʼязковий"
  type        = string
  default     = "goit-mlops06-pipeline"
}

# --- Мережа ----------------------------------------------------------------
# Власна VPC, а не спільна зі стеком Теми 3.
#
# Спокуса взяти чужу через data "aws_ecs_cluster" виглядає елегантно, але
# створює дедлок: data source обчислюється і під час destroy теж, тож якщо
# студент зніс Тему 3 раніше за пайплайн, знести пайплайн він уже НЕ ЗМОЖЕ.
# Детальніше — у розділі README «Чому ми не використали data sources».
#
# 10.0-10.3 зайняті модулями goit-aws-cloud-basics і Темою 3.
variable "vpc_cidr" {
  description = "CIDR власної VPC пайплайну"
  type        = string
  default     = "10.4.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "Публічні сабнети. Без NAT: таски мають публічний IP і тягнуть образ напряму"
  type        = list(string)
  default     = ["10.4.1.0/24", "10.4.2.0/24"]
}

# --- Тренування ------------------------------------------------------------
variable "task_cpu" {
  description = "CPU тренувальної таски (2048 = 2 vCPU). Fargate не має GPU"
  type        = number
  default     = 2048
}

variable "task_memory" {
  description = "Памʼять тренувальної таски, МБ"
  type        = number
  default     = 4096
}

variable "learning_rates" {
  description = "Гіперпараметри для Map-стану: кожен тренується окремою таскою паралельно"
  type        = list(number)
  default     = [0.003, 0.01, 0.03]
}

variable "cpu_architecture" {
  description = "ARM64 або X86_64. Приходить із Makefile за uname -m і МУСИТЬ збігатися з образом"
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

# --- Quality gate ----------------------------------------------------------
variable "min_margin" {
  description = "Наскільки нова модель має бути кращою за поточну. Просте '>' промоутило б шум"
  type        = number
  default     = 0.02
}

variable "min_accuracy" {
  description = "Абсолютний поріг точності на holdout"
  type        = number
  default     = 0.80
}

variable "min_class_recall" {
  description = "Мінімальний recall по класах. Ловить вироджену модель «завжди один клас»"
  type        = number
  default     = 0.50
}

# --- Ціль деплою -----------------------------------------------------------
# Звичайні рядки, а НЕ data sources — щоб пайплайн не залежав від того,
# чи піднятий зараз стек Теми 3. Якщо сервісу немає, крок Deploy ловить
# помилку і завершується станом DeploySkipped.
variable "inference_cluster_name" {
  description = "ECS-кластер інференсу (стек Теми 3)"
  type        = string
  default     = "goit-mlops06-cluster"
}

variable "inference_service_name" {
  description = "ECS-сервіс інференсу (стек Теми 3)"
  type        = string
  default     = "goit-mlops06-service"
}

variable "log_retention_days" {
  description = "Скільки днів тримати логи"
  type        = number
  default     = 1
}
