"""Keyword search (BM25) over the converted Markdown, split by section."""
import collections, math, re, unicodedata

CHUNK = 1700   # characters, about 800 tokens in Romanian
STOP = set("a al ale ai au ca care ce cel cea cu de din dintre este fi fie in intre la mai nu o pe pentru prin sau se si sunt un una unui unei unul urmatoarele selectati multe the of and to".split())

def terms(text):
    """Without diacritics (so ş = ș = s), cut to a stem-like prefix: export, exportul, exportului."""
    text = "".join(c for c in unicodedata.normalize("NFD", text.lower()) if not unicodedata.combining(c))
    return [w if w.isdigit() else w[:6] for w in re.findall(r"[a-z0-9]+", text) if w not in STOP and (len(w) > 1 or w.isdigit())]

def split(documents):
    """Chunks follow headings; long sections break at paragraphs, small ones are joined."""
    chunks = []
    for d in documents:
        heading, parts, size = "", [], 0
        def close(overlap):
            nonlocal parts, size
            if parts:
                chunks.append({"file": d["file"], "heading": heading, "parts": parts})
            parts = parts[-1:] if overlap and parts and len(parts[-1][1]) < 300 else []
            size = sum(len(t) for _, t in parts)
        for number, page in enumerate(d["pages"], 1):
            if page == "[blank]":
                continue
            for paragraph in re.split(r"\n\s*\n", page):
                title = re.match(r"#+\s*(.+)", paragraph)
                if title and size > CHUNK / 2:
                    close(False)
                elif size + len(paragraph) > CHUNK and size:
                    close(True)
                if title:
                    heading = title.group(1)
                parts.append((number, paragraph))
                size += len(paragraph)
        close(False)
    return chunks

class Index:
    def __init__(self, documents):
        self.chunks = split(documents)
        self.counts = [collections.Counter(terms(c["file"] + " " + c["heading"] + " " + " ".join(t for _, t in c["parts"]))) for c in self.chunks]
        self.sizes = [sum(c.values()) for c in self.counts]
        self.mean = sum(self.sizes) / len(self.sizes)
        df = collections.Counter(t for c in self.counts for t in c)
        self.idf = {t: math.log(1 + (len(self.chunks) - n + 0.5) / (n + 0.5)) for t, n in df.items()}

    def find(self, query, top=8):
        wanted = collections.Counter(terms(query))
        def score(i):
            c, norm = self.counts[i], 1.2 * (0.25 + 0.75 * self.sizes[i] / self.mean)
            return sum(self.idf[t] * c[t] * 2.2 / (c[t] + norm) for t in wanted if t in c)
        order = sorted(range(len(self.chunks)), key=score, reverse=True)
        return [self.chunks[i] for i in order[:top]]
