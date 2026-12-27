"""List every GOV.UK attachment that could be card spending, today. Writes data/listed.csv.

Three steps: search for publications, read each one's record for its attachments, keep those that look like card spending.
Stops without writing anything if GOV.UK does not answer properly, because a short list would look like files being withdrawn."""
import concurrent.futures as cf, csv, json, os, re, sys, urllib.parse, urllib.request
from download import pause

def get(url):
    for i in range(8):
        try: return json.load(urllib.request.urlopen(url, timeout=60))
        except Exception as e: err = e; pause(e, i)
    raise RuntimeError(f"{url}: {err}")

SEARCH = "https://www.gov.uk/api/search.json?"
def search(params): return get(SEARCH + urllib.parse.urlencode(params, doseq=True))

QUERIES = ["government procurement card", "procurement card spend over £500", "GPC spend over £500", "spend over £500", "spending over £500", "ePCS spend",
    "electronic purchasing card", "electronic purchasing card solution spend", "corporate credit card spend", "purchasing card spend", "purchase card transactions",
    "card spend transparency", "credit card expenditure over £500", "payment card transactions", "barclaycard spend", "spending data card", "GPC transactions",
    "procurement card transactions", "departmental spending over £500", "GPC", "spend over £250 card"]
TYPES = ["transparency", "guidance", "corporate_report", "national_statistics", "official_statistics", "foi_release", "independent_report"]
FIELDS = ["title", "link", "description"]

def publications():
    jobs = [dict(q=q, filter_content_store_document_type=t, count=1000 if t == "transparency" else 100, start=start, fields=FIELDS)
            for q in QUERIES for t in TYPES for start in ([0, 1000, 2000] if t == "transparency" else [0])]
    facets = search(dict(count=0, facet_organisations=1500, filter_content_store_document_type="transparency"))["facets"]
    jobs += [dict(q=q, filter_organisations=o["value"]["slug"], filter_content_store_document_type="transparency", count=500, fields=FIELDS)
             for o in facets["organisations"]["options"] for q in ("procurement card spend over £500", "ePCS purchasing card spending")]
    found = {}
    with cf.ThreadPoolExecutor(6) as ex:
        for r in ex.map(search, jobs):
            for x in r["results"]: found[x["link"]] = x
    return list(found.values())

MAYBE = re.compile(r"procurement.?card|purchas\w* card|\bGPC\b|\be-?PCS?\b|e-?payment|credit.?card|payment card|barclaycard|corporate card|£ ?[25][05]0\b|500|spend|expend|transactions|card pay", re.I)
NEVER = re.compile(r"spend(ing)? control|exceptions|moratoria|prompt payment|spending statistics|sales and payment|balance of payments|family spending|core spending|spend(ing)? approvals|advertis", re.I)
CARD = re.compile(r"procurement.?card|purchas\w* card|\bGPC\b|(\b|_)e-?PCS?(\b|_)|e-?payment|credit.?card|payment card|barclaycard|corporate card|card spend|GPC", re.I)

def attachments(pub):
    j = get("https://www.gov.uk/api/content" + pub["link"]); d = j.get("details", {}); links = j.get("links", {})
    owners = [o["title"] for o in links.get("primary_publishing_organisation", []) + links.get("organisations", [])]
    about = " ".join([j.get("title") or "", j.get("description") or "", re.sub("<[^>]+>", " ", d.get("body") or "")[:3000]] + [c["title"] for c in links.get("document_collections", [])])
    for a in d.get("attachments", []):
        if not a.get("filename"): continue
        ext = a["filename"].rsplit(".", 1)[-1].lower(); own = (a.get("title") or "") + " " + a["filename"]
        if ext not in ("csv", "ods", "xls", "xlsx", "pdf", "txt", "zip"): continue
        if re.search(r"25,?000|25k", own + (j.get("title") or ""), re.I) and not CARD.search(own): continue
        if CARD.search(about + " " + own) or re.search(r"£ ?[52][05]0\b|over.500\b", about + own):
            yield [a["url"], a["filename"], ext, a.get("title"), j.get("title"), "https://www.gov.uk" + pub["link"], (owners or ["?"])[0], j.get("first_published_at"), j.get("public_updated_at"), a.get("file_size")]

if __name__ == "__main__":
    pubs = [p for p in publications() if p["link"].startswith("/") and MAYBE.search(p["title"] + " " + (p.get("description") or "")) and not NEVER.search(p["title"])]
    print(len(pubs), "publications to read", flush=True)
    files, gone = {}, []
    def read(p):
        try: return list(attachments(p))
        except RuntimeError as e: gone.append(str(e)); return []
    with cf.ThreadPoolExecutor(8) as ex:
        for rows in ex.map(read, pubs):
            for r in rows: files.setdefault(r[0], r)
    if len(gone) > len(pubs) * 0.005: sys.exit(f"{len(gone)} publications could not be read; stopping. First: {gone[0]}")
    os.makedirs("data", exist_ok=True)
    with open("data/listed.csv", "w", newline="") as f:
        w = csv.writer(f); w.writerow("file_id url filename extension attachment_title publication_title publication_url publisher first_published updated bytes sha256".split())
        w.writerows(["", *r, ""] for r in files.values())
    print(len(files), "files listed,", len(gone), "publications unreadable")
