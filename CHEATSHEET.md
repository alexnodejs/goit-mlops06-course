# Шпаргалка команд Docker — за слайдами Теми 3

Ліворуч — загальна команда зі слайда, праворуч — жива команда з цього репозиторію,
яку можна виконати просто зараз.

---

## Слайди 19–22. Компоненти: клієнт, демон, образи, контейнери

```bash
docker version               # версії клієнта І демона окремо
docker info                  # стан демона: скільки образів, контейнерів, драйвери
docker system df             # скільки місця з'їдають образи, контейнери, томи, кеш
```

> Якщо `docker version` показує клієнта, але лається на демона — демон не запущений.
> Це рівно та перевірка, яку робить `scripts/guard.sh` перед `make up`.

**Образи:**
```bash
docker images                        # список локальних образів
docker image inspect <образ>         # повний JSON: шари, змінні, entrypoint
docker history <образ>               # З ЧОГО складається образ, пошарово
docker rmi <образ>                   # видалити образ
```

**Контейнери:**
```bash
docker ps                    # запущені
docker ps -a                 # усі, включно із зупиненими
docker inspect <контейнер>   # IP, монтування, стан
docker rm <контейнер>        # видалити
```

**У цьому репо:**
```bash
docker history goit-mlops06-resnet18:local     # видно шар venv на 848 МБ
docker images goit-mlops06-resnet18            # 1.14 ГБ
```

---

## Слайд 23. Обмін образами

```bash
docker build -t ім'я:тег .           # зібрати з Dockerfile у поточній теці
docker tag ім'я:тег реєстр/ім'я:тег  # «перейменувати» під реєстр
docker login <реєстр>
docker push реєстр/ім'я:тег
docker pull реєстр/ім'я:тег

docker save -o образ.tar ім'я:тег    # вивантажити у файл (обмін без реєстру)
docker load -i образ.tar
```

**У цьому репо** (те саме, але в ECR — приватний реєстр AWS):
```bash
aws ecr get-login-password --region eu-central-1 --profile goit-aws-mds \
  | docker login --username AWS --password-stdin \
    <ACCOUNT_ID>.dkr.ecr.eu-central-1.amazonaws.com

docker build --platform linux/arm64 --target runtime -f app/Dockerfile -t мій-образ app
docker push <ACCOUNT_ID>.dkr.ecr.eu-central-1.amazonaws.com/goit-mlops06-resnet18:тег
```

> Саме ці три кроки Terraform виконує за вас у `terraform-ecs-alb/ecr.tf`.

---

## Слайд 24. Запуск, зупинка, масштабування

```bash
docker run образ                          # запустити
docker run -d образ                       # у фоні
docker run -p 8000:8000 образ             # прокинути порт (ХОСТ:КОНТЕЙНЕР)
docker run -e KEY=value образ             # змінна середовища
docker run -v $(pwd)/data:/data образ     # змонтувати теку
docker run --rm образ                     # видалити контейнер після виходу
docker run -it образ bash                 # інтерактивно, з шелом

docker start / stop / restart <контейнер>
docker exec -it <контейнер> bash          # зайти у ВЖЕ ЗАПУЩЕНИЙ контейнер
docker kill <контейнер>
```

**У цьому репо:**
```bash
# запустити прод-образ локально, як це робить Fargate
docker run --rm -p 8000:8000 goit-mlops06-resnet18:local

# зайти всередину живого контейнера
docker exec -it $(docker ps -q -f ancestor=goit-mlops06-resnet18:local) bash

# те саме, але для контейнера на Fargate (SSH там немає!)
make shell
```

---

## Слайд 25. Моніторинг і пошук

```bash
docker logs <контейнер>              # логи
docker logs -f <контейнер>           # у реальному часі
docker logs --tail 50 <контейнер>
docker stats                         # CPU / RAM / мережа наживо
docker stats --no-stream             # один знімок
docker top <контейнер>               # процеси всередині
docker events                        # потік подій демона

docker search nginx                  # пошук образів у Docker Hub
```

**У цьому репо:**
```bash
docker stats --no-stream             # скільки RAM їсть torch (~400-600 МБ)
make logs                            # логи з CloudWatch, а не з docker
```

> Зверніть увагу: у AWS `docker logs` не працює — логи забирає драйвер `awslogs`
> і кладе в CloudWatch. Це налаштовано в `logConfiguration` у `ecs.tf`.

---

## Слайди 26–28. Встановлення Docker на Ubuntu

⚠️ На слайдах показано старий спосіб через `apt-key add` — він **застарілий**
і в сучасних Ubuntu видає попередження. Актуальний офіційний спосіб:

