# Профіль і регіон беруться зі змінних, тож студент з іншим акаунтом
# нічого не редагує в коді:
#     terraform apply -var="aws_profile=МІЙ_ПРОФІЛЬ"
#
# default_tags вішає теги на КОЖЕН ресурс модуля — так потім легко знайти
# й порахувати все, що створив цей урок (make status).
data "aws_caller_identity" "current" {}

provider "aws" {
  profile = var.aws_profile
  region  = var.aws_region

  default_tags {
    tags = {
      Project   = "goit-mlops06-course"
      Lesson    = "tema-3-containerization"
      ManagedBy = "terraform"
    }
  }
}
