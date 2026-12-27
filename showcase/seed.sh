#!/usr/bin/env bash
# Makes the whole showcase data set in a folder: dataset.json, statements, receipts and showcase.sqlite.
#
#   showcase/seed.sh <folder> [date]
#
# The date is the day that the data ends on, today by default. FLUTTER names another flutter command.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
folder=$1
date=${2:-$(date +%F)}
uv run "$root/showcase/dataset.py" "$folder" --date "$date"
uv run "$root/showcase/documents.py" "$folder"
export SHOWCASE_DIR=$folder
cd "$root/budget"
${FLUTTER:-flutter} test --no-pub tool/showcase/seed_showcase.dart
