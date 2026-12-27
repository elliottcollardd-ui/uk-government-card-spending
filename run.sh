#!/usr/bin/env bash
# The pipeline. Connection comes from PGHOST / PGPORT / PGUSER / PGPASSWORD / PGDATABASE.
#   ./run.sh first          load the files listed in ingest/sources.csv, then build
#   ./run.sh update         ask GOV.UK for its current list, load what is new, then build
#   ./run.sh load           the same, using the list already in data/listed.csv
#   ./run.sh build [06 11]  only rebuild the tables from the rows already loaded (or only those steps)
set -euo pipefail
cd "$(dirname "$0")"
sql() { local start=$SECONDS; psql -q -v ON_ERROR_STOP=1 -c "set client_min_messages=warning" -f "$1" > /dev/null; echo "$1  $((SECONDS-start))s"; }
load() {
  sql load/01_register.sql
  python3 ingest/download.py
  python3 ingest/extract.py
  sql load/02_append.sql
}
mode=${1:-update}; shift || true
mkdir -p data
case $mode in
  first)  cp ingest/sources.csv data/listed.csv; load ;;
  update) python3 ingest/find_files.py; load ;;
  load)   load ;;
  build)  ;;
  *) sed -n 2,7p "$0"; exit 2 ;;
esac
[ $# -eq 0 ] && set -- 01 02 03 04 05 06 07 08 09 10 11 12
for step in "$@"; do sql "$(ls sql/"$step"_*.sql)"; done
