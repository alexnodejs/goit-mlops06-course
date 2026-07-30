# MLOps CI/CD 2.0 — Тема 3. Контейнеризація ML-моделей.
#
# УВАГА про версію make: у macOS вбудований GNU Make 3.81, а директиви
# .ONESHELL і .SHELLFLAGS зʼявились лише у 3.82 — тут вони мовчки ігноруються.
# Тому кожен рядок рецепта виконується в ОКРЕМОМУ шелі, і вся нетривіальна
# логіка винесена у scripts/*.sh. З тієї ж причини Terraform викликається
# через `terraform -chdir=...`, а не через `cd ... && terraform`.

SHELL := /bin/bash
.DEFAULT_GOAL := help

AWS_PROFILE ?= goit-aws-mds
AWS_REGION  ?= eu-central-1

# Необов'язковий запобіжник: якщо задати ID акаунта, guard.sh перевірить, що
# профіль веде саме туди, і не дасть розгорнути демо в чужому акаунті.
#     make up AWS_ACCOUNT=123456789012
# або постійно, через свій ~/.zshrc:  export AWS_ACCOUNT=123456789012
AWS_ACCOUNT ?=
PROJECT     := goit-mlops06
TF_DIR      := terraform-ecs-alb
PIPE_DIR    := terraform-sfn-pipeline
PIPE_PROJECT:= $(PROJECT)-pipeline
APP_DIR     := app
TRAIN_DIR   := training
IMAGE       := $(PROJECT)-resnet18
TRAINER     := $(PROJECT)-trainer

# Архітектуру визначаємо за хостом, а не прибиваємо цвяхами.
# На Apple Silicon це дає ARM64-Fargate: збірка без емуляції, на 20% дешевше,
# і `make local` ганяє РІВНО той самий образ, що поїде в прод.
# На Intel/Windows автоматично вийде X86_64.
HOST_ARCH := $(shell uname -m)
ifeq ($(filter arm64 aarch64,$(HOST_ARCH)),)
  DOCKER_PLATFORM := linux/amd64
  TF_CPU_ARCH     := X86_64
else
  DOCKER_PLATFORM := linux/arm64
  TF_CPU_ARCH     := ARM64
endif

TF_VARS := -var=aws_profile=$(AWS_PROFILE) -var=aws_region=$(AWS_REGION) \
           -var=cpu_architecture=$(TF_CPU_ARCH) -var=docker_platform=$(DOCKER_PLATFORM)

export AWS_PROFILE AWS_REGION AWS_ACCOUNT PROJECT TF_DIR APP_DIR IMAGE
export DOCKER_PLATFORM TF_CPU_ARCH
export PIPE_DIR PIPE_PROJECT TRAIN_DIR TRAINER

# Кількість копій сервісу для `make scale`; номер батча для `make batch`.
N ?= 2
# Батчі для локальної репетиції тренування.
BATCHES ?= batch-1

.PHONY: help model build test local local-down compare compare-build \
        up down scale url status logs shell build-amd64 fmt clean \
        train-local up-pipeline down-pipeline seed batch watch-pipeline logs-trainer

help: ## Показати цю довідку
	@echo "MLOps Тема 3 — ML-модель у контейнері на AWS"
	@echo ""
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'
	@echo ""
	@echo "  Архітектура хоста: $(HOST_ARCH) -> $(DOCKER_PLATFORM) / Fargate $(TF_CPU_ARCH)"
	@echo "  AWS: профіль $(AWS_PROFILE), регіон $(AWS_REGION)"

# ─────────────────────────────── Локально ───────────────────────────────────

model: ## Крок 1. Експортувати ResNet18 у TorchScript (app/model/resnet18.pt)
	docker build --platform $(DOCKER_PLATFORM) -f $(APP_DIR)/Dockerfile.export -t $(IMAGE)-export $(APP_DIR)
	docker run --rm --user "$$(id -u):$$(id -g)" -v "$(CURDIR)/$(APP_DIR)/model:/app/model" -v "$(CURDIR)/$(APP_DIR)/static:/app/static" -v $(PROJECT)-torch-cache:/cache/torch $(IMAGE)-export

build: ## Крок 2. Зібрати продакшн-образ локально
	docker build --platform $(DOCKER_PLATFORM) --target runtime -f $(APP_DIR)/Dockerfile -t $(IMAGE):local $(APP_DIR)
	@docker images --format '  {{.Repository}}:{{.Tag}} — {{.Size}}' $(IMAGE):local

