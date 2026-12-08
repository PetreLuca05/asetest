"""Puts a folder of downloaded classes on the server, by study year, semester and class.

Usage: library.py <classes folder> <work folder> [upload]
The folders are named "<class>, Tip-C|S..., Sem-1|2, ... (2025-2026)", like the university's
site names them. Without "upload" it only prepares everything and shows the plan. Free.
Pages come from, in this order: what is on the server already, <work>/markdown/<sha256>.json
(from ingest/convert.py), and the text that ingest/extract.swift finds. Nothing is deleted.
"""
import collections, hashlib, json, os, re, subprocess, sys, unicodedata
from db import call, put_pdf

root, work = sys.argv[1], os.path.abspath(sys.argv[2])
here = os.path.dirname(os.path.abspath(__file__))
FIRST_YEAR = 2025
# Lists of people, and web pages that are only links.
SKIP = re.compile(r"REI - SALA|Programare prezentări|\.html$|\.DS_Store$", re.I)
# Whole books, magazines and reports. They are only used when chosen by name.
OPTIONAL = re.compile(r"The Economist|Agemoglu|Kroeber|Cite Them Right|Delisle|Economia în șapte lecții|mises7lectii|Democracy Index|"
                      r"future of European competitiveness|understanding the WTO|wir25_tab|WIR13_web", re.I)
TITLES = {"Daron Agemoglu": "De ce eșuează națiunile", "Agemoglu": "De ce eșuează națiunile", "Chinas Economy": "China's Economy (Kroeber)",
          "Cite Them Right": "Cite Them Right", "Guy Delisle": "Pyongyang (Delisle)", "mises7lectii": "Economia în șapte lecții",
          "The future of European": "The future of European competitiveness", "understanding the WTO": "Understanding the WTO",
          "wir25": "World Investment Report 2025, tabel 19", "WIR13": "World Investment Report 2013, tabel 28"}
TRADE = "Tehnica operațiunilor de comerț exterior"

def chapter(d):
    if d["optional"]:
        return next((t for start, t in TITLES.items() if d["name"].startswith(start)), d["name"])
    if d["course"] == TRADE and d["kind"] == "Curs":
        return "Plățile internaționale" if re.search("ACREDITIV|PLATI", d["name"]) else "Cursurile 1-3"
    return d["kind"]

files = []
for folder, _, names in sorted(os.walk(root)):
    for n in sorted(names):
        path = f"{folder}/{n}"
        shown = unicodedata.normalize("NFC", os.path.relpath(path, root))
        m = re.match(r"([^/]*), Tip-(\w)\w*, Sem-(\d), [^/]*\((\d{4})-\d{4}\)/(\d\d)?", shown)
        if not m or SKIP.search(shown):
            continue
        stem, ext = os.path.splitext(os.path.basename(shown))
        files.append({"path": path, "sha256": hashlib.sha256(open(path, "rb").read()).hexdigest(), "ext": ext.lower(),
                      "name": re.sub(r"\s+", " ", stem).strip(), "week": m[5] or "00", "where": shown[:-len(ext)],
                      "course": m[1].replace("ţ", "ț").replace("ş", "ș").split(". Învățare")[0].strip(),
                      "kind": "Curs" if m[2] == "C" else "Seminar", "year": int(m[4]) - FIRST_YEAR + 1, "semester": int(m[3]),
                      "optional": bool(OPTIONAL.search(shown))})
pdfs = {d["where"] for d in files if d["ext"] == ".pdf"}
files = [d for d in files if d["ext"] == ".pdf" or d["where"] not in pdfs]   # slides that are there as a PDF too

# Everything as PDF, then as text.
for d in ("office", "pdf", "text"):
    os.makedirs(f"{work}/{d}", exist_ok=True)
jobs = []
for d in files:
    d["pdf"] = d["path"] if d["ext"] == ".pdf" else f"{work}/pdf/{d['sha256']}.pdf"
    d["text"] = f"{work}/text/{d['sha256']}.json"
    if not os.path.exists(d["pdf"]):
        if d["ext"] == ".png":
            subprocess.run(["sips", "-s", "format", "pdf", d["path"], "--out", d["pdf"]], check=True, capture_output=True)
        else:
            copy = f"{work}/office/{d['sha256']}{d['ext']}"
            open(copy, "wb").write(open(d["path"], "rb").read())
            subprocess.run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", f"{work}/pdf", copy], check=True, capture_output=True)
    if not os.path.exists(d["text"]):
        jobs.append(f"{d['pdf']}\t{d['text']}")
