# ML-модель у контейнері: від `model.pt` до HTTP-сервісу в AWS

Навчальний приклад до курсу **MLOps CI/CD 2.0 — Тема 3, «Контейнеризація ML-моделей»**.

Наскрізний ланцюжок: **ResNet18 → TorchScript → Docker → ECR → ECS Fargate за ALB**,
з яким можна поспілкуватися **з браузера або з термінала**. Уся інфраструктура
піднімається й зноситься **однією командою**.

```
export_model.py ──► app/model/resnet18.pt          TorchScript, 44.6 МБ
                         │
                    docker build                    multi-stage, CPU-only torch
                         │                          → 1.14 ГБ (наївно було б ~10 ГБ)
                         ├──► make local ──► Compose: model-api + redis   ← крок 0
                         │
                         └──► make up ──► ECR ──► ECS Fargate ──► ALB
                                                                   │
                                    http://<alb>.eu-central-1.elb.amazonaws.com
                                        ├─ /          сторінка з drag&drop
                                        ├─ /docs      Swagger UI
                                        ├─ /health    health check для ALB
                                        └─ /predict   POST, multipart
```

---

## Передумови

| Що | Навіщо |
|---|---|
| **Docker Desktop** (запущений!) | збірка образу; на macOS увімкніть Rosetta у Settings → General |
| **AWS CLI** з профілем `goit-aws-mds` | ⚠️ профілю з іменем `goit` НЕ існує |
| **Terraform** ≥ 1.5 | розгортання |
| `session-manager-plugin` *(опційно)* | лише для `make shell` |

Локальний Python **не потрібен**: модель експортується всередині контейнера.

```bash
make help      # список усіх команд + визначена архітектура хоста
```

---

## Швидкий старт — локально

```bash
make model     # 1. Експорт ResNet18 у TorchScript (~1 хв, качає ваги)
make test      # 2. Юніт-тести + димовий тест реального образу + перевірка Terraform
make local     # 3. Compose: model-api + redis на http://localhost:8000
```

Далі — `http://localhost:8000/`, перетягніть будь-яке фото. Або:

```bash
curl -F "file=@app/static/sample.jpg" http://localhost:8000/predict
```

```json
{
  "predictions": [
    {"label": "Samoyed",    "probability": 0.8846},
    {"label": "Arctic fox", "probability": 0.0458},
    {"label": "white wolf", "probability": 0.0443}
  ],
  "cached": false,
  "latency_ms": 94.7,
  "served_by": "9949b5ea3deb"
}
```

Повторіть той самий запит — `cached: true`, `latency_ms: 0.2`. Це працює Redis
із Compose-стека. Зупинити: `make local-down`.

---

## Деплой в AWS

```bash
make up        # передпольотні перевірки → terraform apply → друкує URL
```

Одна команда робить усе: створює VPC, ALB, ECR, збирає образ під потрібну
архітектуру, пушить його, піднімає сервіс на Fargate і **чекає, поки він
реально почне віддавати 200** через балансувальник. Перший запуск — 6–10 хвилин,
з яких більшість — пуш образу в ECR.

```bash
make url                                                  # адреса сервісу
curl $(make -s url)/health
curl -F "file=@app/static/sample.jpg" $(make -s url)/predict

make logs      # логи контейнера з CloudWatch
make status    # що зараз запущено і скільки коштує
make shell     # зайти всередину живого контейнера на Fargate
make down      # ЗНЕСТИ ВСЕ
```

> Відкривайте адресу саме як `http://…`. TLS тут немає (для нього потрібен
> власний домен і сертифікат), а Chrome із HTTPS-First може мовчки підставити
> `https://` і показати помилку зʼєднання.

### ⚠️ Це коштує грошей

| Позиція | $/год |
|---|---|
| ALB (фіксована плата + LCU) | ~0.035 |
| Fargate 1 vCPU / 2 ГБ (ARM64) | ~0.046 |
| 3 × публічні IPv4 | 0.015 |
| **Разом** | **≈ $0.10/год ≈ $2.4/добу ≈ $72/місяць** |

