"""Chapter detection on every sheet given, and the web fallback with and without a forced timeout."""
import sys, time
import pipeline as P
web, *sheets = sys.argv[1:]
for s in sheets:
    t = time.time(); head, qs, cost = P.read_sheet(s)
    print(s.split("/")[-1], head, len(qs), "questions", f"{time.time()-t:.1f}s ${cost:.4f}", flush=True)
for timeout in (30, 0.2):
    P.WEB_TIMEOUT = timeout
    for n in (1, 2):
        r = P.fallback(web, n, time.time())
        print(f"timeout {timeout}: {n} {r['said']!r} {r['confidence']} {r['label']} {r['at_s']:.1f}s ${r['cost']:.3f} {r.get('web_pages')} {r['problem'] or ''}", flush=True)
print(f"spent ${P.spent:.3f}")