if jobs:
    open(f"{work}/list.txt", "w").write("\n".join(dict.fromkeys(jobs)))
    subprocess.run(["swiftc", "-O", "-o", f"{work}/extract", f"{here}/../ingest/extract.swift"], check=True)
    subprocess.run([f"{work}/extract", f"{work}/list.txt"], check=True)

stored = {(d["course"], d["file"]): d for d in call("GET", "documents?select=course,file,sha256,chapter,year,semester,optional,pages&limit=1000")}
known = {(d["course"], d["sha256"]) for d in stored.values()}
rows, seen, names, empty = [], set(), set(), []
for d in files:
    key = (d["course"], d["sha256"])
    if key in seen:
        continue
    seen.add(key)
    pages = json.load(open(d["text"]))["pages"]
    better = f"{work}/markdown/{d['sha256']}.json"
    if os.path.exists(better):
        pages = json.load(open(better))["pages"]
    # A NUL can't be stored in the database.
    pages = [unicodedata.normalize("NFC", p.replace("\0", "")).strip() for p in pages]
    if sum(map(len, pages)) < 40:
        empty.append(d["where"])
        continue
    # The same text again, for example a handout given out in two weeks.
    text = (d["course"], re.sub(r"\W", "", "".join(pages)))
    if text in seen:
        continue
    seen.add(text)
    if key in known and not os.path.exists(better):
        names.update((d["course"], f) for c, f in stored if stored[c, f]["sha256"] == d["sha256"])
        continue
    name = f"{d['name']}.pdf"
    for extra in (f"{d['name']} (săptămâna {int(d['week'])}).pdf", f"{d['name']} ({d['kind']}, săptămâna {int(d['week'])}).pdf",
                  f"{d['name']} ({d['sha256'][:4]}).pdf"):
        if (d["course"], name) in names or stored.get((d["course"], name), {"sha256": d["sha256"]})["sha256"] != d["sha256"]:
            name = extra
    names.add((d["course"], name))
    rows.append({"file": name, "sha256": d["sha256"], "chapter": chapter(d), "pages": pages, "course": d["course"],
                 "year": d["year"], "semester": d["semester"], "optional": d["optional"]})

total = collections.defaultdict(lambda: [0, 0, 0])
for d in rows + [d for k, d in stored.items() if k not in {(r["course"], r["file"]) for r in rows}]:
    t = total[d["year"], d["semester"], d["course"], d["optional"], d["chapter"]]
    for i, n in enumerate((1, len(d["pages"]), sum(map(len, d["pages"])))):
        t[i] += n
whole = collections.Counter()
for k in sorted(total):
    print(*k[:3], "LONG" if k[3] else "", k[4], "|", "%d files, %d pages, %d characters" % tuple(total[k]))
    whole[k[:3]] += 0 if k[3] else total[k][2]
print("\nWhole classes, loading them once (about, at $2.50 a million tokens):")
for k, n in sorted(whole.items()):
    print(" ", *k, f"| {n / 2.37 / 1000:.0f}K tokens, ${n / 2.37 * 2.5 / 1e6:.2f}")
print(f"\n{len(rows)} new files. Without any text: {empty}")

if sys.argv[3:] == ["upload"]:
    for row in rows:
        call("POST", "documents?on_conflict=course,file", row, "resolution=merge-duplicates,return=minimal")
    after = {(d["course"], d["file"]): d for d in call("GET", "documents?select=course,file,sha256,chapter,year,semester,optional,pages&limit=1000")}
    different = [r["file"] for r in rows if after.get((r["course"], r["file"])) != r]
    print(f"server: {len(after)} documents, {sum(len(d['pages']) for d in after.values())} pages")
    # The PDFs, for reading in the app.
    pdf = {d["sha256"]: d["pdf"] for d in files}
    done = {}
    for d in call("GET", "files?select=course,file,sha256&pdf_bytes=is.null&limit=1000"):
        sha = d["sha256"]
        if sha in pdf and sha not in done:
            done[sha] = put_pdf(f"{sha}.pdf", pdf[sha])
            if done[sha]:
                call("PATCH", f"documents?sha256=eq.{sha}", {"pdf_bytes": os.path.getsize(pdf[sha])}, "return=minimal")
        if not done.get(sha):
            print("no PDF in the cloud, only text:", d["file"])
    print(f"{sum(done.values())} PDFs uploaded")
    raise SystemExit(f"DIFFERENT from the local files: {different}" if different else "Every page is identical to the local file.")
