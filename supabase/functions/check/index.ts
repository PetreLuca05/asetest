// The app's only server. It holds the Claude key and the course material, and
// turns a photo into a stream of answers. Secrets: ANTHROPIC_API_KEY, APP_TOKEN,
// and optionally HOURLY_LIMIT (30), ANSWER_MODEL, WEB_TIMEOUT_SECONDS (30), CHECK_MODE.
//
//   GET  /check/courses
//   GET  /check/files?course=
//   GET  /check/pdf?course=&file=      a link that works for 10 minutes
//   POST /check/warm?course=&chapter=&cache=5m|1h
//   POST /check?course=&chapter=&cache=5m|1h&origin=gallery|camera
//        no chapter = the whole class, without its optional books
//        body: one photo, or a multipart form with up to 10 of them as "photo", in order,
//        and optionally "material": [{file, pages}] from the phone, used instead of a class
import Anthropic from "@anthropic-ai/sdk";
import { createClient } from "@supabase/supabase-js";
import { encodeBase64 } from "jsr:@std/encoding@1/base64";
import { answer, type Settings, warm } from "./answer.ts";
import type { Cache, Document, Origin } from "./prompt.ts";

const env = (name: string) => Deno.env.get(name) ?? "";
const MAX_UPLOAD = 12_000_000;   // all pictures together
const MAX_PICTURES = 10;
const MAX_MATERIAL = 6_000_000;      // bytes of text from the phone
const MAX_CHARACTERS = 1_800_000;   // what fits in one request to Claude, with room for the answers
// For requests that don't name a class: tools/eval, and apps from before there were several.
const FIRST_COURSE = "Tehnica operațiunilor de comerț exterior";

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

/** Material sent by the phone, or null if it isn't what it should be. */
function material(text: string): Document[] | null {
  try {
    const all = JSON.parse(text);
    const good = Array.isArray(all) && all.length > 0 && all.every((d) =>
      typeof d?.file === "string" && Array.isArray(d.pages) && d.pages.length > 0 && d.pages.every((p: unknown) => typeof p === "string"));
    return good ? all.map(({ file, pages }) => ({ file, pages })) : null;
  } catch {
    return null;
  }
}

/** The pictures in the request and the phone's own material, or what is wrong with them. */
async function read(req: Request): Promise<{ photos: Uint8Array[]; documents: Document[] | null } | string> {
  let photos: Uint8Array[], documents: Document[] | null = null;
  if (req.headers.get("content-type")?.startsWith("multipart/form-data")) {
    const form = await req.formData().catch(() => null);
    const own = form?.get("material");
    if (own) {
      if (own instanceof File && own.size > MAX_MATERIAL) return "The PDFs on the phone have too much text for one check";
      documents = material(own instanceof File ? await own.text() : own);
      if (!documents) return "The material from the phone isn't readable";
      if (documents.reduce((sum, d) => sum + d.pages.reduce((n, p) => n + p.length, 0), 0) > MAX_CHARACTERS) {
        return "The PDFs on the phone have too much text for one check";
      }
    }
    const files = [...form?.getAll("photo") ?? []].filter((v) => v instanceof File);
    if (files.length > MAX_PICTURES) return `Send at most ${MAX_PICTURES} pictures`;
    photos = await Promise.all(files.map(async (f) => new Uint8Array(await f.arrayBuffer())));
  } else {
    photos = [new Uint8Array(await req.arrayBuffer())];
  }
  const isPhoto = (p: Uint8Array) => (p[0] === 0xff && p[1] === 0xd8) || (p[0] === 0x89 && p[1] === 0x50);
  return photos.length && photos.every(isPhoto) ? { photos, documents } : "Send JPEG or PNG photos";
}

Deno.serve(async (req) => {
  try {
    if (!await hasToken(req)) return fail(401, "Wrong or missing app token");
    const url = new URL(req.url);
    const path = url.pathname.replace(/^.*\/check/, "").replace(/\/$/, "");
    const db = database();

    if (req.method === "GET" && path === "/chapters") {
      const { data, error } = await db.from("courses").select("chapter, files, pages").eq("course", FIRST_COURSE).order("chapter");
      if (error) throw error;
      return json(200, data);
    }
    if (req.method === "GET" && path === "/courses") {
      const { data, error } = await db.from("courses").select("year, semester, course, chapter, optional, files, pages, characters")
        .order("year", { ascending: false }).order("semester", { ascending: false }).order("course").order("optional").order("chapter");
      if (error) throw error;
      return json(200, data);
    }
    if (req.method === "GET" && path === "/files") {
      const { data, error } = await db.from("files").select("chapter, optional, file, pages, pdf_bytes")
        .eq("course", url.searchParams.get("course") ?? "").order("optional").order("chapter").order("file");
      if (error) throw error;
      return json(200, data);
    }
    if (req.method === "GET" && path === "/pdf") {
      const { data, error } = await db.from("files").select("sha256, pdf_bytes")
        .eq("course", url.searchParams.get("course") ?? "").eq("file", url.searchParams.get("file") ?? "").maybeSingle();
      if (error) throw error;
      if (!data?.pdf_bytes) return fail(404, "This PDF isn't on the server");
      const link = await db.storage.from("pdfs").createSignedUrl(`${data.sha256}.pdf`, 600);
      if (link.error) throw link.error;
      return json(200, { url: link.data.signedUrl });
    }
    if (req.method !== "POST" || (path !== "" && path !== "/warm")) return fail(404, "Not found");

    const course = url.searchParams.get("course") || FIRST_COURSE;
    const chapter = url.searchParams.get("chapter") ?? "";
    const cache = url.searchParams.get("cache") ?? "5m";
    const origin = url.searchParams.get("origin") ?? "";
    if (cache !== "5m" && cache !== "1h") return fail(400, "cache must be 5m or 1h");
    if (path === "" && origin !== "gallery" && origin !== "camera") return fail(400, "origin must be gallery or camera");

    let photos: Uint8Array[] = [], own: Document[] | null = null;
    if (path === "") {
      if (Number(req.headers.get("content-length") ?? 0) > MAX_UPLOAD + MAX_MATERIAL) return fail(413, "The pictures are too big");
      const upload = await read(req);
      if (typeof upload === "string") return fail(400, upload);
      photos = upload.photos;
      own = upload.documents;
      if (photos.reduce((sum, p) => sum + p.length, 0) > MAX_UPLOAD) return fail(413, "The pictures are too big");
    }
    if (!env("ANTHROPIC_API_KEY")) return fail(503, "ANTHROPIC_API_KEY isn't set on the server");

    // Always the same order, so the cached prompt stays byte-identical.
    const stored = async () => {
      const query = db.from("documents").select("file, pages").eq("course", course).order("file");
      const { data, error } = await (chapter ? query.eq("chapter", chapter) : query.eq("optional", false));
      if (error) throw error;
      return data as Document[];
    };
    const documents = own ?? await stored();
    if (!documents.length) return fail(404, `No material for ${[course, chapter].filter(Boolean).join(", ")}`);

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
