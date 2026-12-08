import type Anthropic from "@anthropic-ai/sdk";
import { type Cache, type Document, documentBlocks, FALLBACK, fallbackRequest, type Origin, request, SYSTEM, TOO_MANY } from "./prompt.ts";
import { check, parse, type Parsed } from "./parse.ts";

export type Effort = "low" | "medium";
/** The fallback for questions outside the material has its own model. */
export type Settings = { model: string; fallbackModel: string; effort: Effort; webTimeoutMs: number; strict: boolean; parts: number };
export type Picture = { data: string; mediaType: "image/jpeg" | "image/png" };
export type Job = { pictures: Picture[]; origin: Origin; cache: Cache; documents: Document[] };
/** label: where the answer comes from. "searching" = not in the material, fallback still running. */
export type Item = {
  type: "item";
  id: number;
  question: string;
  answer: string;
  confidence: number | null;
  label: "material" | "searching" | "general" | "web" | "failed";
  source: { status: "checking" | "verified" | "unverified" | "none"; file?: string | null; page?: number | null; quote?: string | null; links?: { title: string; url: string }[] };
  /** The file and page as Claude wrote them, before any correction. */
  named?: { file: string; page: number };
};
type Emit = (event: Record<string, unknown>) => void;

// $ per million tokens. Haiku costs more when the prompt is over 100K tokens.
type Price = { input: number; output: number; write5m: number; write1h: number; read: number };
const PRICES: Record<string, (tokens: number) => Price> = {
  "claude-sonnet-5-5": () => ({ input: 2, output: 10, write5m: 2.5, write1h: 4, read: 0.1 }),
  "claude-haiku-5-5": (tokens) =>
    tokens > 100_000
      ? { input: 0.5, output: 2.5, write5m: 0.625, write1h: 1, read: 0.05 }
      : { input: 0.1, output: 0.5, write5m: 0.125, write1h: 0.2, read: 0.01 },
};

class Meter {
  cost: number | null = 0;
  cacheRead = 0;
  cacheWrite = 0;
  output = 0;
  constructor(private cache: Cache) {}
  // deno-lint-ignore no-explicit-any
  add(model: string, usage: any) {
    const [fresh, read, write] = [usage.input_tokens ?? 0, usage.cache_read_input_tokens ?? 0, usage.cache_creation_input_tokens ?? 0];
    this.cacheRead += read;
    this.cacheWrite += write;
    this.output += usage.output_tokens ?? 0;
    const p = PRICES[model]?.(fresh + read + write);
    if (!p || this.cost === null) return void (this.cost = null);
    this.cost += (fresh * p.input + (usage.output_tokens ?? 0) * p.output + read * p.read +
      write * (this.cache === "1h" ? p.write1h : p.write5m)) / 1e6 +
      (usage.server_tool_use?.web_search_requests ?? 0) * 0.01;
  }
}

const pictures = (job: Job) =>
  job.pictures.map((p) => ({ type: "image" as const, source: { type: "base64" as const, media_type: p.mediaType, data: p.data } }));

/** The part that is the same for every check and for the warm-up. */
const shared = (settings: Settings) => ({
  model: settings.model,
  system: SYSTEM,
  output_config: { effort: settings.effort },
});

/** Loads the documents into Claude's cache without answering anything. */
export async function warm(client: Anthropic, settings: Settings, documents: Document[], cache: Cache) {
  const reply = await client.messages.create({
    ...shared(settings),
    max_tokens: 0,
    messages: [{ role: "user", content: documentBlocks(documents, cache) }],
  });
  const meter = new Meter(cache);
  meter.add(settings.model, reply.usage);
  return { cost: meter.cost, cache_read: meter.cacheRead, cache_write: meter.cacheWrite };
}

/**
 * Answers from the material, in one stream or split into `parts`. Each question the
 * material doesn't cover gets its own request right away, so it never holds up the others.
 */
