// cd supabase/functions/check && deno test --allow-all      (fake Claude, nothing is billed)
import { assert, assertEquals } from "jsr:@std/assert@1";
import { answer, type Item } from "./answer.ts";
import { check, parse } from "./parse.ts";
import { documentBlocks, request } from "./prompt.ts";

const documents = [
  { file: "CURSUL 12.pdf", pages: ["Titlurile trebuie neapărat să fi fost **acceptate** în prealabil\nde importator."] },
  { file: "CURSUL 4 SLIDE-URI.pdf", pages: ["x", "| Proiectarea și construirea standului | 40-45 % |"] },
];
const TEXT = `Q: 1. Titlurile?
A: b. acceptate
C: 97
S: CURSURILE 12 (document "CURSUL 12") | 1 | "sa fi fost acceptate în  prealabil de importator"

Q: 2. Ungaria?
A: OUTSIDE

Q: 3. Standul?
A: d. 40-45%
a. altceva
C: 90
S: CURSUL 4 SLIDE-URI | pagina 1 | Proiectarea și construirea standului | 40-45 %
`;

Deno.test("a source is verified if the quote is on the named page", () => {
  const [one, , three] = parse(TEXT, true);
  assertEquals(check(one.source, documents).status, "verified");
  assertEquals(check(one.source, documents).file, "CURSUL 12");
  assertEquals(check({ file: "CURSUL 12", page: 2, quote: "sa fi fost acceptate in prealabil" }, documents).page, 1);
  assertEquals(check({ ...three.source!, page: 2 }, documents).status, "verified");
  assertEquals(check({ ...one.source!, quote: "de" }, documents).status, "unverified");
  assertEquals(check(null, documents).status, "unverified");
});

Deno.test("a wrong page is corrected by the same words and numbers in the same file", () => {
  const quote = "Titlurile se scontează la bancă";
  const pages = ["x", `a ${quote} b`, "x", "x", "x", "x", "**Titlurile** se\n scontează, la „bancă”", "scurt 12"];
  const docs = [{ file: "A.pdf", pages }, { file: "B.pdf", pages: ["x", "x", "Doar în fișierul B se află asta"] }];
  const on = (page: number, q = quote) => { const c = check({ file: "A", page, quote: q }, docs); return [c.status, c.page]; };
  assertEquals(on(3), ["verified", 2]);
  assertEquals(on(6), ["verified", 7]);   // the closest one
  assertEquals(on(3, "Titlurile se sconteaza la banca"), ["verified", 2]);
  assertEquals(on(3, "Titlurile la bancă se scontează"), ["unverified", 3]);
  assertEquals(on(3, "Titlurile se scontează bancă"), ["unverified", 3]);
  assertEquals(on(3, "itlurile se scontează la bancă"), ["unverified", 3]);
  assertEquals(on(3, "scurt 12"), ["unverified", 3]);
  assertEquals(on(3, "Doar în fișierul B se află asta"), ["unverified", 3]);
});

Deno.test("numbers must match exactly when a page is corrected", () => {
  const same = (a: string, b: string) =>
    check({ file: "A", page: 1, quote: `Valoarea totală este ${a}` }, [{ file: "A.pdf", pages: ["x", `| Valoarea totală | este | ${b} |`] }]).status === "verified";
  for (const [a, b] of [["19.228", "**19.228**"], ["5%", "5 %"], ["40-45 %", "40–45%"], ["-5", "−5"], ["5 %", "5 \\%"]]) assert(same(a, b), `${a} ${b}`);
  for (const [a, b] of [["19.228", "19,228"], ["19.228", "19228"], ["5", "5%"], ["5%", "5"], ["5", "-5"], ["-5", "5"], ["5", "15"], ["5", "5.5"], ["5", "5,0"], ["40-45", "40 45"], ["5%", "5‰"]]) {
    assert(!same(a, b), `${a} ${b}`);
  }
});

