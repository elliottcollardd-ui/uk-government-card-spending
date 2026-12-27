"""Bring the published database (PUBLISH_URL) into line with the one just built, sending only the rows that differ.
Everything happens in one transaction: readers see the old data or the new data, never half of each."""
import os, subprocess, sys
import psycopg
from psycopg import sql

TABLES = {"pipeline_run": "run_id", "organisation": "organisation_id", "category": "category_id", "source_file": "file_id", "merchant": "merchant_id", "merchant_alias": "cleaned_text",
          "card_transaction": "transaction_id", "rejected_line": "line_id", "repeated_line": "line_id"}   # parents before children
SETTINGS = "set datestyle='ISO, DMY'; set timezone='UTC'"

def structure(conn):
    return conn.execute("select table_name,column_name,data_type from information_schema.columns where table_schema='core' order by 1,ordinal_position").fetchall()

def fingerprints(conn, table, key):
    return dict(conn.execute(sql.SQL("select {k},md5(t::text) from core.{t} t").format(k=sql.Identifier(key), t=sql.Identifier(table))).fetchall())

def main():
    with psycopg.connect("") as here, psycopg.connect(os.environ["PUBLISH_URL"]) as there:
        here.execute(SETTINGS); there.execute(SETTINGS)
        if structure(here) != structure(there):                                    # first time, or the design changed
            print("creating the tables")
            ddl = subprocess.run(["pg_dump", "--schema-only", "--no-owner", "--no-privileges", "-n", "core"], check=True, capture_output=True, text=True).stdout
            there.execute("drop schema if exists report cascade; drop schema if exists core cascade")
            there.execute("\n".join(l for l in ddl.splitlines() if not l.startswith(("\\", "SELECT pg_catalog.set_config", "SET transaction_timeout"))))
        there.execute("set constraints all deferred")
        changes = {}
        for table, key in TABLES.items():
            new, old = fingerprints(here, table, key), fingerprints(there, table, key)
            changes[table] = ([k for k in new if old.get(k) != new[k]], [k for k in old if k not in new])
        T, K = sql.Identifier, lambda t: sql.Identifier(TABLES[t])
        for table, (send, _) in changes.items():                                   # parents first
            columns = [r[0] for r in here.execute("select column_name from information_schema.columns where table_schema='core' and table_name=%s order by ordinal_position", [table])]
            cols = sql.SQL(",").join(map(T, columns)); updates = sql.SQL(",").join(sql.SQL("{c}=excluded.{c}").format(c=T(c)) for c in columns if c != TABLES[table])
            there.execute(sql.SQL("create temp table incoming (like core.{t}) on commit drop").format(t=T(table)))
            keytype = "text" if table in ("category", "merchant_alias") else "bigint"
            here.execute(f"create temp table wanted(k {keytype} primary key) on commit drop")
            with here.cursor().copy("copy wanted from stdin") as c:
                for k in send: c.write_row((k,))
            with here.cursor().copy(sql.SQL("copy (select {c} from core.{t} join wanted on k={k}) to stdout").format(c=sql.SQL(",").join(sql.SQL("{t}.{x}").format(t=T(table), x=T(x)) for x in columns), t=T(table), k=K(table))) as src, \
                 there.cursor().copy(sql.SQL("copy incoming({c}) from stdin").format(c=cols)) as dst:
                for block in src: dst.write(block)
            there.execute(sql.SQL("insert into core.{t}({c}) select {c} from incoming on conflict ({k}) do update set {u}").format(t=T(table), c=cols, k=K(table), u=updates))
            there.execute("drop table incoming"); here.execute("drop table wanted")
        for table, (_, gone) in reversed(changes.items()):                          # children first
            if gone: there.execute(sql.SQL("delete from core.{t} where {k}=any(%s)").format(t=T(table), k=K(table)), [gone])
        there.execute(open("sql/12_views.sql").read())
        for table in TABLES:
            n = [c.execute(sql.SQL("select count(*) from core.{t}").format(t=T(table))).fetchone()[0] for c in (here, there)]
            if n[0] != n[1]: sys.exit(f"{table}: {n[1]} rows published, {n[0]} expected; nothing was changed")
        there.commit()
        for table, (send, gone) in changes.items(): print(f"{table}: {len(send)} sent, {len(gone)} removed")

if __name__ == "__main__": main()
