#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "$0")"
gpfdist_host="${GPFDIST_HOST:-team-05-en}"

csv=$(mktemp /srv/gpfdist/team12/hw6_taxi_XXXXXX.csv)
trap 'rm -f -- "$csv"' EXIT
cp /srv/gpfdist/taxi_small.csv "$csv"
chmod 644 "$csv"

source_rows=$(python3 - "$csv" <<'PY'
import csv
import sys

expected = [
    "pickup_day", "pickup_zone_id", "passenger_count", "trip_distance",
    "amount_cents", "vendor_id", "pickup_at", "dropoff_at",
]

with open(sys.argv[1], encoding="utf-8-sig", newline="") as file:
    rows = csv.reader(file, strict=True)
    header = next(rows, [])
    if header != expected:
        sys.exit(f"Неожиданный заголовок CSV: {header}")

    count = 0
    for count, row in enumerate(rows, start=1):
        if len(row) != len(expected):
            sys.exit(f"Неверное число полей в записи CSV №{count}")

    if count == 0:
        sys.exit("CSV не содержит записей")

print(count)
PY
)

printf 'Записей в CSV: %s\nРазмер CSV в байтах: %s\n' \
    "$source_rows" "$(stat -c %s "$csv")"

psql -X -w -U team12 -d idp \
    -v ON_ERROR_STOP=1 \
    -v source_rows="$source_rows" \
    -v csv_uri="gpfdist://${gpfdist_host}:8081/team12/${csv##*/}" \
    -f homework.sql

rm -f -- "$csv"
test ! -e "$csv"
trap - EXIT
echo 'Временный CSV удалён'