Deno.test("a wrong file name is corrected only if one file has the quote", () => {
  const quote = "un document de tranzit T1 pentru mărfuri";
  const docs = [{ file: "CURSURILE 8-9.pdf", pages: ["x", quote] }, { file: "CURS VAMA 1.pdf", pages: ["x"] }];
  const c = check({ file: "CURSUL 8-9", page: 1, quote }, docs);
  assertEquals([c.status, c.file, c.page], ["verified", "CURSURILE 8-9", 2]);
  docs[1].pages.push(quote);
  assertEquals(check({ file: "CURSUL 8-9", page: 1, quote }, docs).status, "unverified");
  assertEquals(check({ file: "CURSUL 8-9", page: 1, quote: "altceva care nu există" }, docs).status, "unverified");
});

Deno.test("half-written text never shows markers, OUTSIDE or half a number", () => {
  for (let n = 0; n <= TEXT.length; n++) {
    for (const i of parse(TEXT.slice(0, n), false)) {
      assert(!/OUT|^[QACS]:/m.test(i.answer), i.answer);
      assert([null, 97, 90].includes(i.confidence));
    }
  }
});

Deno.test("the cached part is byte-identical", () => {
  assertEquals(JSON.stringify(documentBlocks(documents, "5m")), JSON.stringify(documentBlocks(structuredClone(documents), "5m")));
  assertEquals(documentBlocks(documents, "5m")[1].source.content[0].text, "[pagina 1]\nx");
});

// deno-lint-ignore no-explicit-any
function fake(stream: string, fallback: (web: boolean, signal: AbortSignal) => Promise<any>, stop = "end_turn") {
  return { messages: { create: (body: any, options: any) => {
    if (!body.stream) return fallback(!!body.tools, options.signal);
    return Promise.resolve((async function* () {
      yield { type: "message_start", message: { usage: { input_tokens: 10, cache_read_input_tokens: 1000 } } };
      for (let i = 0; i < stream.length; i += 7) {
        await new Promise((r) => setTimeout(r, 0));
        yield { type: "content_block_delta", delta: { type: "text_delta", text: stream.slice(i, i + 7) } };
      }
      yield { type: "message_delta", delta: { stop_reason: stop }, usage: { output_tokens: 5 } };
    })());
  } } } as any;
}
const reply = (text: string, extra: unknown[] = []) => ({ content: [...extra, { type: "text", text }], usage: { input_tokens: 1, output_tokens: 1 } });

async function run(client: any, webTimeoutMs = 1000, origin: "gallery" | "camera" = "gallery") {
  const events: any[] = [];
  await answer(client, { model: "claude-sonnet-5-5", fallbackModel: "claude-sonnet-5-5", effort: "medium", strict: false, parts: 1, webTimeoutMs }, { pictures: [{ data: "", mediaType: "image/jpeg" }], origin, cache: "5m", documents },
    (e) => events.push(e), new AbortController().signal);
  const final = new Map<number, Item>(events.filter((e) => e.type === "item").map((e) => [e.id, e]));
  return { events, items: [...final.values()].sort((a, b) => a.id - b.id) };
}

Deno.test("material answers don't wait for a slow fallback", async () => {
  const { events, items } = await run(fake(TEXT, async () => {
    await new Promise((r) => setTimeout(r, 300));
    return reply("Caut.\nQ: 2. Ungaria?\nA: d. 27%\nC: 97", [{ type: "web_search_tool_result", content: [{ url: "https://x.ro", title: "X" }] }]);
  }));
  assertEquals(items.map((i) => [i.label, i.answer, i.confidence]), [["material", "b. acceptate", 97], ["web", "d. 27%", 97], ["material", "d. 40-45%\na. altceva", 90]]);
  assert(events.findIndex((e) => e.id === 2 && e.confidence) < events.findIndex((e) => e.label === "web"));
  assert(events.some((e) => e.id === 0 && e.source.status === "checking"));
  assertEquals(events.at(-1).type, "done");
});

Deno.test("web search that hangs or fails still ends in an answer", async () => {
  const general = fake(TEXT, (web, signal) => web
    ? new Promise((_, no) => signal.addEventListener("abort", () => no(new Error("timeout"))))
    : Promise.resolve(reply("A: d. 27%\nC: 80")));
  assertEquals((await run(general, 50)).items[1].label, "general");
  let calls = 0;
  const flaky = fake(TEXT, () => ++calls < 3 ? Promise.reject(new Error("529")) : Promise.resolve(reply("A: d. 27%\nC: 80")));
  assertEquals((await run(flaky)).items[1].answer, "d. 27%");
});

