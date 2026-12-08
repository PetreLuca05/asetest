"""Talks to the asetest database with the server key, which comes from the signed-in
Supabase CLI and only ever lives in memory."""
import json, subprocess, urllib.error, urllib.request

REF = "nltuajbkxxyinepzotwi"
URL = f"https://{REF}.supabase.co"
_key = None

def key():
    global _key
    if not _key:
        r = subprocess.run(["supabase", "projects", "api-keys", "--reveal", f"--remote={REF}", "--output", "json"],
                           capture_output=True, text=True)
        if r.returncode:
            raise SystemExit("The Supabase CLI couldn't get the server key. Run: supabase login")
        _key = next(k["api_key"] for k in json.loads(r.stdout) if k["type"] == "secret")
    return _key

def put_pdf(name, path):
    """Into the private bucket. False if the file is too big for it."""
    request = urllib.request.Request(f"{URL}/storage/v1/object/pdfs/{name}", open(path, "rb").read(),
                                     {"apikey": key(), "authorization": f"Bearer {key()}", "content-type": "application/pdf", "x-upsert": "true"}, method="POST")
    try:
        urllib.request.urlopen(request, timeout=300).read()
        return True
    except urllib.error.HTTPError as e:
        message = e.read().decode()
        if e.code == 413 or "exceeded the maximum" in message:
            return False
        raise SystemExit(f"{name}: {e.code} {message}")

def call(method, path, body=None, prefer=None):
    headers = {"apikey": key(), "content-type": "application/json"}
    if prefer:
        headers["prefer"] = prefer
    data = None if body is None else json.dumps(body, ensure_ascii=False).encode()
    try:
        with urllib.request.urlopen(urllib.request.Request(f"{URL}/rest/v1/{path}", data, headers, method=method), timeout=60) as r:
            text = r.read()
            return json.loads(text) if text else None
    except urllib.error.HTTPError as e:
        raise SystemExit(f"{method} {path.split('?')[0]}: {e.code} {e.read().decode()}")
