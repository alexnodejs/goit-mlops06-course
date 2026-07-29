# Вимоги до версій Terraform та провайдерів.
# null потрібен для null_resource, який збирає та пушить Docker-образ.
terraform {
  required_version = ">= 1.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    null = {
      source  = "hashicorp/null"
      version = "~> 3.0"
    }
  }
}