Deno.test("a cut-off answer is redone and reported", async () => {
  const { events, items } = await run(fake("Q: 1. Unu?\nA: b. acc", () => Promise.resolve(reply("A: b. acceptate\nC: 70")), "max_tokens"));
  assertEquals([items[0].answer, items[0].label], ["b. acceptate", "general"]);
  assert(events.some((e) => e.type === "error"));
});

Deno.test("camera photos keep blank questions blank", async () => {
  const { items } = await run(fake("Q: 1. Unu?\nA: Necompletat\n", () => Promise.reject(new Error("must not be called"))), 50, "camera");
  assertEquals([items[0].answer, items[0].label, items[0].source.status], ["Necompletat", "material", "none"]);
});

Deno.test("web links start with the page Claude cited", async () => {
  const { items } = await run(fake(TEXT, () => Promise.resolve({
    content: [
      { type: "web_search_tool_result", content: [1, 2, 3, 4].map((n) => ({ url: `https://${n}.ro`, title: `${n}` })) },
      { type: "text", text: "Q: 2. Ungaria?\nA: " },
      { type: "text", text: "d. 27%", citations: [{ type: "web_search_result_location", url: "https://4.ro", title: "4" }] },
      { type: "text", text: "\nC: 97" },
    ],
    usage: {},
  })));
  assertEquals([items[1].label, items[1].answer, items[1].source.links?.map((l) => l.title)], ["web", "d. 27%", ["4", "1", "2"]]);
});

Deno.test("the old request is unchanged, and camera photos keep their own format", () => {
  assertEquals(request("gallery"), "Answer this practice test.");
  assert(request("gallery", true, 1, 3).includes("numbered 2, 5, 8, 11,"));
  assert(request("gallery", true).includes("option letter"));
  assert(!request("camera", true).includes("option letter"));
  assert(request("camera", true, 0, 3).includes("Necompletat"));
});

Deno.test("split answers get the printed number as ID, so the app sorts them", async () => {
  const sheets = ["Q: 18. X?\nA: a. 18\n\nQ: 21. X?\nA: a. 21\n", "Q: 16. X?\nA: a. 16\n\nQ: 16. Y?\nA: a. again\n", "Q: fără număr\nA: a. 3\n"];
  let n = 0;
  // deno-lint-ignore no-explicit-any
  const client = { messages: { create: () => Promise.resolve(fakeStream(sheets[n++])) } } as any;
  // deno-lint-ignore no-explicit-any
  const events: any[] = [];
  await answer(client, { model: "claude-sonnet-5-5", fallbackModel: "claude-sonnet-5-5", effort: "medium", strict: true, webTimeoutMs: 50, parts: 3 },
    { pictures: [{ data: "", mediaType: "image/jpeg" }], origin: "gallery", cache: "5m", documents }, (e) => events.push(e), new AbortController().signal);
  const final = new Map(events.filter((e) => e.type === "item").map((e) => [e.id, e.answer]));
  assertEquals([...final].sort((a, b) => a[0] - b[0]), [[3, "a. 3"], [16, "a. 16"], [18, "a. 18"], [21, "a. 21"], [1016, "a. again"]]);
});

async function* fakeStream(text: string) {
  yield { type: "message_start", message: { usage: {} } };
  for (const c of text) yield { type: "content_block_delta", delta: { type: "text_delta", text: c } };
  yield { type: "message_delta", delta: { stop_reason: "end_turn" }, usage: {} };
}