**Free Tier на Fargate не поширюється.** Забули `make down` на вихідні — ≈ $5.
На місяць — ≈ $72. NAT Gateway ми свідомо не використовуємо, інакше було б
ще +$32/місяць.

Можна увімкнути бюджетний алерт:

```bash
terraform -chdir=terraform-ecs-alb apply -var="budget_email=you@example.com"
```

---

## Структура репозиторію

```
mlops06-course/
├── Makefile                     єдина точка входу для всіх дій
├── scripts/
│   ├── guard.sh                 передпольотні перевірки ДО terraform
│   ├── smoke.sh                 димовий тест ФІНАЛЬНОГО образу
│   ├── compare.sh               Fat vs Slim на реальних числах
│   ├── cross-build.sh           демо ціни крос-збірки
│   ├── local.sh / down.sh / status.sh / after-up.sh
├── app/
│   ├── export_model.py          ResNet18 → TorchScript (нічого не тренуємо!)
│   ├── main.py                  FastAPI: /health, /predict, /
│   ├── requirements.txt         рантайм: torch+cpu, Pillow, FastAPI
│   ├── requirements-export.txt  експорт: torch + torchvision
│   ├── Dockerfile               4 стадії: builder → prune → test → runtime
│   ├── Dockerfile.export        образ для експорту моделі
│   ├── Dockerfile.naive         ⚠️ «як не треба», лише для порівняння
│   ├── static/                  self-contained сторінка + sample.jpg
│   ├── model/                   .pt у .gitignore, класи — комітяться
│   └── tests/
├── docker-compose.yml           model-api + redis
└── terraform-ecs-alb/
    ├── network.tf   VPC 10.3.0.0/16, 2 AZ, IGW (без NAT)
    ├── alb.tf       ALB + target group (target_type = "ip") + listener
    ├── ecr.tf       ECR + збірка/пуш із тегом-хешем вмісту
    ├── ecs.tf       кластер, 2 IAM-ролі, task definition, сервіс
    ├── budget.tf    алерт про витрати (опційно)
    └── outputs.tf
```

---

## Оптимізація образу — реальні числа

Це вимірювання на цьому репозиторії, а не ілюстрація. Відтворити: `make compare`.

### Що тягне наївний `pip install torch torchvision`

```
                                     НАЇВНО   ОПТИМІЗОВАНО
────────────────────────────────────────────────────────────
Пакетів до встановлення                  46             25
Завантажень, МБ                        2760            167
З них CUDA-стек, МБ                    2311              0
────────────────────────────────────────────────────────────
Різниця                               16.5x
```

Найбільші «пасажири», яких наївний варіант везе на CPU-інстанс:

| Пакет | Розмір |
|---|---|
| `nvidia-cublas` | 518 МБ |
| `nvidia-cudnn-cu13` | 424 МБ |
| `nvidia-cusolver` | 213 МБ |
| `nvidia-cusparselt-cu13` | 211 МБ |
| `nvidia-cufft` | 204 МБ |
| `nvidia-nccl-cu13` | 196 МБ |
| `triton` | 176 МБ |
| …і ще 12 | |

**Жоден із них не виконає жодної інструкції на Fargate без GPU.** Лікується
одним рядком у `requirements.txt`:

```
--extra-index-url https://download.pytorch.org/whl/cpu
torch==2.13.0+cpu
```

Суфікс `+cpu` тут обовʼязковий: версія `2.13.0` існує і на PyPI (з CUDA),
і на CPU-індексі, тож без нього pip може взяти будь-яку з двох.

> **Примітка до слайда 46.** Слайд обіцяє «1.4 ГБ проти 650 МБ». Для стека
> з PyTorch це не відтворюється: реальні цифри — приблизно **10 ГБ проти 1.1 ГБ**.
> Різниця більша, ніж на слайді, і, головне, має конкретну причину, яку видно
> в таблиці вище. Варто оновити слайд під числа з `make compare`.

### Що ще дало результат у цьому Dockerfile

Шлях від першої робочої версії до фінальної: **1.45 ГБ → 1.14 ГБ**.

