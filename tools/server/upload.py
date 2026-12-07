"""Puts converted course material on the server, then reads it back and compares.

Usage: upload.py <folder with the .json files from ingest/convert.py>
A PDF needs a chapter in eval/courses.py first. Nothing on the server is deleted.
"""
import glob, json, os, sys
from db import call
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "../eval"))
from courses import COURSES

chapter = {f: c for c, files in COURSES.items() for f in files}
local = {}
for path in glob.glob(sys.argv[1] + "/*.json"):
    d = json.load(open(path))
    if d["file"] not in chapter:
        raise SystemExit(f"{d['file']} has no chapter in eval/courses.py")
    if d["file"] in local or not d.get("checked"):
        raise SystemExit(f"{d['file']}: converted twice, or not finished")
    local[d["file"]] = {"file": d["file"], "sha256": d["sha256"], "chapter": chapter[d["file"]], "pages": d["pages"]}
if not local:
    raise SystemExit("No converted files in that folder")
for row in local.values():
    call("POST", "documents?on_conflict=file", row, "resolution=merge-duplicates,return=minimal")

stored = {d["file"]: d for d in call("GET", "documents?select=file,sha256,chapter,pages&order=file")}
different = [f for f, row in local.items() if stored.get(f) != row]
print(f"local:  {len(local)} documents, {sum(len(d['pages']) for d in local.values())} pages")
print(f"server: {len(stored)} documents, {sum(len(d['pages']) for d in stored.values())} pages")
for c in COURSES:
    rows = [d for d in stored.values() if d["chapter"] == c]
    print(f"  {c}: {len(rows)} documents, {sum(len(d['pages']) for d in rows)} pages, {sum(len(p) for d in rows for p in d['pages'])} characters")
if different:
    raise SystemExit(f"DIFFERENT from the local files: {different}")
print("Every page is identical to the local file.")