Deno.test("a split check loads the material once, then starts the other parts", async () => {
  const split = (fails: boolean) => {
    let running = 0, ready = false;
    const log: boolean[] = [];
    // deno-lint-ignore no-explicit-any
    const client = { messages: { create: () => {
      log.push(ready);
      const n = ++running;
      if (fails) return Promise.reject(new Error("529"));
      return Promise.resolve((async function* () {
        await new Promise((r) => setTimeout(r, 30));
        ready = true;
        yield { type: "message_start", message: { usage: { cache_read_input_tokens: 1000 } } };
        yield { type: "content_block_delta", delta: { type: "text_delta", text: n === 3 ? "NONE" : `Q: ${n}. X?\nA: a. ${n}\nC: 90\n` } };
        yield { type: "message_delta", delta: { stop_reason: "end_turn" }, usage: { output_tokens: 5 } };
      })());
    } } } as any;
    return { client, log };
  };
  // deno-lint-ignore no-explicit-any
  const go = async (client: any) => {
    // deno-lint-ignore no-explicit-any
    const events: any[] = [];
    await answer(client, { model: "claude-sonnet-5-5", fallbackModel: "claude-sonnet-5-5", effort: "medium", strict: true, webTimeoutMs: 50, parts: 3 },
      { pictures: [{ data: "", mediaType: "image/jpeg" }], origin: "gallery", cache: "5m", documents }, (e) => events.push(e), new AbortController().signal);
    return events;
  };
  const good = split(false), events = await go(good.client);
  assertEquals(good.log, [false, true, true]);
  assertEquals([...new Set(events.filter((e) => e.type === "item").map((e) => e.id))].sort(), [1, 2]);
  assert(!events.some((e) => e.type === "error"));
  assertEquals(events.at(-1).cache_read, 3000);
  const bad = split(true), failed = await go(bad.client);
  assertEquals(bad.log.length, 1);
  assert(failed.some((e) => e.type === "error"));
});

Deno.test("several pictures go into one request, in order", async () => {
  // deno-lint-ignore no-explicit-any
  let content: any[] = [];
  // deno-lint-ignore no-explicit-any
  const client = { messages: { create: (body: any) => { content = body.messages[0].content; return Promise.resolve(fakeStream("Q: 1. X?\nA: a. 1\n")); } } } as any;
  await answer(client, { model: "claude-sonnet-5-5", fallbackModel: "claude-sonnet-5-5", effort: "medium", strict: true, webTimeoutMs: 50, parts: 1 },
    { pictures: ["one", "two"].map((data) => ({ data, mediaType: "image/jpeg" as const })), origin: "gallery", cache: "5m", documents }, () => {}, new AbortController().signal);
  assertEquals(content.filter((b) => b.type === "image").map((b) => b.source.data), ["one", "two"]);
  assert(content.at(-1).text.includes("on 2 pictures"));
  assert(!request("gallery", true, 0, 3, 1).includes("pictures, in order"));
});

Deno.test("too many questions stops all parts with one clear message", async () => {
  let n = 0;
  // deno-lint-ignore no-explicit-any
  const client = { messages: { create: (_: any, options: any) => {
    const part = n++;
    return Promise.resolve((async function* () {
      yield { type: "message_start", message: { usage: { cache_read_input_tokens: 1000 } } };
      if (part === 0) {
        await new Promise((r) => setTimeout(r, 20));
        for (const text of ["TOO", " MANY"]) yield { type: "content_block_delta", delta: { type: "text_delta", text } };
        return;
      }
      await new Promise((_, no) => options.signal.addEventListener("abort", () => no(new Error("aborted"))));
    })());
  // deno-lint-ignore no-explicit-any
  } } } as any;
  // deno-lint-ignore no-explicit-any
  const events: any[] = [];
  await answer(client, { model: "claude-sonnet-5-5", fallbackModel: "claude-sonnet-5-5", effort: "medium", strict: true, webTimeoutMs: 50, parts: 3 },
    { pictures: ["1", "2"].map((data) => ({ data, mediaType: "image/jpeg" as const })), origin: "gallery", cache: "5m", documents },
    (e) => events.push(e), new AbortController().signal);
  assertEquals(events.map((e) => e.type), ["error", "done"]);
  assert(events[0].message.includes("two checks"));
  assertEquals(events[1].cache_read, 3000);   // all three are billed
  assert(request("gallery", true, 0, 3, 2).includes("TOO MANY"));
  assert(!request("gallery", true, 1, 3, 2).includes("TOO MANY") && !request("gallery", true, 0, 3, 1).includes("TOO MANY"));
});
