# ECR-репозиторій + збірка та пуш образу під час terraform apply.
#
# ЧОМУ ТЕГ — ЦЕ ХЕШ ВМІСТУ, А НЕ `latest`
#
# З тегом `latest` опис завдання (task definition) після перезбірки образу
# лишається побайтово тим самим. Terraform не бачить різниці -> нової ревізії
# немає -> ECS вважає, що все на місці, і НЕ передеплоює сервіс. Зміни коду
# просто не доїжджають у прод, причому мовчки.
#
# Тег = md5 від усього, що потрапляє в образ. Змінився код чи модель ->
# змінився тег -> нова ревізія -> ECS реально розкочує оновлення.

locals {
  app_dir = "${path.module}/../app"

  # Тільки те, що справді впливає на образ. tests/ і Dockerfile.naive
  # навмисно не враховуємо: їх правки не мають перезбирати прод-образ.
  build_files = sort(tolist(setunion(
    fileset(local.app_dir, "*.py"),
    fileset(local.app_dir, "requirements.txt"),
    fileset(local.app_dir, "Dockerfile"),
    fileset(local.app_dir, "model/**"),
    fileset(local.app_dir, "static/**"),
  )))

  app_hash  = substr(md5(join("", [for f in local.build_files : filemd5("${local.app_dir}/${f}")])), 0, 12)
  image_ref = "${aws_ecr_repository.app.repository_url}:${local.app_hash}"
}

resource "aws_ecr_repository" "app" {
  name = "${var.project}-resnet18"

  # IMMUTABLE — тег неможливо перезаписати. У парі з хешем вмісту це означає,
  # що конкретний тег назавжди відповідає конкретному коду.
  image_tag_mutability = "IMMUTABLE"

  # Дозволяє destroy видалити репозиторій разом з образами.
  force_delete = true

  image_scanning_configuration {
    # Базове сканування безкоштовне. Подивіться список CVE після пушу —
    # це найнаочніший аргумент на користь slim-образів (слайд 43).
    scan_on_push = true
  }

  tags = { Name = "${var.project}-resnet18" }
}

# Прибирає старі образи без тегів, щоб репозиторій не ріс безкінечно.
resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name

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

# Збирає образ і пушить його в ECR прямо під час apply.
#
# Це свідомий компроміс заради «однієї команди» — див. розділ README
# «Чому build/push усередині Terraform — це компроміс». На наступному уроці
# (IaC) ми розберемо, чому в справжньому CI/CD так не роблять.
resource "null_resource" "docker_build_push" {
  triggers = {
    # Хеш уже всередині image_ref, тож окремі тригери на файли не потрібні.
    image    = local.image_ref
    platform = var.docker_platform
  }

  provisioner "local-exec" {
    interpreter = ["/bin/bash", "-c"]
    command     = <<-EOT
      set -euo pipefail

      REGISTRY="${split("/", aws_ecr_repository.app.repository_url)[0]}"
      aws ecr get-login-password --region ${var.aws_region} --profile ${var.aws_profile} \
        | docker login --username AWS --password-stdin "$REGISTRY"

      # Репозиторій IMMUTABLE: повторний пуш того самого тегу впав би з
      # помилкою. Якщо образ уже там — просто нічого не робимо.
      if aws ecr describe-images \
           --repository-name ${aws_ecr_repository.app.name} \
           --image-ids imageTag=${local.app_hash} \
           --region ${var.aws_region} --profile ${var.aws_profile} >/dev/null 2>&1; then
        echo "Образ з тегом ${local.app_hash} уже в ECR — збірку пропускаю."
        exit 0
      fi

      # --progress=plain обовʼязково: Terraform не дає провізіонеру TTY, і без
      # цього прапорця збірка виглядає як кілька хвилин повної тиші.
      docker build \
        --platform ${var.docker_platform} \
        --target runtime \
        --progress=plain \
        -f ${local.app_dir}/Dockerfile \
        -t "${local.image_ref}" \
        ${local.app_dir}

      docker push "${local.image_ref}"
    EOT
  }

  depends_on = [aws_ecr_repository.app]
}
