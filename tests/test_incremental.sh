#!/usr/bin/env bash
# Does adding files bit by bit give the same database as loading them all at once? Runs the real pipeline on 19 published files, in three databases it creates.
# Also covers: a second run with nothing new, a corrected file, a misread file held back, and publishing only what changed.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); cp -r run.sh ingest load sql publish site "$work"; mkdir -p "$work/data/raw"
python3 - "$work" <<'P'
import csv, hashlib, shutil, sys
work = sys.argv[1]; rows = list(csv.DictReader(open("tests/fixtures/files.csv", newline="")))
for r in rows: shutil.copy("tests/fixtures/" + r["url"].rsplit("/", 1)[1], f"{work}/data/raw/{hashlib.sha1(r['url'].encode()).hexdigest()[:20]}.{r['extension']}")
def save(name, some):
    with open(f"{work}/{name}.csv", "w", newline="") as f: w = csv.DictWriter(f, rows[0].keys()); w.writeheader(); w.writerows(some)
save("all", rows); save("half", rows[::2])
save("shrunk", rows[:5])                                                      # GOV.UK search returning almost nothing
# the publisher replaces one file with a corrected version: new address, same title, one amount changed
old = next(r for r in rows if r["file_id"] == "6327"); new = dict(old, url="https://example.invalid/6327-corrected.csv", file_id="", sha256="")
text = open("tests/fixtures/6327.csv", encoding="cp1252").read(); assert "2,900.00" in text or "2900.00" in text
text = text.replace("2,900.00", "2,901.00").replace("2900.00", "2901.00").encode("cp1252"); new["bytes"] = len(text)
open(f"{work}/data/raw/{hashlib.sha1(new['url'].encode()).hexdigest()[:20]}.csv", "wb").write(text)
# and publishes one whose headings nobody has seen
odd = dict(old, url="https://example.invalid/odd.csv", file_id="", sha256="", attachment_title="GPC transactions November 2026", filename="odd.csv")
body = b"Wann,Wer,Wieviel\n" + b"".join(b"0%d/11/2026,SHOP %d,%d.00\n" % (i, i, 500 + i) for i in range(1, 8)); odd["bytes"] = len(body)
open(f"{work}/data/raw/{hashlib.sha1(odd['url'].encode()).hexdigest()[:20]}.csv", "wb").write(body)
save("corrected", [r for r in rows if r is not old] + [new, odd])
P
cd "$work"
trap 'for d in t_whole t_steps t_public; do dropdb --if-exists --force $d 2>/dev/null; done; rm -rf "$work"' EXIT
for d in t_whole t_steps t_public; do dropdb --if-exists --force $d 2>/dev/null; createdb -T template0 -E UTF8 --locale=C.UTF-8 $d; done
load() { cp "$2.csv" data/listed.csv; PGDATABASE=$1 ./run.sh load > data/log 2>&1; }
must() { load "$@" || { cat data/log; exit 1; }; }
print() { PGDATABASE=$1 psql -qAt -F'|' -c "select * from core.card_transaction order by 1" -c "select * from core.rejected_line order by 1" -c "select * from core.repeated_line order by 1" -c "select * from core.merchant order by 1" | md5sum; }
one() { PGDATABASE=$1 psql -qAt -c "$2"; }
check() { if [ "$2" = "$3" ]; then echo "ok   $1  [$2]"; else echo "FAIL $1  got $2, expected $3"; bad=1; fi; }
bad=0
must t_whole all; must t_steps half; must t_steps all
one t_steps "update raw.source_file set run_id=1" ; PGDATABASE=t_steps ./run.sh build > data/log 2>&1      # as if a person had released any held file
check "loading in two steps equals loading at once" "$(print t_steps)" "$(print t_whole)"
before=$(print t_steps); must t_steps all
check "a run with nothing new changes nothing" "$(print t_steps)" "$before"
check "a run with nothing new downloads nothing" "$(one t_steps "select files_new from raw.load_run order by run_id desc limit 1")" 0
if load t_steps shrunk; then check "a short list from GOV.UK stops the run" "went on" "stopped"; else check "a short list from GOV.UK stops the run" stopped stopped; fi
export PUBLISH_URL="dbname=t_public"
PGDATABASE=t_steps python3 publish/publish.py > data/log
check "the published copy is complete" "$(print t_public)" "$(print t_steps)"
must t_steps corrected
check "a corrected file replaces the old one" "$(one t_steps "select count(*) filter(where amount=2900)||' old, '||count(*) filter(where amount=2901)||' new' from core.card_transaction where merchant_text ilike '%ico.org%'")" "0 old, 1 new"
check "a file with unknown headings is held back" "$(one t_steps "select reason from report.held_back")" "no table with known headings was found"
PGDATABASE=t_steps python3 publish/publish.py > data/log
check "publishing again sends only the corrected file's lines" "$(grep card_transaction data/log)" "card_transaction: 13 sent, 13 removed"
check "the published copy matches after the update" "$(print t_public)" "$(print t_steps)"
exit $bad