| Прийом | Виграш |
|---|---|
| `torch/test` + `torch/include` не копіюються в рантайм | ~153 МБ |
| `pip` + `setuptools` прибрано з рантайм-venv | ~22 МБ |
| `COPY --chown` замість `RUN chown -R` | ~47 МБ |

> **`docker images` бреше — і це важливо для CI.** Локально образ показує
> **1.14 ГБ**, але в ECR той самий образ займає **255 МіБ**: реєстр зберігає
> шари стиснутими, і саме стиснутий розмір їде по мережі при кожному
> `docker pull` на вузол. Перевірити:
> ```bash
> aws ecr describe-images --repository-name goit-mlops06-resnet18 \
>   --query 'imageDetails[].imageSizeInBytes' --profile goit-aws-mds
> ```

Останній пункт — найповчальніший. `RUN chown -R /app` після копіювання створює
**новий шар із повною копією всіх змінених файлів**, тобто модель на 45 МБ
лежала в образі двічі. Файл, доданий в одному шарі й видалений у наступному,
нікуди не зникає — образ зменшує лише те, що в нього ніколи не потрапляло.
Саме тому чистка живе в окремій стадії `prune`, а рантайм копіює venv уже звідти.

### Граблі, на які ми наступили по-справжньому

Спокуса видалити ще й `torch/bin` (48 МБ) закінчилась падінням:

```
RuntimeError: Unable to find torch_shm_manager at .../torch/bin/torch_shm_manager
```

torch перевіряє наявність цього файлу прямо в `__init__.py`. Найнеприємніше —
**юніт-тести цього не помітили**: вони виконуються на стадії `test`, яка
успадковує venv до чистки. Тести зелені, продакшн лежить.

Саме тому `make test` після юніт-тестів піднімає **фінальний образ** і стукає
в нього по-справжньому (`scripts/smoke.sh`). Тестувати треба той артефакт,
який реально їде в прод.

---

## Розбір ключових рішень

### Модель усередині образу vs модель ззовні

Тут модель **вшита в образ** (`COPY model/`). Компроміс:

| | В образі (наш вибір) | Ззовні (S3 / реєстр моделей) |
|---|---|---|
| Розмір образу | +45 МБ | образ малий |
| Оновити модель | перезібрати й перезалити образ | підмінити файл, перезапустити |
| Відтворюваність | образ = код + модель, назавжди | треба версіонувати окремо |
| Точок відмови на старті | немає | мережа, права, доступність S3 |

Для навчального демо й невеликої моделі виграє простота. Для моделі на 5 ГБ,
яку перенавчають щодня, — навпаки. У Compose-варіанті модель можна підмонтувати
томом і побачити різницю на дотик.

### Чому тег образу — це хеш вмісту, а не `latest`

З `latest` опис завдання після перезбірки лишається побайтово тим самим →
Terraform не бачить змін → нової ревізії немає → **ECS не передеплоює сервіс**.
Зміни коду просто не доїжджають, причому мовчки. Тому:

```hcl
app_hash  = substr(md5(join("", [for f in local.build_files : filemd5(...)])), 0, 12)
image_ref = "${aws_ecr_repository.app.repository_url}:${local.app_hash}"
```

Змінився код або модель → змінився тег → нова ревізія → ECS реально розкочує.
Репозиторій при цьому `IMMUTABLE`: конкретний тег назавжди відповідає
конкретному вмісту.

### Чому build/push усередині Terraform — це компроміс

`null_resource` + `local-exec` в [`ecr.tf`](terraform-ecs-alb/ecr.tf) дає чесну
«одну команду», але за це платимо:

1. **`terraform plan` перестає бути планом** — він не показує, що образ перезбереться.
2. **Невдала збірка лишає частковий стан** — ECR створено, образу в ньому немає.
3. **Провізіонер не має TTY** — без `--progress=plain` збірка виглядає як кілька хвилин тиші.
4. **Terraform не керує образом** — він лише запускає скрипт і не знає, що там сталося.

Для уроку про контейнери це прийнятно: фокус має бути на Docker, а не на
оркестрації IaC. У справжньому CI/CD роблять інакше — образ збирає пайплайн,
а в Terraform передають **готовий digest**:

```hcl
image = "${repo}@sha256:${var.image_digest}"
```

