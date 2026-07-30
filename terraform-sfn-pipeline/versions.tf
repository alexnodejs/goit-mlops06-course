# archive потрібен, щоб пакувати Lambda-функції в .zip прямо під час apply —
# рівно так, як це описано в Темі 10: «Архіви .zip і деплой через terraform apply».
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
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.4"
    }
  }
}
