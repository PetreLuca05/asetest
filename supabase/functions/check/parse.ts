import { type Document, title } from "./prompt.ts";

export type Named = { file: string; page: number; quote: string };
export type Parsed = {
  question: string;
  answer: string;
  confidence: number | null;
  source: Named | null;
  outside: boolean;
  /** Nothing more will be written about this question. */
  done: boolean;
};

/** Reads the Q:/A:/C:/S: lines of text that may still be arriving. */
export function parse(text: string, complete: boolean): Parsed[] {
  const items: Parsed[] = [];
  let field = "";
  const all = text.split("\n");
  all.forEach((raw, i) => {
    const line = raw.trim();
    const arriving = !complete && i === all.length - 1;
    if (!line) return;
    // Could still become a marker, "9" could become "95", a quote could go on.
    if (arriving && (line.length < 2 || /^[CS]:/.test(line))) return;
    const marker = /^([QACS]):\s*(.*)$/.exec(line);
    const last = items[items.length - 1];
    if (marker?.[1] === "Q") {
      if (last) last.done = true;
      items.push({ question: marker[2], answer: "", confidence: null, source: null, outside: false, done: false });
      field = "Q";
    } else if (!last) {
      return;
    } else if (marker) {
      field = marker[1];
      if (field === "A") last.answer = marker[2];
      if (field === "C") last.confidence = Math.min(100, parseInt(marker[2].match(/\d+/)?.[0] ?? "")) || null;
      if (field === "S") last.source = named(marker[2]);
    } else if (field === "Q") last.question += "\n" + line;
    else if (field === "A") last.answer += "\n" + line;
  });
  if (complete && items.length) items[items.length - 1].done = true;
  for (const [i, item] of items.entries()) {
    item.outside = /^OUTSIDE\b/.test(item.answer);
    // Don't show "OUTSI" while the word is still being written.
    const writing = !item.done && i === items.length - 1 && "OUTSIDE".startsWith(item.answer);
    if (item.outside || writing) item.answer = "";
  }
  return items;
}

function named(line: string): Named | null {
  const [file, page, ...quote] = line.split("|").map((s) => s.trim());
  const number = parseInt(page?.match(/\d+/)?.[0] ?? "");
  return file && number ? { file, page: number, quote: quote.join(" | ").replace(/^["„“”«]+|["„“”»]+$/g, "") } : null;
}

/** Letters and digits only, so spacing, diacritics, case, quotes and Markdown don't matter. */
export const plain = (s: string) =>
  s.replace(/<[^>]*>/g, " ").normalize("NFKD").toLowerCase().replace(/[^\p{L}\p{N}]/gu, "");

/** The stored file Claude meant, even if it wrote the name a little differently. */
export function findFile(name: string, documents: Document[]): Document | undefined {
  const wanted = plain(title(name));
  return documents.find((d) => plain(title(d.file)) === wanted) ??
    // e.g. 'CURSURILE 12 (document "CURSUL 12")'. The longest match wins.
    documents.filter((d) => wanted.includes(plain(title(d.file))))
      .sort((a, b) => plain(b.file).length - plain(a.file).length)[0];
}

/** The same characters, ignoring only spaces and line breaks. */
const exact = (s: string) => s.normalize("NFC").replace(/\s+/gu, "");

/** Shorter quotes (in characters, without spaces) could be on a page by chance. */
const MIN_EXACT = 15;

/** Every page with the exact quote; the one closest to the named page, or 0. */
function findPage(source: Named, pages: string[]): number {
  const quote = exact(source.quote);
  if (quote.length < MIN_EXACT) return 0;
  return pages.flatMap((text, i) => exact(text).includes(quote) ? [i + 1] : [])
    .sort((a, b) => Math.abs(a - source.page) - Math.abs(b - source.page))[0] ?? 0;
}

/**
 * Is the quote really on that page of the stored Markdown? Claude often names the
 * page next to the right one, so an exact quote elsewhere in the file corrects it.
 */
export function check(source: Named | null, documents: Document[]) {
  if (!source) return { status: "unverified" as const, file: null, page: null, quote: null };
  const document = findFile(source.file, documents);
  const page = document?.pages[source.page - 1];
  // "..." may skip words, but every part must be on the page.
  const parts = source.quote.split(/\.{3}|…/).map(plain).filter(Boolean);
  const text = page ? plain(page) : "";
  const named = parts.join("").length >= 8 && parts.every((p) => text.includes(p));
  const found = named ? source.page : document ? findPage(source, document.pages) : 0;
  return {
    status: found ? "verified" as const : "unverified" as const,
    file: document ? title(document.file) : source.file,
    page: found || source.page,
    quote: source.quote,
  };
}
