"""Compares server settings on the same sheets. Every check is billed.

Usage: LIMIT=8.50 speed.py <result.json> <ledger.json> <option:sheet.jpg> ...
Runs the steps in order. Options are in OPTIONS. "cold-c:real.jpg" expects the material not
to be loaded yet; all other steps stop the test if it has to be loaded again.
LIMIT is the most the ledger may reach. The result file is added to, not replaced.
sheet1/sheet2 are graded with questions.json. real.jpg (tools/eval/private, not in git) is
graded with real.json, and reported as unverified as long as that has no answers.
"""
import json, os, re, sys, time, urllib.error, urllib.parse, urllib.request
here = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, f"{here}/../server")
import app_token
from db import URL

OPTIONS = {                      # see MODES in the server's index.ts
    "a": {"mode": "old"},        # one request
    "c": {"mode": "split"},      # production: three requests
    "d": {"mode": "low"},        # three requests, less thinking
    "f": {"mode": "five"},       # five requests
}
BACKGROUND = 26   # seconds iOS gave the app after leaving it
result, ledger, *steps = sys.argv[1:]
limit = float(os.environ["LIMIT"])
key = lambda file: {q["n"]: q for q in json.load(open(f"{here}/{file}"))}
questions, real = key("questions.json"), key("real.json")
spent = json.load(open(ledger))
runs = json.load(open(result)) if os.path.exists(result) else []
total = lambda: sum(s["cost"] for s in spent)

def letters(answer, q):
    """The chosen letters. If the model left them out, the options with the same text, marked with *."""
    found = "".join(sorted(set(re.findall(r"(?m)^\s*([a-f])[.)]", answer))))
    if found or not q:
        return found
    plain = lambda s: re.sub(r"\W", "", s.lower())
    lines = [plain(x) for x in answer.split("\n")]
    return "".join("abcdef"[i] for i, o in enumerate(q["options"]) if plain(o) in lines) + "*"

def grade(run):
    """{question number: letters}, and what is wrong: None if there is no answer key."""
    book = real if run["sheet"] == "real.jpg" else questions
    got, extra = {}, []
    for pos, i in enumerate(sorted(run["items"], key=lambda i: i["id"])):
        n = re.search(r"\d+", i["question"][:14])
        n = int(n[0]) if n else pos + 1
        if n in got or n not in book:
            extra.append(i["question"][:40])
        else:
            got[n] = letters(i["answer"], book[n])
    want = {"real.jpg": range(1, 16), "sheet1.jpg": range(1, 16), "sheet2.jpg": range(16, 31)}[run["sheet"]]
    wrong = None if any(book[n]["answer"] is None for n in want) else \
        [f"{n}: {got.get(n)} not {book[n]['answer']}" for n in want if n in got and got[n].strip("*") != book[n]["answer"]]
    return got, wrong, [n for n in want if n not in got], extra

for step in steps:
    name, path = step.split(":", 1)
    cold, o, sheet = name.startswith("cold-"), name[-1], os.path.basename(path)
    worst = 1.40 if cold else 0.40
    if total() + worst > limit:
        sys.exit(f"STOPPED before {step}: ${total():.3f} spent, the next step could cost ${worst:.2f}")
    q = urllib.parse.urlencode({"chapter": "", "cache": "5m", "origin": "gallery", **OPTIONS[o]})
    request = urllib.request.Request(f"{URL}/functions/v1/check?{q}", open(path, "rb").read(),
                                     {"x-app-token": app_token.read(), "content-type": "image/jpeg"}, method="POST")
    start, first, last, items, done, errors = time.time(), None, None, {}, {}, []
    try:
        with urllib.request.urlopen(request, timeout=200) as reply:
            for line in reply:
                if not line.startswith(b"data:"):
                    continue
                e, now = json.loads(line[5:]), time.time() - start
                if e["type"] == "item":
                    items[e["id"]] = e
                    if e["answer"]:
                        first, last = first or now, now
                elif e["type"] == "error":
                    errors.append(e["message"])
                else:
                    done = e
    except urllib.error.HTTPError as e:
        sys.exit(f"STOPPED at {step}: {e.code} {e.read().decode()}")   # refused before Claude was called
    except Exception as e:
        errors.append(repr(e))
    cost = done.get("cost")
    spent.append({"sheet": f"{name} {sheet}", "cost": worst if cost is None else cost, "at": time.strftime("%H:%M:%S")})
    json.dump(spent, open(ledger, "w"), indent=1)
    run = {"option": o, "cold": cold, "sheet": sheet, "first": first, "last": last, "total": time.time() - start, **done,
           "errors": errors, "items": list(items.values())}
    runs.append(run)
    json.dump(runs, open(result, "w"), ensure_ascii=False, indent=1)
    got, wrong, missing, extra = grade(run)
    labels = {n: sum(i["label"] == n for i in run["items"]) for n in ("material", "general", "web", "failed")}
    print(f"{name} {sheet}: first {first or 0:.1f} last {last or 0:.1f} total {run['total']:.1f} {'fits' if run['total'] < BACKGROUND else 'TOO LONG'} "
          f"${cost or 0:.3f} out {run.get('output')} write {run.get('cache_write')} | "
          f"wrong {'unverified' if wrong is None else wrong} missing {missing} extra {extra} {labels} "
          f"verified {sum(i['source']['status'] == 'verified' for i in run['items'])}\n    {' '.join(f'{n}{v}' for n, v in sorted(got.items()))}", flush=True)
    if errors or not done:
        sys.exit(f"STOPPED: the request had a problem: {errors}")
    if (run["cache_write"] > 1000) != cold:
        sys.exit(f"STOPPED: expected {'a cold' if cold else 'a loaded'} start, cache write was {run['cache_write']}")
print(f"ledger total ${total():.3f}")