export async function answer(client: Anthropic, settings: Settings, job: Job, emit: Emit, gone: AbortSignal) {
  const tooMany = new AbortController();
  const signal = AbortSignal.any([gone, tooMany.signal]);
  const meter = new Meter(job.cache);
  const parts = settings.parts;
  const sent = new Map<number, string>();
  const fallbacks = new Map<number, Promise<void>>();
  // The S line is complete when it is parsed, so its source is checked only once.
  const checked = new Map<number, ReturnType<typeof check>>();
  const verify = (id: number, item: Parsed) => {
    if (!item.source) return check(null, job.documents);
    if (!checked.has(id)) checked.set(id, check(item.source, job.documents));
    return checked.get(id)!;
  };
  const send = (item: Item) => {
    const json = JSON.stringify(item);
    if (sent.get(item.id) !== json) emit(item);
    sent.set(item.id, json);
  };
  const fallBack = (id: number, item: Parsed) => {
    if (!fallbacks.has(id)) fallbacks.set(id, fallback(client, settings, job, id, item.question, meter, send, signal));
  };

  // With several parts, the printed number is the ID: the app sorts by it.
  const ids = new Map<string, number>();
  const taken = new Set<number>();
  const idOf = (part: number, i: number, question: string) => {
    if (parts === 1) return i;
    const key = `${part}/${i}`;
    if (!ids.has(key)) {
      let id = parseInt(question.match(/^(?:Întrebarea\s+)?(\d{1,3})(?!\d)/i)?.[1] ?? "") || part + 1 + i * parts;
      while (taken.has(id)) id += 1000;   // the same number twice on a sheet
      ids.set(key, id);
      taken.add(id);
    }
    return ids.get(key)!;
  };

  /** One stream. `started` runs when Claude starts replying: the material is then in the cache. */
  const stream = async (part: number, started: () => void) => {
    let text = "", stop: string | null = null, problem: string | null = null;
    // deno-lint-ignore no-explicit-any
    let usage: any = null;
    const update = (complete: boolean) =>
      parse(text, complete).forEach((item, i) => {
        // Until the answer starts, the question's number could still be half-written.
        if (parts > 1 && !item.answer && !item.outside && !item.done) return;
        const id = idOf(part, i, item.question);
        // Already handed over, or finished without any answer.
        if (fallbacks.has(id)) return;
        if (item.outside || (item.done && !item.answer)) return fallBack(id, item);
        const blank = job.origin === "camera" && /^Necompletat/i.test(item.answer);
        const source: Item["source"] = blank
          ? { status: "none" }
          : item.source || item.done
          ? verify(id, item)
          : { status: "checking" };
        send({ type: "item", id, question: item.question, answer: item.answer, confidence: item.confidence, label: "material", source,
          ...(item.source ? { named: { file: item.source.file, page: item.source.page } } : {}) });
      });

    try {
      const events = await client.messages.create({
        ...shared(settings),
        max_tokens: 16000,
        stream: true,
        messages: [{
          role: "user",
          content: [...documentBlocks(job.documents, job.cache), ...pictures(job),
            { type: "text", text: request(job.origin, settings.strict, part, parts, job.pictures.length) }],
        }],
      }, { signal });
      for await (const event of events) {
        if (event.type === "message_start") {
          usage = { ...event.message.usage };
          started();
        }
        if (event.type === "message_delta") {
          for (const [k, v] of Object.entries(event.usage)) if (v !== null && v !== undefined) usage[k] = v;
          stop = event.delta.stop_reason;
        }
        if (event.type === "content_block_delta" && event.delta.type === "text_delta") {
          text += event.delta.text;
          if (part === 0 && text.trimStart().startsWith(TOO_MANY)) {
            tooMany.abort();
            break;
          }
          update(false);
        }
      }
    } catch (e) {
      if (gone.aborted) return null;
      problem = e instanceof Error ? e.message : String(e);
    }
    // Also when it was cut off: what was read is billed.
    if (usage) meter.add(settings.model, usage);
    if (tooMany.signal.aborted) return null;
    const whole = !problem && stop === "end_turn";
    // A cut-off last line could be half a number or half an answer, so drop it.
    if (!whole) text = text.slice(0, text.lastIndexOf("\n") + 1);
    update(true);

    if (stop === "refusal") problem = "Claude declined to read this picture";
    else if (stop === "max_tokens") problem = "The test was too long, so some questions at the end may be missing";
    else if (!problem && !whole) problem = "The connection to Claude dropped, so some questions may be missing";
    return { problem, text, found: parse(text, true).length };
  };

  // The first part loads the material. The others start once it is in the cache, and
  // not at all if the first one never started, so it is never paid for twice.
  let begin = (_: boolean) => {};
  const loaded = new Promise<boolean>((done) => begin = done);
  const first = stream(0, () => begin(true)).finally(() => begin(false));
  const results = await Promise.all([
    first,
    ...Array.from({ length: parts - 1 }, async (_, i) => await loaded ? stream(i + 1, () => {}) : null),
  ]);
  if (gone.aborted) return;
  await Promise.all(fallbacks.values());

  let problem = results.find((r) => r?.problem)?.problem ?? null;
  if (tooMany.signal.aborted) problem = "These pictures have more than 60 questions. Split them into two checks";
  if (!problem && !results.some((r) => r?.found)) {
    problem = (parts === 1 && results[0]?.text.trim()) || "No questions found in this picture";
  }
  if (problem) emit({ type: "error", message: problem });
  emit({ type: "done", cost: meter.cost, cache_read: meter.cacheRead, cache_write: meter.cacheWrite, output: meter.output });
}