test: build ## Крок 3. Юніт-тести + димовий тест образу + перевірка Terraform
	docker build --platform $(DOCKER_PLATFORM) --target test -f $(APP_DIR)/Dockerfile -t $(IMAGE):test $(APP_DIR)
	bash scripts/smoke.sh $(IMAGE):local
	bash scripts/tf-check.sh
	@echo "✓ тести, образ і Terraform у порядку"

train-local: ## Репетиція тренування офлайн: make train-local BATCHES=batch-1,batch-2
	bash scripts/train-local.sh "$(BATCHES)"

local: ## Крок 4. Підняти локальний стек (model-api + redis) на :8000
	bash scripts/local.sh

local-down: ## Зупинити локальний стек
	docker compose down -v

compare: ## Показати різницю Fat vs Slim (швидко, без збірки)
	bash scripts/compare.sh

compare-build: ## Реально зібрати ОБИДВА образи і зміряти (~10 ГБ, робити заздалегідь!)
	bash scripts/compare.sh --build

build-amd64: ## Демо крос-збірки: зібрати під linux/amd64 і показати час
	bash scripts/cross-build.sh

# ──────────────────────────────── AWS ───────────────────────────────────────

up: ## Розгорнути ВСЮ інфру в AWS однією командою
	bash scripts/guard.sh
	terraform -chdir=$(TF_DIR) init -input=false
	terraform -chdir=$(TF_DIR) apply -auto-approve $(TF_VARS)
	@bash scripts/after-up.sh

down: ## Знести ВСЮ інфру (робіть це одразу після демо!)
	bash scripts/down.sh

scale: ## Змінити кількість копій сервісу: make scale N=3
	terraform -chdir=$(TF_DIR) apply -auto-approve $(TF_VARS) -var=desired_count=$(N)
	@echo "✓ Тепер копій: $(N). Оновіть сторінку — served_by показуватиме різні контейнери."

url: ## Надрукувати URL сервісу (для скриптів: make -s url)
	@terraform -chdir=$(TF_DIR) output -raw app_url 2>/dev/null || echo "не розгорнуто — спочатку make up"

status: ## Що зараз запущено і коштує грошей
	bash scripts/status.sh

logs: ## Логи контейнера з CloudWatch (Ctrl-C щоб вийти)
	aws logs tail /ecs/$(PROJECT) --follow --profile $(AWS_PROFILE) --region $(AWS_REGION)

# ────────────────────── Пайплайн дотренування (Тема 10) ─────────────────────

up-pipeline: ## Розгорнути пайплайн: S3, тренер, Lambda, Step Functions
	bash scripts/guard-pipeline.sh
	terraform -chdir=$(PIPE_DIR) init -input=false
	terraform -chdir=$(PIPE_DIR) apply -auto-approve $(TF_VARS)
	@bash scripts/after-up-pipeline.sh

down-pipeline: ## Знести пайплайн (працює навіть якщо стек Теми 3 уже знесено)
	bash scripts/down-pipeline.sh

seed: ## Залити заморожений holdout у S3 (робиться один раз)
	bash scripts/seed.sh

batch: ## Завантажити батч і запустити пайплайн: make batch N=1
	bash scripts/batch.sh $(N)

watch-pipeline: ## Стежити за поточним виконанням Step Functions
	bash scripts/watch-pipeline.sh

logs-trainer: ## Логи тренувальної таски з CloudWatch
	aws logs tail /ecs/$(PIPE_PROJECT)-trainer --follow --profile $(AWS_PROFILE) --region $(AWS_REGION)

shell: ## Зайти в живий контейнер на Fargate (потрібен session-manager-plugin)
	bash scripts/shell.sh

# ──────────────────────────────── Інше ──────────────────────────────────────

fmt: ## Відформатувати Terraform
	terraform -chdir=$(TF_DIR) fmt -recursive

clean: ## Прибрати локальні образи та кеш моделі
	-docker compose down -v
	-docker rmi $(IMAGE):local $(IMAGE):test $(IMAGE)-export $(IMAGE):naive 2>/dev/null
	-docker volume rm $(PROJECT)-torch-cache
	@echo "✓ прибрано (app/model/resnet18.pt лишився — видаліть вручну за потреби)"
