#!/usr/bin/env bash
# Статична перевірка ВСІХ Terraform-модулів репозиторію.
#
# Винесено в скрипт, а не написано циклом у Makefile, бо тут GNU Make 3.81:
# кожен рядок рецепта — окремий шел, і цикл довелося б писати в один рядок.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

for dir in terraform-*/; do
  dir="${dir%/}"
  echo "── $dir ──"
  terraform -chdir="$dir" fmt -check -recursive
  terraform -chdir="$dir" init -backend=false -input=false >/dev/null
  terraform -chdir="$dir" validate
done
