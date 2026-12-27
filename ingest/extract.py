"""Turn every downloaded file into neutral rows of text cells. No cleaning happens here: that is all done in SQL.
Reads data/downloaded.csv. Writes data/rows.tsv and data/extract.csv."""
import concurrent.futures as cf, csv, datetime, io, os, re
csv.field_size_limit(10**9)
PDF_TABLE_PUBLISHERS = {"High Speed Two (HS2) Limited", "Crown Commercial Service", "Northern Ireland Office"}  # they publish card spending as PDF tables

def cell(v):
    if v is None: return ""
    if isinstance(v, bool): return str(v)
    if isinstance(v, float): return str(int(v)) if v == int(v) and abs(v) < 1e15 else repr(round(v, 6))
    if isinstance(v, datetime.datetime): return v.strftime("%Y-%m-%d") if v.time() == datetime.time(0) else v.strftime("%Y-%m-%d %H:%M:%S")
    if isinstance(v, (datetime.date, datetime.time)): return v.isoformat()
    return str(v).replace("\x00", "")

def workbook(b, out):
    from python_calamine import CalamineWorkbook
    wb = CalamineWorkbook.from_filelike(io.BytesIO(b))
    for m in wb.sheets_metadata:
        try: sheet = wb.get_sheet_by_name(m.name).to_python(skip_empty_area=False)
        except Exception as e: out["error"] = f"{m.name}: {e}"[:200]; continue
        out["sheets"] += 1
        for i, r in enumerate(sheet, 1): yield m.name, i, [cell(v) for v in r]

def text(b, out):
    for enc in ("utf-16" if b[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8-sig", "cp1252", "latin-1"):
        try: t = b.decode(enc); out["encoding"] = enc; break
        except UnicodeError: pass
    t = t.replace("\x00", ""); head = t[:20000]; out["sheets"] = 1
    for i, r in enumerate(csv.reader(io.StringIO(t, newline=""), delimiter=max(",\t;|", key=head.count)), 1): yield "", i, r

def pdf(b, out):
    import pdfplumber
    n = 0
    with pdfplumber.open(io.BytesIO(b)) as p:
        out["sheets"] = 1
        for page in p.pages:
            for table in page.extract_tables():
                for r in table: n += 1; yield "pdf", n, [re.sub(r"\s+", " ", x or "") for x in r]

def read(k):
    b = open(k["path"], "rb").read()
    out = dict(file_id=int(k["file_id"]), kind=None, encoding=None, sheets=0, rows=0, blank=0, error=None); rows = []
    try:
        if not b: out["kind"] = "empty"
        elif b[:4] == b"%PDF":
            out["kind"] = "pdf"
            if k["publisher"] in PDF_TABLE_PUBLISHERS: rows = list(pdf(b, out))
        elif b[:4] in (b"PK\x03\x04", b"\xd0\xcf\x11\xe0"): out["kind"] = "workbook"; rows = list(workbook(b, out))
        elif b.lstrip()[:15].lower().startswith((b"<!doctype", b"<html", b"<?xml")): out["kind"] = "markup"
        else: out["kind"] = "text"; rows = list(text(b, out))
    except Exception as e: out["error"] = repr(e)[:200]
    keep = []
    for sheet, i, c in rows:                                   # drop wholly blank rows and trailing blank cells; count what was dropped
        c = [x.strip() for x in c]
        while c and not c[-1]: c.pop()
        if c: keep.append((sheet, i, c[:60]))
        else: out["blank"] += 1
    out["rows"] = len(keep)
    return out, keep

def esc(x): return x.replace("\\", "\\\\").replace("\t", "\\t").replace("\n", "\\n").replace("\r", "\\r")
def array(c): return "{" + ",".join('"' + x.replace("\\", "\\\\").replace('"', '\\"') + '"' for x in c) + "}"

if __name__ == "__main__":
    files = list(csv.DictReader(open("data/downloaded.csv", newline=""))); n = 0
    with cf.ProcessPoolExecutor(os.cpu_count()) as ex, open("data/rows.tsv", "w") as f, open("data/extract.csv", "w", newline="") as g:
        w = csv.writer(g); w.writerow("file_id detected_kind encoding sheets rows_extracted blank_rows_skipped extract_error".split())
        for out, rows in ex.map(read, files, chunksize=10):
            w.writerow(out.values()); n += len(rows)
            for sheet, i, c in rows: f.write(f"{out['file_id']}\t{esc(sheet)}\t{i}\t{esc(array(c))}\n")
    print(n, "rows read from", len(files), "files")
