"""Download the files in data/new_files.csv. Writes data/downloaded.csv with each file's size and checksum.
A file whose checksum was already known (ingest/sources.csv) and has since changed is reported and left out."""
import concurrent.futures as cf, csv, hashlib, os, time, urllib.request

def local_path(url, extension): return f"data/raw/{hashlib.sha1(url.encode()).hexdigest()[:20]}.{extension}"

def fetch(k):
    path = local_path(k["url"], k["extension"]); err = None
    for i in range(5):
        try:
            if not os.path.exists(path):
                with open(path + ".part", "wb") as f: f.write(urllib.request.urlopen(k["url"], timeout=120).read())
                os.rename(path + ".part", path)
            b = open(path, "rb").read(); sha = hashlib.sha256(b).hexdigest()
            return (k, len(b), sha, None) if k["sha256"] in ("", sha) else (k, len(b), sha, "changed since it was first loaded")
        except Exception as e: err = str(e); time.sleep(2 * (i + 1))
    return k, 0, "", err

if __name__ == "__main__":
    os.makedirs("data/raw", exist_ok=True)
    todo = list(csv.DictReader(open("data/new_files.csv", newline=""))); bad = 0
    with cf.ThreadPoolExecutor(16) as ex, open("data/downloaded.csv", "w", newline="") as f:
        w = csv.writer(f); w.writerow(["file_id", "path", "publisher", "bytes", "sha256"])
        for k, size, sha, err in ex.map(fetch, todo):
            if err: bad += 1; print("left out:", k["url"], err)
            else: w.writerow([k["file_id"], local_path(k["url"], k["extension"]), k["publisher"], size, sha])
    print(len(todo) - bad, "files downloaded,", bad, "left out")
