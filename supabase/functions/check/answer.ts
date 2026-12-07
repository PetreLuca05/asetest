import type Anthropic from "@anthropic-ai/sdk";
import { type Cache, type Document, documentBlocks, FALLBACK, fallbackRequest, type Labels, type Origin, request, SYSTEM } from "./prompt.ts";
import { check, parse, type Parsed } from "./parse.ts";

export type Settings = { model: string; webTimeoutMs: number };
export type Job = { image: string; mediaType: "image/jpeg" | "image/png"; origin: Origin; cache: Cache; documents: Document[]; labels?: Labels };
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

// $ per million tokens.
const PRICES: Record<string, { input: number; output: number; write5m: number; write1h: number; read: number }> = {
  "claude-sonnet-5-5": { input: 2, output: 10, write5m: 2.5, write1h: 4, read: 0.1 },
};

class Meter {
  cost: number | null = 0;
  cacheRead = 0;
  cacheWrite = 0;
  constructor(private model: string, private cache: Cache) {}
  // deno-lint-ignore no-explicit-any
  add(usage: any) {
    this.cacheRead += usage.cache_read_input_tokens ?? 0;
    this.cacheWrite += usage.cache_creation_input_tokens ?? 0;
    const p = PRICES[this.model];
    if (!p || this.cost === null) return void (this.cost = null);
    this.cost += ((usage.input_tokens ?? 0) * p.input + (usage.output_tokens ?? 0) * p.output +
      (usage.cache_read_input_tokens ?? 0) * p.read +
      (usage.cache_creation_input_tokens ?? 0) * (this.cache === "1h" ? p.write1h : p.write5m)) / 1e6 +
      (usage.server_tool_use?.web_search_requests ?? 0) * 0.01;
  }
}

const picture = (job: Job) => ({
  type: "image" as const,
  source: { type: "base64" as const, media_type: job.mediaType, data: job.image },
});

/** The part that is the same for every check and for the warm-up. */
const shared = (settings: Settings) => ({
  model: settings.model,
  system: SYSTEM,
  output_config: { effort: "medium" as const },
});

/** Loads the documents into Claude's cache without answering anything. */
export async function warm(client: Anthropic, settings: Settings, documents: Document[], cache: Cache) {
  const reply = await client.messages.create({
    ...shared(settings),
    max_tokens: 0,
    messages: [{ role: "user", content: documentBlocks(documents, cache) }],
  });
  const meter = new Meter(settings.model, cache);
  meter.add(reply.usage);
  return { cost: meter.cost, cache_read: meter.cacheRead, cache_write: meter.cacheWrite };
}

/**
 * Answers from the material in one stream. Each question the material doesn't
 * cover gets its own request right away, so it never holds up the others.
 */
export async function answer(client: Anthropic, settings: Settings, job: Job, emit: Emit, signal: AbortSignal) {
  const meter = new Meter(settings.model, job.cache);
  const sent = new Map<number, string>();
  const fallbacks = new Map<number, Promise<void>>();
  let text = "", stop: string | null = null, problem: string | null = null;

  const send = (item: Item) => {
    const json = JSON.stringify(item);
    if (sent.get(item.id) !== json) emit(item);
    sent.set(item.id, json);
  };
  const fallBack = (id: number, item: Parsed) => {
    if (!fallbacks.has(id)) fallbacks.set(id, fallback(client, settings, job, id, item.question, meter, send, signal));
  };
  const update = (complete: boolean) =>
    parse(text, complete).forEach((item, id) => {
      // Already handed over, or finished without any answer.
      if (fallbacks.has(id)) return;
      if (item.outside || (item.done && !item.answer)) return fallBack(id, item);
      const blank = job.origin === "camera" && /^Necompletat/i.test(item.answer);
      const source: Item["source"] = blank
        ? { status: "none" }
        : item.source || item.done
        ? check(item.source, job.documents)
        : { status: "checking" };
      send({ type: "item", id, question: item.question, answer: item.answer, confidence: item.confidence, label: "material", source,
        ...(item.source ? { named: { file: item.source.file, page: item.source.page } } : {}) });
    });

  try {
    const stream = await client.messages.create({
      ...shared(settings),
      max_tokens: 16000,
      stream: true,
      messages: [{
        role: "user",
        content: [...documentBlocks(job.documents, job.cache, job.labels), picture(job), { type: "text", text: request(job.origin) }],
      }],
    }, { signal });
    // deno-lint-ignore no-explicit-any
    let usage: any = {};
    for await (const event of stream) {
      if (event.type === "message_start") usage = { ...event.message.usage };
      if (event.type === "message_delta") {
        for (const [k, v] of Object.entries(event.usage)) if (v !== null && v !== undefined) usage[k] = v;
        stop = event.delta.stop_reason;
      }
      if (event.type === "content_block_delta" && event.delta.type === "text_delta") {
        text += event.delta.text;
        update(false);
      }
    }
    meter.add(usage);
  } catch (e) {
    if (signal.aborted) return;
    problem = e instanceof Error ? e.message : String(e);
  }
  const whole = !problem && stop === "end_turn";
  // A cut-off last line could be half a number or half an answer, so drop it.
  if (!whole) text = text.slice(0, text.lastIndexOf("\n") + 1);
  update(true);
  await Promise.all(fallbacks.values());

  if (stop === "refusal") problem = "Claude declined to read this picture";
  else if (stop === "max_tokens") problem = "The test was too long, so some questions at the end may be missing";
  else if (!problem && !whole) problem = "The connection to Claude dropped, so some questions may be missing";
  else if (!problem && parse(text, true).length === 0) problem = text.trim() || "No questions found in this picture";
  if (problem) emit({ type: "error", message: problem });
  emit({ type: "done", cost: meter.cost, cache_read: meter.cacheRead, cache_write: meter.cacheWrite });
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
        model: settings.model,
        max_tokens: 8000,
        output_config: { effort: "medium" },
        system: FALLBACK,
        messages: [{ role: "user", content: [picture(job), { type: "text", text: fallbackRequest(job.origin, question) }] }],
        ...(web ? { tools: [{ type: "web_search_20260318" as const, name: "web_search" as const, max_uses: 2, allowed_callers: ["direct" as const] }] } : {}),
      }, { signal: AbortSignal.any([signal, AbortSignal.timeout(web ? settings.webTimeoutMs : 60_000)]), maxRetries: web ? 0 : 2 });
      meter.add(reply.usage);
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
