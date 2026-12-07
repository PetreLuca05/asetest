"""Sends sheets to the real server, the way the app does, and grades the answers.

Usage: server.py <result.json> <ledger.json> <sheet.jpg> ...
Settings: CHAPTER, CACHE=5m|1h, ORIGIN=gallery|camera, BUDGET (2.50), WARM=1 if the cache is already loaded,
RAW=1 to print the answers without grading. The ledger keeps the
running total, and a sheet isn't sent if its worst case could go over the budget.
"""
import json, os, re, statistics, sys, time, urllib.error, urllib.parse, urllib.request
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, f"{here}/../server")
import app_token
from db import URL

result, ledger, *sheets = sys.argv[1:]
chapter, cache, origin = os.environ.get("CHAPTER", ""), os.environ.get("CACHE", "5m"), os.environ.get("ORIGIN", "gallery")
budget = float(os.environ.get("BUDGET", "2.50"))
questions = {q["n"]: q for q in json.load(open(f"{here}/questions.json"))}
token, runs = app_token.read(), []
spent = json.load(open(ledger)) if os.path.exists(ledger) else []

def run(sheet):
    query = urllib.parse.urlencode({"chapter": chapter, "cache": cache, "origin": origin})
    request = urllib.request.Request(f"{URL}/functions/v1/check?{query}", open(sheet, "rb").read(),
                                     {"x-app-token": token, "content-type": "image/jpeg"})
    start, first, material, items, done, errors = time.time(), None, None, {}, {}, []
    try:
        with urllib.request.urlopen(request, timeout=200) as reply:
            for line in reply:
                if not line.startswith(b"data:"):
                    continue
                event, now = json.loads(line[5:]), time.time() - start
                if event["type"] == "item":
                    items[event["id"]] = event
                    if event["answer"]:
                        first = first or now
                        if event["label"] == "material":
                            material = now
                elif event["type"] == "error":
                    errors.append(event["message"])
                elif event["type"] == "done":
                    done = event
    except urllib.error.HTTPError as e:
        errors.append(f"{e.code} {e.read().decode()}")
    if not done:
        errors.append("no done event")
    return {"sheet": os.path.basename(sheet), "first_s": first, "material_s": material, "total_s": time.time() - start,
            "cost": done.get("cost"), "cache_read": done.get("cache_read"), "cache_write": done.get("cache_write"),
            "errors": errors, "items": list(items.values())}

for sheet in sheets:
    warm = (runs[-1]["cache_read"] or runs[-1]["cache_write"]) if runs else os.environ.get("WARM")
    worst = 0.25 if warm else (0.40 if chapter else (1.60 if cache == "1h" else 1.05))
    if sum(s["cost"] for s in spent) + worst > budget:
        raise SystemExit(f"STOPPED before {sheet}: ${sum(s['cost'] for s in spent):.3f} spent, next could cost ${worst:.2f}")
    r = run(sheet)
    runs.append(r)
    json.dump(runs, open(result, "w"), ensure_ascii=False, indent=1)
    # An unknown cost counts as the worst case.
    spent.append({"sheet": r["sheet"], "cost": worst if r["cost"] is None else r["cost"], "at": time.strftime("%H:%M:%S")})
    json.dump(spent, open(ledger, "w"), indent=1)
    s = lambda v: "-" if v is None else f"{v:.1f}s"
    print(f"{r['sheet']}: first {s(r['first_s'])} material {s(r['material_s'])} all {s(r['total_s'])} cost {r['cost']} "
          f"read {r['cache_read']} write {r['cache_write']} {r['errors'] or ''}", flush=True)
    if r["errors"]:
        print("STOPPED: the request had a problem")
        break

if origin == "camera" or os.environ.get("RAW"):
    for i in (i for r in runs for i in r["items"]):
        print(i["question"][:60], "|", repr(i["answer"]), i["confidence"], i["label"], i["source"])
    raise SystemExit

graded = {}
for i in (i for r in runs for i in r["items"]):
    number = re.match(r"\s*(\d+)", i["question"])
    q = questions.get(int(number[1])) if number else None
    if not q:
        print("UNKNOWN QUESTION", i["question"])
        continue
    said = "".join(sorted(set(re.findall(r"(?m)^\s*([a-f])[.)]", i["answer"]))))
    pages = [(f[:-4], p) for f, p in q["sources"]]
    graded[q["n"]] = {"right": said == q["answer"], "label_ok": (i["label"] == "material") == (q["kind"] != "outside"),
                      "verified": i["source"]["status"] == "verified", "q": q, "i": i,
                      "page_ok": (i["source"].get("file"), i["source"].get("page")) in pages}
for kind in ("text", "picture", "outside"):
    g = [x for x in graded.values() if x["q"]["kind"] == kind]
    print(f"{kind}: right {sum(x['right'] for x in g)}/{len(g)}, label ok {sum(x['label_ok'] for x in g)}, "
          f"verified {sum(x['verified'] for x in g)}, page from the answer key {sum(x['page_ok'] for x in g)}")
print(f"all: right {sum(x['right'] for x in graded.values())}/{len(graded)}")
repeats = [r for r in runs if r["first_s"] and not r["cache_write"]]
if repeats:
    print("repeat checks: median first {:.1f}s, material {:.1f}s, all {:.1f}s, ${:.3f}".format(
        *(statistics.median(r[k] or 0 for r in repeats) for k in ("first_s", "material_s", "total_s", "cost"))))
for n, x in sorted(graded.items()):
    if not (x["right"] and x["label_ok"] and x["verified"]):
        i = x["i"]
        print(f"  {n} {x['q']['kind']} expected {x['q']['answer']} {x['q']['sources']} | {i['answer']!r} {i['confidence']} {i['label']} {i['source']}")
print(f"spent in total: ${sum(s['cost'] for s in spent):.3f}")