Це рівно те, що ми розберемо на наступному занятті.

### Дві IAM-ролі, які всі плутають

| Роль | Хто це | Що їй дають |
|---|---|---|
| **execution role** | сама ECS, поки готує контейнер | тягнути образ з ECR, писати логи |
| **task role** | **ваш код** усередині контейнера | S3, DynamoDB, тут — канал для `make shell` |

Ваш застосунок ніколи не бачить execution role. Якщо коду треба в S3 —
це task role.

### Чому архітектуру визначає `uname -m`

Makefile читає архітектуру хоста й передає її і в `docker build --platform`,
і в `runtime_platform` таски. На Apple Silicon виходить **ARM64 Fargate**:
збірка без емуляції, на 20% дешевше, і `make local` ганяє **той самий образ**,
що поїде в прод. На Intel/Windows автоматично виходить X86_64.

Це не просто оптимізація. Якщо зібрати образ під `linux/amd64` і **запустити**
його на arm64-хості, torch обирає AVX2-ядра за CPUID і падає з
`Illegal instruction`. Збирати під чужу архітектуру можна, запускати — ні.

Ціну крос-збірки видно наочно: `make build-amd64`.

---

## Типові помилки

| Симптом | Причина | Лікування |
|---|---|---|
| `The config profile (goit) could not be found` | профілю `goit` не існує | використовуйте `goit-aws-mds` |
| `Cannot connect to the Docker daemon` | Docker Desktop не запущено | запустіть застосунок |
| `CannotPullContainerError` після ~3 хв PENDING | немає публічного IP і немає NAT | `assign_public_ip = true` |
| `target group does not have an associated load balancer` | сервіс створюється раніше за listener | `depends_on = [aws_lb_listener.http]` |
| Таска нескінченно перезапускається | ALB вбиває її під час завантаження образу | `health_check_grace_period_seconds = 180` |
| `make down` мовчить 5 хвилин | `deregistration_delay` за замовчуванням 300 с | у нас виставлено 10 |
| `DependencyViolation` під час destroy | ENI балансувальника ще не відчепились | `make down` сам чекає 60 с і повторює |
| `/docs` — біла сторінка | Swagger тягне JS з `cdn.jsdelivr.net` | користуйтесь `/` — вона self-contained |
| Фото з телефона класифікується дивно | орієнтація в EXIF | вже лікується `ImageOps.exif_transpose` |

---

## Сценарій демонстрації на занятті

1. **`make model`** — показати, що `.pt` це просто файл на 45 МБ, і що
   torchvision потрібен лише тут.
2. **`make compare`** — вивести таблицю з CUDA-пакетами. Головний «вау-момент».
3. **`docker history`** — показати шари й пояснити, чому `requirements.txt`
   копіюється раніше за код. Змінити рядок у `main.py`, перезібрати — 10 секунд.
4. **`make local`** — Compose, два сервіси, спільна мережа, кеш у Redis
   (повторний запит: 94 мс → 0.2 мс).
5. **`make up`** — той самий образ їде в AWS. Звернути увагу: `REDIS_URL` на
   Fargate немає, і сервіс тихо переходить на кеш у памʼяті.
6. **Браузер** — студенти відкривають URL зі своїх ноутбуків і кидають туди свої фото.
7. **`make shell`** — зайти всередину живого контейнера на Fargate.
8. **`make down`** — і одразу показати `make status`, що все зникло.

### Місток у Тему 4 («IaC для MLOps»)

Готова демонстрація дрейфу конфігурації:

```bash
aws ecs update-service --cluster goit-mlops06-cluster \
  --service goit-mlops06-service --desired-count 2 --profile goit-aws-mds

# оновіть сторінку кілька разів — served_by показує різні контейнери
terraform -chdir=terraform-ecs-alb plan   # Terraform бачить розбіжність
```

Змінили руками — Terraform це помітив. Саме з цього починається наступне заняття.

---

## Ліцензія та джерела

Ваги ResNet18 — `torchvision`, ліцензія BSD-3-Clause.
Тестове зображення — [pytorch/hub](https://github.com/pytorch/hub).
