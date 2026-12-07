"""No paid requests: what keyword search finds, and tokens and cache cost per group."""
import glob, json, os, re, sys, urllib.request
from search import Index
from courses import COURSES
here = os.path.dirname(os.path.abspath(__file__))
docs = sorted((json.load(open(f)) for f in glob.glob(f"{sys.argv[1]}/*.json")), key=lambda d: d["file"])
key = os.environ["ANTHROPIC_API_KEY"]
index = Index(docs)
print(len(index.chunks), "chunks")
for q in json.load(open(f"{here}/questions.json")):
    if q["kind"] == "outside":
        continue
    found = index.find(q["question"] + " " + " ".join(q["options"]))
    pages = [(c["file"][:-4], sorted({p for p, _ in c["parts"]})) for c in found]
    rank = next((i + 1 for i, c in enumerate(found) if any(c["file"] == f and any(p == n for n, _ in c["parts"]) for f, p in q["sources"])), None)
    print(f"{q['n']:>2} {q['kind']:<8} expected {q['sources'][0][0][:-4]} p.{q['sources'][0][1]} -> rank {rank or 'MISSED'} | top: " + "; ".join(f"{f[:22]} {p}" for f, p in pages[:3]))

def count(group):
    content = [{"type": "document", "title": d["file"][:-4], "citations": {"enabled": True}, "source": {"type": "content", "content": [
        {"type": "text", "text": f"[pagina {i}]\n{p}"} for i, p in enumerate(d["pages"], 1)]}} for d in group]
    body = json.dumps({"model": "claude-sonnet-5-5", "messages": [{"role": "user", "content": content + [{"type": "text", "text": "x"}]}]}).encode()
    return json.load(urllib.request.urlopen(urllib.request.Request("https://api.anthropic.com/v1/messages/count_tokens", body, {
        "content-type": "application/json", "anthropic-version": "2023-06-01", "x-api-key": key})))["input_tokens"]
assert sorted(f for c in COURSES.values() for f in c) == [d["file"] for d in docs]
for name, files in [("ALL", [d["file"] for d in docs])] + list(COURSES.items()):
    n = count([d for d in docs if d["file"] in files])
    print(f"{name}: {n} tokens | cache write 5 min ${n*2.5/1e6:.2f}, 1 hour ${n*4/1e6:.2f} | read ${n*0.1/1e6:.3f}")
