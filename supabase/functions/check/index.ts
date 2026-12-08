// The app's only server. It holds the Claude key and the course material, and
// turns a photo into a stream of answers. Secrets: ANTHROPIC_API_KEY, APP_TOKEN,
// and optionally HOURLY_LIMIT (30), ANSWER_MODEL, WEB_TIMEOUT_SECONDS (30), CHECK_MODE.
//
//   GET  /check/chapters
//   POST /check/warm?chapter=&cache=5m|1h
//   POST /check?chapter=&cache=5m|1h&origin=gallery|camera
//        body: one photo, or a multipart form with up to 10 of them, in order
import Anthropic from "@anthropic-ai/sdk";
import { createClient } from "@supabase/supabase-js";
import { encodeBase64 } from "jsr:@std/encoding@1/base64";
import { answer, type Settings, warm } from "./answer.ts";
import type { Cache, Document, Origin } from "./prompt.ts";

const env = (name: string) => Deno.env.get(name) ?? "";
const MAX_UPLOAD = 12_000_000;   // all pictures together
const MAX_PICTURES = 10;

// "split" is what the app gets. CHECK_MODE=old brings back the single request.
// The others are only for tools/eval/speed.py, with ?mode=
const MODES: Record<string, Pick<Settings, "effort" | "strict" | "parts">> = {
  split: { effort: "medium", strict: true, parts: 3 },
  old: { effort: "medium", strict: false, parts: 1 },
  five: { effort: "medium", strict: true, parts: 5 },
  low: { effort: "low", strict: true, parts: 3 },
};

function database() {
  const secret = JSON.parse(env("SUPABASE_SECRET_KEYS") || "{}").default ?? env("SUPABASE_SERVICE_ROLE_KEY");
  return createClient(env("SUPABASE_URL"), secret, { auth: { persistSession: false } });
}

const json = (status: number, body: unknown) => Response.json(body, { status });
const fail = (status: number, message: string) => json(status, { error: message });

async function digest(s: string) {
  return new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s)));
}

/** Compares digests without stopping at the first difference. */
async function hasToken(req: Request) {
  const expected = env("APP_TOKEN");
  if (!expected) return false;
  const [a, b] = await Promise.all([digest(req.headers.get("x-app-token") ?? ""), digest(expected)]);
  return a.reduce((different, byte, i) => different | (byte ^ b[i]), 0) === 0;
}

/** The pictures in the request, or what is wrong with them. */
async function read(req: Request): Promise<Uint8Array[] | string> {
  let photos: Uint8Array[];
  if (req.headers.get("content-type")?.startsWith("multipart/form-data")) {
    const form = await req.formData().catch(() => null);
    const files = [...form?.values() ?? []].filter((v) => v instanceof File);
    if (files.length > MAX_PICTURES) return `Send at most ${MAX_PICTURES} pictures`;
    photos = await Promise.all(files.map(async (f) => new Uint8Array(await f.arrayBuffer())));
  } else {
    photos = [new Uint8Array(await req.arrayBuffer())];
  }
  const isPhoto = (p: Uint8Array) => (p[0] === 0xff && p[1] === 0xd8) || (p[0] === 0x89 && p[1] === 0x50);
  return photos.length && photos.every(isPhoto) ? photos : "Send JPEG or PNG photos";
}

Deno.serve(async (req) => {
  try {
    if (!await hasToken(req)) return fail(401, "Wrong or missing app token");
    const url = new URL(req.url);
    const path = url.pathname.replace(/^.*\/check/, "").replace(/\/$/, "");
    const db = database();

    if (req.method === "GET" && path === "/chapters") {
      const { data, error } = await db.from("chapters").select("chapter, files, pages").order("chapter");
      if (error) throw error;
      return json(200, data);
    }
    if (req.method !== "POST" || (path !== "" && path !== "/warm")) return fail(404, "Not found");

    const chapter = url.searchParams.get("chapter") ?? "";
    const cache = url.searchParams.get("cache") ?? "5m";
    const origin = url.searchParams.get("origin") ?? "";
    if (cache !== "5m" && cache !== "1h") return fail(400, "cache must be 5m or 1h");
    if (path === "" && origin !== "gallery" && origin !== "camera") return fail(400, "origin must be gallery or camera");

    let photos: Uint8Array[] = [];
    if (path === "") {
      if (Number(req.headers.get("content-length") ?? 0) > MAX_UPLOAD) return fail(413, "The pictures are too big");
      const upload = await read(req);
      if (typeof upload === "string") return fail(400, upload);
      photos = upload;
      if (photos.reduce((sum, p) => sum + p.length, 0) > MAX_UPLOAD) return fail(413, "The pictures are too big");
    }
    if (!env("ANTHROPIC_API_KEY")) return fail(503, "ANTHROPIC_API_KEY isn't set on the server");

    // Always the same order, so the cached prompt stays byte-identical.
    let query = db.from("documents").select("file, pages").order("file");
    if (chapter) query = query.eq("chapter", chapter);
    const { data, error } = await query;
    if (error) throw error;
    const documents = data as Document[];
    if (!documents.length) return fail(404, chapter ? `No material in the chapter "${chapter}"` : "No material on the server yet");

    const limit = parseInt(env("HOURLY_LIMIT")) || 30;
    const room = await db.rpc("take_request", { p_kind: path ? "warm" : "check", p_limit: limit });
    if (room.error) throw room.error;
    if (!room.data) return fail(429, `Limit reached: ${limit} an hour. Try again later.`);

    const client = new Anthropic({ apiKey: env("ANTHROPIC_API_KEY"), timeout: 140_000 });
    const model = env("ANSWER_MODEL") || "claude-sonnet-5-5";
    const settings = {
      ...MODES[url.searchParams.get("mode") ?? (env("CHECK_MODE") || "split")] ?? MODES.split,
      model,
      fallbackModel: model,
      webTimeoutMs: (parseFloat(env("WEB_TIMEOUT_SECONDS")) || 30) * 1000,
    };
    if (path === "/warm") return json(200, await warm(client, settings, documents, cache as Cache));

    const pictures = photos.map((p) => ({ data: encodeBase64(p), mediaType: p[0] === 0xff ? "image/jpeg" as const : "image/png" as const }));
    const gone = new AbortController();
    const encoder = new TextEncoder();
    let beat: ReturnType<typeof setInterval> | undefined;
    const body = new ReadableStream<Uint8Array>({
      async start(controller) {
        const write = (s: string) => {
          if (!gone.signal.aborted) controller.enqueue(encoder.encode(s));
        };
        beat = setInterval(() => write(": still working\n\n"), 10_000);
        try {
          await answer(client, settings, {
            pictures,
            origin: origin as Origin, cache: cache as Cache, documents,
          }, (event) => write(`data: ${JSON.stringify(event)}\n\n`), gone.signal);
        } catch (e) {
          console.error(e);
          write(`data: ${JSON.stringify({ type: "error", message: "The server had a problem" })}\n\n`);
        }
        clearInterval(beat);
        if (!gone.signal.aborted) controller.close();
      },
      // The app went away: stop paying for answers nobody reads.
      cancel() {
        clearInterval(beat);
        gone.abort();
      },
    });
    return new Response(body, { headers: { "content-type": "text/event-stream", "cache-control": "no-cache" } });
  } catch (e) {
    console.error(e);
    return fail(500, "The server had a problem");
  }
});
