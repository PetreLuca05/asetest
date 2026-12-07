"""Runs one option on the eval.

Usage: compare.py full|chapter|search <markdown folder> <result.json> <sheet.jpg> ...
Settings: CACHE=5m|1h, BUDGET=<dollars>, ANSWER_MODEL, READ_MODEL, WEB_TIMEOUT,
CHAPTER=<name from courses.py> to pick the chapter by hand.
"""
import concurrent.futures, json, os, re, sys, time
import pipeline as P
from courses import COURSES
from search import Index

option, folder, result, *sheets = sys.argv[1:]
docs = P.load(folder)
index = Index(docs) if option == "search" else None
questions = {q["n"]: q for q in json.load(open(f"{P.here}/questions.json"))}

def whole(files):
    """Full Markdown of these files, one block per page, cached."""
    chosen = [d for d in docs if d["file"] in files]
    blocks = [{"type": "document", "title": d["file"][:-4], "citations": {"enabled": True}, "source": {"type": "content", "content": [
        {"type": "text", "text": f"[pagina {i}]\n{p}"} for i, p in enumerate(d["pages"], 1)]}} for d in chosen]
    blocks[-1]["cache_control"] = {"type": "ephemeral", "ttl": P.CACHE}
    return blocks, [[(d["file"], i + 1) for i in range(len(d["pages"]))] for d in chosen]

def found(chunks):
    blocks = [{"type": "document", "title": c["file"][:-4], "context": c["heading"] or None, "citations": {"enabled": True},
               "source": {"type": "content", "content": [{"type": "text", "text": f"[pagina {p}]\n{t}"} for p, t in c["parts"]]}} for c in chunks]
    for b in blocks:
        if not b["context"]:
            del b["context"]
    return blocks, [[(c["file"], p) for p, _ in c["parts"]] for c in chunks]

def run(sheet):
    pool, start, extra, chapters = concurrent.futures.ThreadPoolExecutor(60), time.time(), 0, None
    if option == "search":
        jobs = []
        def ask(q):
            text = f"{q['n']}. {q['question']}\n" + "\n".join(q["options"])
            blocks, pages = found(index.find(q["question"] + " " + " ".join(q["options"])))
            jobs.append(pool.submit(P.answer, blocks, pages, [{"type": "text", "text": f"Answer this question:\n\n{text}"}], sheet, start, pool))
        _, _, extra = P.read_sheet(sheet, ask)
        parts = [j.result() for j in jobs]
    else:
        files = [d["file"] for d in docs]
        if option == "chapter":
            picked = os.environ.get("CHAPTER")   # chosen by hand, otherwise Haiku detects it
            head, _, extra = ({"chapters": [picked], "sure": True}, None, 0) if picked else P.read_sheet(sheet)
            chapters = head
            if head and head["sure"] and head["chapters"] and all(c in COURSES for c in head["chapters"]):
                files = [f for c in head["chapters"] for f in COURSES[c]]
        blocks, pages = whole(files)
        size = sum(len(p) for d in docs if d["file"] in files for p in d["pages"]) / 2   # rough tokens
        write = size * P.PRICE[P.ANSWER_MODEL]["cache_creation_input_tokens"] / 1e6
        if not runs and P.spent + write > P.BUDGET:
            sys.exit(f"Stopped before a ${write:.2f} cache write: over budget. Chapters: {chapters}")
        parts = [P.answer(blocks, pages, [P.picture(sheet), {"type": "text", "text": "Answer this practice test."}], sheet, start, pool)]
    rows = {n: (r.result() if isinstance(r, concurrent.futures.Future) else r) for p in parts for n, r in p["rows"].items()}
    total = lambda k: sum(p["usage"].get(k) or 0 for p in parts)
    return {"sheet": sheet, "chapters": chapters, "first_s": min(p["first"] for p in parts), "material_s": max(p["done"] for p in parts),
            "total_s": time.time() - start, "cost": extra + sum(p["cost"] for p in parts) + sum(r["cost"] for r in rows.values()),
            "tokens": {k: total(k) for k in ("input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens")},
            "rows": rows, "text": [p["text"] for p in parts]}

runs = []
for sheet in sheets:
    r = run(sheet)
    runs.append(r)
    json.dump(runs, open(result, "w"), ensure_ascii=False, indent=1)
    print(f"{sheet.split('/')[-1]}: first {r['first_s']:.1f}s material {r['material_s']:.1f}s all {r['total_s']:.1f}s ${r['cost']:.3f} {r['tokens']} {r['chapters'] or ''}", flush=True)
rows, seen = {}, set()
for r in runs:
    rows.update({n: x for n, x in r["rows"].items() if n not in rows})
print(f"spent ${P.spent:.2f} | answered {sum(bool(x['said']) and x['said'] != 'OUTSIDE' for x in rows.values())} of {len(rows)}")
for x, q in ((x, questions[n]) for n, x in rows.items()):
    x["letters"] = "".join(sorted(set(re.findall(r"(?m)^\s*([a-f])[.)]", x["said"]))))
    x["right"], x["label_ok"] = x["letters"] == q["answer"], (x["label"] == "material") == (q["kind"] != "outside")
    named = [[x["named"][0] + ".pdf", x["named"][1]]] if x["named"] else []
    x["api_cite"], x["named_ok"] = any([f, p] in x["cited"] for f, p in q["sources"]), any([f, p] in named for f, p in q["sources"])
for kind in ("text", "picture", "outside"):
    g = [rows[n] for n in rows if questions[n]["kind"] == kind]
    print(f"  {kind}: right {sum(x['right'] for x in g)}/{len(g)}, label ok {sum(x['label_ok'] for x in g)}, has API citation {sum(bool(x['cited']) for x in g)} (expected page {sum(x['api_cite'] for x in g)}), has S line {sum(bool(x['named']) for x in g)} (expected page {sum(x['named_ok'] for x in g)})")
for n, x in sorted(rows.items()):
    q = questions[n]
    if not (x["right"] and x["label_ok"]) or q["kind"] == "outside" or not x["named_ok"]:
        print(f"   {n} {q['kind']} expected {q['answer']} {q['sources']} | said {x['said']!r} {x['confidence']} {x['label']} api {x['cited']} named {x['named']} {x.get('problem') or ''}")
