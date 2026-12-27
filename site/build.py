"""Write public/index.html: the page template with today's figures from the database and the result of the tests."""
import json, os, subprocess
data = json.loads(subprocess.run(["psql", "-qAt", "-v", "ON_ERROR_STOP=1", "-f", "site/page_data.sql"], check=True, capture_output=True, text=True).stdout)
lines = open("data/tests.txt").read().splitlines()
data["tests"] = {"passed": sum(l.startswith("ok") for l in lines), "failed": sum(l.startswith("FAIL") for l in lines)}
os.makedirs("public", exist_ok=True)
page = open("site/template.html").read().replace("/*DATA*/", json.dumps(data, ensure_ascii=False).replace("<", "\\u003c"))
open("public/index.html", "w").write(page)
print("public/index.html", len(page) // 1024, "KB")
