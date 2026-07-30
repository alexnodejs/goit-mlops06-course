# ECR тренера — окремий репозиторій, не той, у якому лежить образ інференсу.
#
# Причина не в розмірі: terraform-ecs-alb/ecr.tf рахує тег продакшн-образу як
# md5 від app/*.py. Якби тренувальний код лежав у app/, кожна правка train.py
# міняла б тег образу інференсу й спричиняла зайвий чотирихвилинний редеплой
# живого сервісу. Плюс тренеру потрібен torchvision, якого в образі сервінгу
# немає навмисно.

locals {
  training_dir = "${path.module}/../training"

  training_files = sort(tolist(setunion(
    fileset(local.training_dir, "*.py"),
    fileset(local.training_dir, "requirements-train.txt"),
    fileset(local.training_dir, "Dockerfile"),
  )))

  trainer_hash = substr(md5(join("", [for f in local.training_files : filemd5("${local.training_dir}/${f}")])), 0, 12)
  trainer_ref  = "${aws_ecr_repository.trainer.repository_url}:${local.trainer_hash}"
}

resource "aws_ecr_repository" "trainer" {
  name                 = "${var.project}-trainer"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  tags = { Name = "${var.project}-trainer" }
}

resource "aws_ecr_lifecycle_policy" "trainer" {
  repository = aws_ecr_repository.trainer.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Видаляти образи без тегів через 1 день"
      selection = {
        tagStatus   = "untagged"
        countType   = "sinceImagePushed"
        countUnit   = "days"
        countNumber = 1
      }
      action = { type = "expire" }
    }]
  })
}

resource "null_resource" "trainer_build_push" {
  triggers = {
    image    = local.trainer_ref
    platform = var.docker_platform
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command     = <<-EOT
      set -euo pipefail

      REGISTRY="${split("/", aws_ecr_repository.trainer.repository_url)[0]}"
      aws ecr get-login-password --region ${var.aws_region} --profile ${var.aws_profile} \
        | docker login --username AWS --password-stdin "$REGISTRY"

      if aws ecr describe-images \
           --repository-name ${aws_ecr_repository.trainer.name} \
           --image-ids imageTag=${local.trainer_hash} \
           --region ${var.aws_region} --profile ${var.aws_profile} >/dev/null 2>&1; then
        echo "Образ тренера ${local.trainer_hash} уже в ECR — збірку пропускаю."
        exit 0
      fi

      docker build \
        --platform ${var.docker_platform} \
        --target runtime \
        --progress=plain \
        -f ${local.training_dir}/Dockerfile \
        -t "${local.trainer_ref}" \
        ${local.training_dir}

      docker push "${local.trainer_ref}"
    EOT
  }

  depends_on = [aws_ecr_repository.trainer]
}