/** Web search first; if that fails or is too slow, general knowledge alone. Always ends with an answer. */
async function fallback(client: Anthropic, settings: Settings, job: Job, id: number, question: string, meter: Meter,
  send: (item: Item) => void, signal: AbortSignal) {
  const base = { type: "item" as const, id, question };
  send({ ...base, answer: "", confidence: null, label: "searching", source: { status: "none" } });
  for (const web of [true, false, false]) {
    if (signal.aborted) return;
    try {
      const reply = await client.messages.create({
        model: settings.fallbackModel,
        max_tokens: 8000,
        output_config: { effort: "medium" },
        system: FALLBACK,
        messages: [{ role: "user", content: [...pictures(job), { type: "text", text: fallbackRequest(job.origin, question) }] }],
        ...(web ? { tools: [{ type: "web_search_20260318" as const, name: "web_search" as const, max_uses: 2, allowed_callers: ["direct" as const] }] } : {}),
      }, { signal: AbortSignal.any([signal, AbortSignal.timeout(web ? settings.webTimeoutMs : 60_000)]), maxRetries: web ? 0 : 2 });
      meter.add(settings.fallbackModel, reply.usage);
      const said = reply.content.map((b) => b.type === "text" ? b.text : "").join("");
      const item = parse(/^Q:/m.test(said) ? said.slice(said.search(/^Q:/m)) : `Q: ${question}\n${said}`, true)[0];
      if (!item?.answer) continue;
      // The pages Claude cited come first, then the other search results.
      const links = new Map<string, string>();
      for (const b of reply.content) {
        for (const c of b.type === "text" ? b.citations ?? [] : []) {
          if (c.type === "web_search_result_location") links.set(c.url, c.title ?? c.url);
        }
      }
      for (const b of reply.content) {
        if (b.type === "web_search_tool_result" && Array.isArray(b.content)) {
          for (const r of b.content) if (!links.has(r.url)) links.set(r.url, r.title);
        }
      }
      return send({
        ...base, answer: item.answer, confidence: item.confidence, label: links.size ? "web" : "general",
        source: { status: "none", links: [...links].slice(0, 3).map(([url, title]) => ({ url, title })) },
      });
    } catch (e) {
      console.error(`fallback ${web ? "web" : "general"}:`, e instanceof Error ? e.message : e);
    }
  }
  if (!signal.aborted) send({ ...base, answer: "", confidence: null, label: "failed", source: { status: "none" } });
}