```bash
# 1. Підготовка
sudo apt-get update
sudo apt-get install -y ca-certificates curl

# 2. GPG-ключ Docker
sudo install -m 0755 -d /etc/apt/keyrings
sudo curl -fsSL https://download.docker.com/linux/ubuntu/gpg \
  -o /etc/apt/keyrings/docker.asc
sudo chmod a+r /etc/apt/keyrings/docker.asc

# 3. Репозиторій
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
sudo apt-get update

# 4. Встановлення
sudo apt-get install -y docker-ce docker-ce-cli containerd.io \
  docker-buildx-plugin docker-compose-plugin

# 5. Перевірка
sudo docker run hello-world

# 6. Щоб не писати sudo щоразу (потрібен перелогін)
sudo usermod -aG docker $USER
```

На macOS і Windows усе це замінює **Docker Desktop** — там демон живе
у прихованій віртуальній машині з Linux.

---

## Слайди 34–39. Контейнеризація моделі

```bash
# Крок 1-3: модель, скрипт, залежності — це код, не команди

# Крок 4-6: збірка
docker build -t model-api .
docker run --rm -v $(pwd)/img.jpg:/app/img.jpg model-api
```

**У цьому репо:**
```bash
make model     # експорт ResNet18 -> TorchScript усередині контейнера
make build     # збірка прод-образу
make test      # юніт-тести + димовий тест реального образу
```

---

## Слайди 41–46. Оптимізація образу

```bash
docker history <образ>                  # знайти найтовщий шар
docker images                           # порівняти розміри
docker build --progress=plain .         # побачити, що саме виконується
docker build --no-cache .               # чесний вимір часу «з нуля»
docker builder prune                    # почистити кеш збірок

docker scout cves <образ>               # вразливості (замінив старий docker scan)
```

**У цьому репо:**
```bash
make compare        # таблиця «наївно проти оптимізовано» за 10 секунд
make compare-build  # реальна збірка обох (~10 ГБ — робити ЗАЗДАЛЕГІДЬ)
make build-amd64    # скільки коштує крос-збірка під чужу архітектуру
```

**Демонстрація кешу шарів** — найнаочніше з усього:
```bash
make build                          # перший раз: хвилини
touch app/main.py && make build     # другий: ~10 секунд
# а тепер навпаки — зміна залежностей інвалідує все:
touch app/requirements.txt && make build
```

**Питання зі слайда 40** («що буде, якщо `python:3.10-slim` → `ubuntu:latest`»):

```bash
docker run --rm python:3.12-slim python --version   # Python 3.12.13
docker run --rm ubuntu:latest python3 --version     # executable file not found in $PATH
```

Відповідь тонша, ніж «образ стане більшим». Виміряно на arm64:

| Образ | Розмір | Python |
|---|---|---|
| `ubuntu:latest` | **180 МБ** | **немає взагалі** |
| `python:3.12-slim` | 205 МБ | є |

`ubuntu` навіть **менший** — але збірка просто впаде на першому ж `pip`.
Щоб її полагодити, треба `apt-get install python3 python3-pip`, і от тоді
образ переганяє slim, плюс ви самі відповідаєте за версію Python і за те,
щоб почистити кеш `apt` (`rm -rf /var/lib/apt/lists/*`), про який усі забувають.

Мораль: `slim` виграє не «розміром бази», а тим, що це **вже зібраний,
почищений і супроводжуваний** образ рівно під ваш сценарій.

---

## Слайди 47–52. Docker Compose

```bash
docker compose up               # підняти, лишитись у логах
docker compose up -d            # у фоні
docker compose up --build       # перезібрати образи
docker compose ps               # стан сервісів
docker compose logs -f сервіс   # логи одного сервісу
docker compose exec сервіс bash # зайти в сервіс
docker compose down             # зупинити й видалити
docker compose down -v          # ще й з томами
```

> Пишіть `docker compose` (плагін), а не `docker-compose` — стару окрему
> утиліту на Python більше не розвивають. На багатьох машинах `docker-compose`
> ще працює, але це вже просто обгортка над плагіном: на цьому ноутбуці
> обидві команди повертають однакове `Docker Compose version v5.1.0`.
> На чужій машині такої обгортки може не бути — тому в скриптах лише `docker compose`.

**У цьому репо:**
```bash
make local        # docker compose up --build -d + очікування health check
make local-down   # docker compose down -v

docker compose exec redis redis-cli KEYS '*'   # подивитись кеш передбачень
```

---

## Прибирання (те, що рятує диск)

```bash
docker ps -aq | xargs docker rm -f     # знести всі контейнери
docker system df                       # скільки чого накопичилось
docker system prune                    # прибрати непотріб
docker system prune -a --volumes       # ⚠️ прибрати ВСЕ невикористовуване
docker builder prune                   # тільки кеш збірок (зазвичай найбільший)
```

**У цьому репо:**
```bash
make clean        # образи цього проєкту + кеш ваг моделі
```

---

## Найкорисніші три команди для налагодження

```bash
docker logs <контейнер>       # 90% проблем видно тут
docker exec -it <к> bash      # подивитись зсередини
docker history <образ>        # зрозуміти, звідки взявся розмір
```
