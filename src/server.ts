import { createServer, type IncomingMessage, type ServerResponse } from "node:http";
import { timingSafeEqual } from "node:crypto";
import { config, isAvailable, findModel, PORT, selection, pendingSelection, validateSelection, saveSelection, type ModelDef } from "./config.ts";
import { medianMsByModel, JUDGE_KEY, createDebate, listDebates, parseListQuery, getDebate, deleteDebate, renameDebate, pinDebate, saveAttachments, saveMessage, nextTurn, hasTurnZeroContent, startTurn, finishTurn, finishDebate } from "./db.ts";
import { ROLES, type Role } from "./debate/prompts.ts";
import { runDebate, runQuickAnswer, withJudgeUsed, type DebateEvent, type Rounds } from "./debate/orchestrator.ts";
import { buildConversation, discussionRoles } from "./debate/followup.ts";
import type { Attachment } from "./debate/prompts.ts";
import { findResearcher } from "./debate/research.ts";
import { cliCatalog, listCatalog, probe } from "./catalog.ts";
import { getHealth, runHealthCheck, isChecking } from "./health.ts";
import { engineToken } from "./bootstrap.ts";
import { redact, redactProcessOutput } from "./redact.ts";
import { errorCode } from "./errors.ts";
import { cliAuthState, findCli, killCliChildren } from "./adapters/cli-base.ts";

redactProcessOutput();

/**
 * Lavoro in corso di una discussione: il dibattito (turno 0) o un turno successivo. Una voce per
 * discussione: un turno nuovo la sostituisce, quindi chi si collega a /events riceve solo gli
 * eventi del turno in corso (o dell'ultimo, per 60 s dopo la fine).
 */
interface Running {
  turn: number;
  events: DebateEvent[];
  clients: Set<ServerResponse>;
  controller: AbortController;
  finished: boolean;
  /**
   * Streaming: testo accumulato dei messaggi in corso, per chi si collega a metà (i `delta` non stanno in
   * `events`: sarebbero migliaia). Chiave fase + voce; si toglie quando arriva il loro `message` o `error`.
   */
  partials: Map<string, Extract<DebateEvent, { type: "delta" }>>;
}
const running = new Map<number, Running>();
/** Oltre questo numero il dibattito diventa lento e consuma quote senza aggiungere idee nuove. */
const MAX_PARTICIPANTS = 10;
const SSE_PING_MS = 10_000;
/** Corpo massimo di una richiesta: domanda + testo degli allegati (60.000) + immagini ridotte (600.000) con il margine dell'escape JSON. */
const MAX_BODY = 1_000_000;
/** Titolo scelto dall'utente con Rinomina: caratteri UTF-16 (`length` di JS, `utf16.count` in Swift). */
const MAX_TITLE = 120;

const CLAUDE_MODELS = ["sonnet", "opus", "haiku"];
const DEFAULT_ROUNDS: Rounds = 3;
const DEFAULT_JUDGE = "claude";

function json(res: ServerResponse, status: number, body: unknown) {
  res.writeHead(status, { "Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store" });
  res.end(JSON.stringify(body));
}

/** Errore dovuto alla richiesta del client: diventa una risposta 4xx, non un 500. */
class BadRequest extends Error {
  status: number;
  constructor(status: number, message: string) { super(message); this.status = status; }
}

/** Token dell'app (vedi bootstrap.ts): confronto a tempo costante. */
function authorized(req: IncomingMessage): boolean {
  if (!engineToken) return true;
  const got = Buffer.from(String(req.headers.authorization ?? ""));
  const want = Buffer.from(`Bearer ${engineToken}`);
  return got.length === want.length && timingSafeEqual(got, want);
}

/** Un errore imprevisto in un lavoro in background si registra: non deve chiudere il motore. */
const logError = (what: string) => (e: unknown) => console.error(`Errore (${what}): ${(e as Error)?.message ?? e}`);

async function readBody(req: IncomingMessage): Promise<unknown> {
  let s = "";
  // Decodifica continua: un carattere accentato a cavallo di due pacchetti non si rovina.
  req.setEncoding("utf8");
  for await (const chunk of req) {
    s += chunk;
    if (s.length > MAX_BODY) throw new BadRequest(413, "richiesta troppo grande");
  }
  try { return JSON.parse(s || "{}"); } catch { throw new BadRequest(400, "JSON non valido"); }
}

/** Corpo JSON che deve essere un oggetto (non null, non elenco). */
async function readObject(req: IncomingMessage): Promise<Record<string, unknown>> {
  const b = await readBody(req);
  if (b === null || typeof b !== "object" || Array.isArray(b)) throw new BadRequest(400, "corpo della richiesta non valido");
  return b as Record<string, unknown>;
}

function send(r: Running, e: DebateEvent) {
  if (e.type === "delta") {
    const k = `${e.phase}|${e.modelId}`;
    const prev = r.partials.get(k);
    const text = e.reset || !prev ? e.text : prev.text + e.text;
    // Accumulato sempre come `reset`: a chi arriva dopo basta un evento con tutto il testo.
    r.partials.set(k, { ...e, text, reset: true });
  } else {
    if (e.type === "message" || e.type === "error") r.partials.delete(`${e.phase}|${e.modelId}`);
    if (e.type === "done") r.partials.clear();
    r.events.push(e);
  }
  const line = `data: ${JSON.stringify(e)}\n\n`;
  for (const c of r.clients) c.write(line);
}

/** Registra il lavoro di una discussione e, alla fine, chiude i flussi e lo toglie dopo 60 s. */
function track(id: number, turn: number, work: (r: Running) => Promise<void>): void {
  const r: Running = { turn, events: [], clients: new Set(), controller: new AbortController(), finished: false, partials: new Map() };
  running.set(id, r);
  // Anche un'eccezione sincrona di `work` diventa un rifiuto: il turno non resta "in corso".
  Promise.resolve().then(() => work(r)).catch((e) => {
    logError(turn ? `discussione ${id}, turno ${turn}` : `dibattito ${id}`)(e);
    // Lavoro finito senza "done": stato e flussi si chiudono qui, o ogni turno nuovo darebbe 409.
    if (r.events.some((x) => x.type === "done")) return;
    try { if (turn) finishTurn(id, "failed"); else finishDebate(id, "failed", null); } catch (err) { logError(`chiusura ${id}`)(err); }
    send(r, { type: "done", status: "failed", error: redact((e as Error)?.message ?? String(e)), error_code: errorCode(e), ...(turn ? { turn } : {}) } as DebateEvent);
  }).finally(() => {
    r.finished = true;
    for (const c of r.clients) c.end();
    // Tiene gli eventi in memoria ancora un po' per chi si ricollega; un turno nuovo nel frattempo
    // ha già sostituito la voce e non va tolto.
    setTimeout(() => { if (running.get(id) === r) running.delete(id); }, 60_000);
  });
}

// ---- Validazione di POST /api/debates ----

const MAX_QUESTION = 20_000;
const MAX_ATTACHMENTS = 5;
const MAX_ATTACHMENT_TEXT = 40_000;
const MAX_ATTACHMENTS_TOTAL = 60_000;
const MAX_ATTACHMENT_NAME = 200;
const MAX_IMAGE_DATA = 250_000;
const MAX_IMAGES_TOTAL = 600_000;
const BASE64_RE = /^[A-Za-z0-9+/]+=*$/;
const ATTACHMENT_KINDS = ["pdf", "text", "image"] as const;

interface DebateRequest {
  question: string;
  models: ModelDef[];
  rounds: Rounds;
  judge: ModelDef;
  claudeModel: string;
  parentContext?: { id: number; question: string; verdict: string };
  webSearch: boolean;
  roles: Record<string, Role>;
  attachments: Attachment[];
}

const fmt = (n: number) => n.toLocaleString("it-IT");

/** Allegati: testo già estratto dall'app. Lunghezze in unità UTF-16 (String.length, come la domanda). */
function parseAttachments(raw: unknown): Attachment[] {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw)) throw new BadRequest(400, "attachments deve essere un elenco");
  if (raw.length > MAX_ATTACHMENTS) throw new BadRequest(400, `massimo ${MAX_ATTACHMENTS} allegati`);
  let total = 0;
  let imagesTotal = 0;
  return raw.map((a, i) => {
    if (a === null || typeof a !== "object" || Array.isArray(a)) throw new BadRequest(400, `allegato ${i + 1} non valido`);
    const { name, kind, text } = a as Record<string, unknown>;
    if (typeof name !== "string" || typeof text !== "string") throw new BadRequest(400, `allegato ${i + 1}: name e text devono essere testi`);
    if (!ATTACHMENT_KINDS.includes(kind as Attachment["kind"])) throw new BadRequest(400, `allegato ${i + 1}: kind deve essere pdf, text o image`);
    if (name.length > MAX_ATTACHMENT_NAME) throw new BadRequest(400, `allegato ${i + 1}: nome troppo lungo (max ${MAX_ATTACHMENT_NAME} caratteri)`);
    if (text.length > MAX_ATTACHMENT_TEXT) throw new BadRequest(400, `allegato ${i + 1}: testo troppo lungo (max ${fmt(MAX_ATTACHMENT_TEXT)} caratteri)`);
    total += text.length;
    if (total > MAX_ATTACHMENTS_TOTAL) throw new BadRequest(400, `allegati troppo lunghi in totale (max ${fmt(MAX_ATTACHMENTS_TOTAL)} caratteri)`);
    // Immagine ridotta (facoltativa, solo kind image): JPEG in base64 senza prefisso data:.
    let imageData: string | undefined;
    const rawImage = (a as Record<string, unknown>).imageData;
    if (rawImage !== undefined) {
      if (kind !== "image") throw new BadRequest(400, `allegato ${i + 1}: imageData è ammesso solo su kind image`);
      if (typeof rawImage !== "string" || !BASE64_RE.test(rawImage)) throw new BadRequest(400, `allegato ${i + 1}: imageData deve essere un JPEG in base64`);
      if (rawImage.length > MAX_IMAGE_DATA) throw new BadRequest(400, `allegato ${i + 1}: immagine troppo grande (max ${fmt(MAX_IMAGE_DATA)} caratteri)`);
      imagesTotal += rawImage.length;
      if (imagesTotal > MAX_IMAGES_TOTAL) throw new BadRequest(400, `immagini troppo grandi in totale (max ${fmt(MAX_IMAGES_TOTAL)} caratteri)`);
      imageData = rawImage;
    }
    // Il nome finisce in un'intestazione del prompt: una riga sola, senza caratteri di controllo.
    const clean = name.replace(/[\p{Cc}\p{Zl}\p{Zp}]+/gu, " ").replace(/^[#\s]+/, "").trim();
    return { name: clean || `allegato ${i + 1}`, kind: kind as Attachment["kind"], text: text.replace(/\u0000/g, ""), ...(imageData ? { imageData } : {}) };
  });
}

// Parti comuni a POST /api/debates e POST /api/debates/:id/followups.

function parseQuestion(body: Record<string, unknown>): string {
  const question = String(body.question ?? "").trim();
  if (question.length > MAX_QUESTION) throw new BadRequest(400, `domanda troppo lunga (max ${fmt(MAX_QUESTION)} caratteri)`);
  if (!question) throw new BadRequest(400, "domanda vuota");
  return question;
}

function parseModels(body: Record<string, unknown>): ModelDef[] {
  if (body.models !== undefined && !Array.isArray(body.models)) throw new BadRequest(400, "models deve essere un elenco");
  // Id duplicati ignorati: lo stesso modello due volte non aggiunge una voce nuova.
  const ids = [...new Set(((body.models as unknown[] | undefined) ?? []).filter((x): x is string => typeof x === "string"))];
  const models = ids.map(findModel).filter((m): m is ModelDef => !!m && isAvailable(m));
  if (models.length < 2) throw new BadRequest(400, "seleziona almeno 2 modelli disponibili");
  if (models.length > MAX_PARTICIPANTS) throw new BadRequest(400, `massimo ${MAX_PARTICIPANTS} partecipanti`);
  return models;
}

function parseRounds(body: Record<string, unknown>): Rounds {
  const rounds = body.rounds ?? DEFAULT_ROUNDS;
  if (typeof rounds !== "number" || !Number.isInteger(rounds) || rounds < 0 || rounds > 3) {
    throw new BadRequest(400, "rounds deve essere 0, 1, 2 o 3");
  }
  return rounds as Rounds;
}

function parseClaudeModel(body: Record<string, unknown>): string {
  const claudeModel = body.claudeModel ?? config.judge.model;
  if (typeof claudeModel !== "string" || !CLAUDE_MODELS.includes(claudeModel)) {
    throw new BadRequest(400, `claudeModel deve essere uno tra: ${CLAUDE_MODELS.join(", ")}`);
  }
  return claudeModel;
}

/** Giudice (o risponditore): "claude" = giudice predefinito, altrimenti un modello disponibile. */
function parseJudge(value: unknown, what: string): ModelDef {
  const id = value ?? DEFAULT_JUDGE;
  const judge = id === DEFAULT_JUDGE
    ? config.judge
    : typeof id === "string" ? config.models.find((m) => m.id === id && isAvailable(m)) : undefined;
  if (!judge) throw new BadRequest(400, `${what} non valido o non disponibile`);
  return judge;
}

function parseWebSearch(body: Record<string, unknown>): boolean {
  if (body.webSearch !== undefined && body.webSearch !== null && typeof body.webSearch !== "boolean") {
    throw new BadRequest(400, "webSearch deve essere true o false");
  }
  return body.webSearch === true;
}

/** Ruoli speciali `{idVoce: "devil"|"checker"}`: gli id che non partecipano si ignorano, un ruolo sconosciuto è un 400. */
function parseRoles(value: unknown, models: ModelDef[]): Record<string, Role> {
  if (value === undefined || value === null) return {};
  if (typeof value !== "object" || Array.isArray(value)) throw new BadRequest(400, "roles deve essere un oggetto");
  const out: Record<string, Role> = {};
  for (const [id, role] of Object.entries(value)) {
    if (!(ROLES as readonly unknown[]).includes(role)) throw new BadRequest(400, `ruolo non valido: ${ROLES.join(", ")}`);
    if (models.some((m) => m.id === id)) out[id] = role as Role;
  }
  return out;
}

/** Controlla e normalizza la richiesta di un nuovo dibattito: ogni problema è un 400, mai un 500. */
function parseDebateRequest(body: Record<string, unknown>): DebateRequest {
  const models = parseModels(body);
  const question = parseQuestion(body);
  const rounds = parseRounds(body);
  const claudeModel = parseClaudeModel(body);
  const judge = parseJudge(body.judge, "giudice");

  let parentContext: DebateRequest["parentContext"];
  if (body.parentId !== undefined && body.parentId !== null) {
    const pid = body.parentId;
    const parent = typeof pid === "number" && Number.isInteger(pid) ? getDebate(pid) : undefined;
    if (!parent) throw new BadRequest(400, "dibattito precedente non trovato");
    if (parent.status !== "done" || !parent.verdict) throw new BadRequest(400, "il dibattito precedente non è concluso");
    // Solo domanda e verdetto: gli allegati della discussione madre non passano all'approfondimento.
    parentContext = { id: parent.id, question: parent.question, verdict: parent.verdict };
  }

  const webSearch = parseWebSearch(body);
  const attachments = parseAttachments(body.attachments);
  const roles = parseRoles(body.roles, models);
  return { question, models, rounds, judge, claudeModel, parentContext, webSearch, roles, attachments };
}

type FollowupRequest =
  | { mode: "quick"; question: string; responder: ModelDef; claudeModel: string; webSearch: boolean; attachments: Attachment[] }
  | {
      mode: "council"; question: string; models: ModelDef[]; rounds: Rounds; judge: ModelDef; claudeModel: string; webSearch: boolean; attachments: Attachment[];
      /** undefined = non passati: si riusano quelli della discussione. */
      roles?: Record<string, Role>;
    };

/** Domanda di seguito: stessi limiti di POST /api/debates. In modo "quick" models/rounds/judge/roles si ignorano. */
function parseFollowupRequest(body: Record<string, unknown>): FollowupRequest {
  const mode = body.mode ?? "quick";
  if (mode !== "quick" && mode !== "council") throw new BadRequest(400, "mode deve essere quick o council");
  const question = parseQuestion(body);
  const claudeModel = parseClaudeModel(body);
  const webSearch = parseWebSearch(body);
  const attachments = parseAttachments(body.attachments);
  if (mode === "quick") return { mode, question, responder: parseJudge(body.responder, "risponditore"), claudeModel, webSearch, attachments };
  const models = parseModels(body);
  const roles = body.roles === undefined || body.roles === null ? undefined : parseRoles(body.roles, models);
  return { mode, question, models, rounds: parseRounds(body), judge: parseJudge(body.judge, "giudice"), claudeModel, webSearch, attachments, roles };
}

async function handle(req: IncomingMessage, res: ServerResponse) {
  // Accetta solo richieste dirette a localhost (protezione da DNS rebinding).
  const host = (req.headers.host ?? "").split(":")[0];
  if (host !== "localhost" && host !== "127.0.0.1") return json(res, 403, { error: "host non consentito" });
  // Solo l'app che ha avviato il motore: non altri processi locali né pagine web.
  if (!authorized(req)) return json(res, 401, { error: "non autorizzato", error_code: "unauthorized" });

  const url = new URL(req.url ?? "/", `http://${req.headers.host}`);
  const path = url.pathname;
  const idMatch = path.match(/^\/api\/debates\/(\d+)(\/events|\/cancel|\/followups)?$/);

  if (req.method === "GET" && path === "/api/models") {
    const researcher = findResearcher();
    const medians = medianMsByModel();
    return json(res, 200, {
      judge: config.judge.label,
      native: process.env.COUNCIL_PARENT === "app",
      checking: isChecking(),
      claudeModels: CLAUDE_MODELS,
      defaults: { rounds: DEFAULT_ROUNDS, judge: DEFAULT_JUDGE, claudeModel: config.judge.model },
      models: config.models.map((m) => ({
        id: m.id, label: m.label, default: !!m.default, available: isAvailable(m),
        provider: m.provider ?? "abbonamento", model: m.model, health: getHealth(m.id), avgMs: medians.get(m.id) ?? null,
        // `kind` (additivo): "openai" o la CLI in abbonamento ("claude-cli", "codex-cli", "copilot-cli").
        kind: m.kind,
      })),
      // Tempi tipici (mediana degli ultimi 20 riusciti): null se non ci sono dati.
      judgeAvgMs: medians.get(JUDGE_KEY) ?? null,
      // `viaWithoutClaude` (additivo): chi cerca quando Claude non è né voce né giudice (null = nessuno).
      webSearch: { available: researcher !== null, via: researcher?.via ?? null, viaWithoutClaude: findResearcher({ models: [] })?.via ?? null },
    });
  }

  // ---- Impostazioni: provider, catalogo, prova, selezione ----
  const isJsonPost = () => String(req.headers["content-type"]).startsWith("application/json");

  // CLI in abbonamento (additivo): quali sono installate, per proporre le voci Codex e Copilot. `auth` (additivo):
  // "ok" / "missing" dall'esito delle ultime chiamate di questo motore, "unknown" se non ce ne sono state. `path`
  // (additivo): percorso trovato del binario, o null; l'app lo mette nel PATH del Terminale per il comando di accesso.
  if (req.method === "GET" && path === "/api/cli") {
    return json(res, 200, { clis: cliCatalog().map((c) => ({ ...c, path: findCli(c.bin) ?? null, auth: cliAuthState(c.kind) })) });
  }

  if (req.method === "GET" && path === "/api/providers") {
    return json(res, 200, Object.entries(config.providers).map(([id, p]) => ({
      id, name: p.name ?? id, hasKey: Boolean(process.env[p.keyEnv]?.trim()),
    })));
  }

  const catMatch = path.match(/^\/api\/catalog\/([a-z0-9-]+)$/);
  if (req.method === "GET" && catMatch) {
    try {
      return json(res, 200, await listCatalog(catMatch[1], url.searchParams.has("fresh")));
    } catch (e) {
      return json(res, 502, { error: redact((e as Error).message) });
    }
  }

  if (req.method === "POST" && path === "/api/probe") {
    if (!isJsonPost()) return json(res, 415, { error: "serve JSON" });
    const b = await readObject(req);
    if (typeof b.provider !== "string" || typeof b.model !== "string" || !b.provider || !b.model) return json(res, 400, { error: "provider e model obbligatori" });
    return json(res, 200, await probe(b.provider, b.model));
  }

  // Con un riavvio rimandato ("Applica al termine") vale la selezione salvata, non quella ancora attiva: riaprendo le
  // Impostazioni si vede l'ultima scelta. Campo additivo `pending: true` solo in quel caso.
  if (req.method === "GET" && path === "/api/selection") {
    const p = pendingSelection();
    return json(res, 200, p ? { ...p, pending: true } : selection);
  }

  if (req.method === "PUT" && path === "/api/selection") {
    if (!isJsonPost()) return json(res, 415, { error: "serve JSON" });
    // JSON non valido o troppo grande: 400/413 dal gestore generale (BadRequest).
    const body = await readBody(req);
    let s: ReturnType<typeof validateSelection>;
    try { s = validateSelection(body); } catch (e) { return json(res, 400, { error: (e as Error).message }); }
    try {
      // Salvata su disco: diventa attiva al riavvio del motore (l'app lo fa subito dopo, o al termine dei
      // dibattiti in corso). Fino ad allora il controllo dei modelli non la sovrascrive (saveReplacement).
      saveSelection(s);
    } catch (e) {
      // Disco pieno, permessi: è un errore del motore, non della richiesta.
      logError("salvataggio della selezione")(e);
      return json(res, 500, { error: redact(`selezione non salvata: ${(e as Error).message}`), error_code: "selection_not_saved", error_args: [redact((e as Error).message)] });
    }
    return json(res, 200, { ok: true });
  }

  if (req.method === "POST" && path === "/api/health") {
    if (!isJsonPost()) return json(res, 415, { error: "serve JSON" });
    runHealthCheck(true).catch(logError("controllo dei modelli")); // richiesta esplicita: riprova davvero i modelli
    return json(res, 202, { ok: true });
  }

  if (req.method === "GET" && path === "/api/debates") {
    // `limit`/`offset` additivi (Spotlight legge la cronologia intera a pagine); senza, le solite 50.
    const page = parseListQuery(url.searchParams);
    if ("error" in page) return json(res, 400, page);
    return json(res, 200, listDebates(page.limit, url.searchParams.get("q") ?? undefined, page.offset));
  }

  if (req.method === "POST" && path === "/api/debates") {
    // Solo JSON: impedisce a pagine esterne di avviare dibattiti con un semplice form.
    if (!isJsonPost()) return json(res, 415, { error: "serve JSON" });
    const d = parseDebateRequest(await readObject(req));
    const id = createDebate(
      d.question, d.models.map((m) => m.id),
      { rounds: d.rounds, judge: d.judge.id, claudeModel: d.claudeModel, ...(d.webSearch ? { webSearch: true } : {}) },
      d.parentContext?.id ?? null,
    );
    if (d.attachments.length) {
      try { saveAttachments(id, d.attachments); }
      catch (e) { // niente discussione orfana "in corso"
        try { finishDebate(id, "failed", null); } catch (err) { logError(`chiusura ${id}`)(err); }
        throw e;
      }
    }
    const opts = {
      rounds: d.rounds, judge: d.judge, claudeModel: d.claudeModel, parentContext: d.parentContext,
      webSearch: d.webSearch, roles: d.roles, attachments: d.attachments,
    };
    track(id, 0, (r) => runDebate(id, d.question, d.models, opts, (e) => send(r, e), r.controller.signal));
    return json(res, 201, { id });
  }

  if (idMatch) {
    const id = Number(idMatch[1]);
    const sub = idMatch[2];

    if (req.method === "GET" && sub === "/events") {
      const r = running.get(id);
      if (!r) return json(res, 404, { error: "dibattito non in corso", error_code: "debate_not_running" });
      res.writeHead(200, { "Content-Type": "text/event-stream", "Cache-Control": "no-store", Connection: "keep-alive" });
      for (const e of r.events) res.write(`data: ${JSON.stringify(e)}\n\n`);
      // Messaggi a metà: tutto il testo arrivato finora in un solo pezzo (`reset`), poi i pezzi nuovi.
      for (const e of r.partials.values()) res.write(`data: ${JSON.stringify(e)}\n\n`);
      if (r.finished || r.events.some((e) => e.type === "done")) return res.end();
      r.clients.add(res);
      // Commento SSE periodico: durante un giudice lento il flusso non resta muto per minuti.
      const ping = setInterval(() => { if (!res.writableEnded) res.write(": ping\n\n"); }, SSE_PING_MS);
      res.on("close", () => clearInterval(ping));
      req.on("close", () => { clearInterval(ping); r.clients.delete(res); });
      return;
    }

    if (req.method === "POST" && sub === "/followups") {
      if (!isJsonPost()) return json(res, 415, { error: "serve JSON" });
      const body = await readObject(req);
      // Da qui a startTurn nessun await: due richieste insieme non aprono due turni.
      const debate = getDebate(id);
      if (!debate) return json(res, 404, { error: "non trovato", error_code: "not_found" });
      const live = running.get(id);
      if (debate.status === "running" || (live && !live.finished)) return json(res, 409, { error: "la discussione è ancora in corso", error_code: "debate_busy" });
      const f = parseFollowupRequest(body);
      if (!hasTurnZeroContent(id)) throw new BadRequest(400, "il dibattito originale non ha né un verdetto né una risposta");

      const turn = nextTurn(id);
      // Prima di segnare la discussione in corso: un errore qui non la lascia bloccata su "running".
      const conversation = buildConversation(id, debate.question, turn);
      // Ruoli non passati: quelli dell'ultimo dibattito della discussione, solo per chi partecipa ancora.
      const roles = f.mode === "council" && !f.roles
        ? Object.fromEntries(Object.entries(discussionRoles(id)).filter(([mid]) => f.models.some((m) => m.id === mid)))
        : undefined;
      startTurn(id);
      const save = (model_id: string, phase: string, content: string) => saveMessage(id, { model_id, phase, content, error: null, ms: null, turn });
      try {
        save("_user", "followup", f.question);
        save("_meta", "turn", JSON.stringify(f.mode === "quick"
          ? { mode: f.mode, rounds: 0, judge: f.responder.id, webSearch: f.webSearch }
          : { mode: f.mode, rounds: f.rounds, judge: f.judge.id, webSearch: f.webSearch }));
        if (f.attachments.length) saveAttachments(id, f.attachments, turn);
      } catch (e) {
        // Scrittura fallita (disco pieno, DB occupato): senza questo la discussione resterebbe "in corso" per sempre (409).
        try { finishTurn(id, "failed"); } catch (err) { logError(`chiusura ${id}`)(err); }
        throw e;
      }
      track(id, turn, (r) => {
        const emit = (e: DebateEvent) => send(r, e);
        emit({ type: "turn", turn, question: f.question, mode: f.mode });
        if (f.mode === "quick") {
          if (f.attachments.length) {
            const meta = f.attachments.map((a) => ({ name: a.name, kind: a.kind, chars: a.text.length }));
            save("_attachments", "start", JSON.stringify(meta));
          }
          // Riserve dopo Claude: i partecipanti del dibattito originale ancora disponibili.
          const fallbacks = debate.models.map(findModel).filter((m): m is ModelDef => !!m && isAvailable(m));
          return runQuickAnswer(id, turn, f.question, {
            responder: f.responder, claudeModel: f.claudeModel, fallbacks, webSearch: f.webSearch,
            attachments: f.attachments, conversation,
          }, emit, r.controller.signal);
        }
        return runDebate(id, f.question, f.models, {
          rounds: f.rounds, judge: f.judge, claudeModel: f.claudeModel, webSearch: f.webSearch,
          roles: f.roles ?? roles, attachments: f.attachments, turn, conversation,
        }, emit, r.controller.signal);
      });
      return json(res, 201, { turn });
    }

    if (req.method === "POST" && sub === "/cancel") {
      // Solo JSON: una pagina esterna non può annullare un dibattito con un semplice form.
      if (!isJsonPost()) return json(res, 415, { error: "serve JSON" });
      running.get(id)?.controller.abort();
      return json(res, 200, { ok: true });
    }

    if (req.method === "GET" && !sub) {
      const d = getDebate(id);
      return d ? json(res, 200, { ...d, messages: withJudgeUsed(d.messages), live: running.has(id) && d.status === "running" }) : json(res, 404, { error: "non trovato", error_code: "not_found" });
    }

    // Rinomina dalla cronologia: `{title}` → `{ok, title}`. Non cambia `updated_at` (la cronologia non si riordina)
    // e segna il titolo come scelto dall'utente: il verdetto non lo sostituisce più.
    if (req.method === "PATCH" && !sub) {
      if (!isJsonPost()) return json(res, 415, { error: "serve JSON" });
      const b = await readObject(req);
      // Fissa in alto: `{pinned: bool}` → `{ok, pinned}` (additivo; senza `title` non tocca il titolo).
      if ("pinned" in b) {
        if (typeof b.pinned !== "boolean") return json(res, 400, { error: "pinned deve essere vero o falso", error_code: "pinned_invalid" });
        if (!pinDebate(id, b.pinned)) return json(res, 404, { error: "non trovato", error_code: "not_found" });
        return json(res, 200, { ok: true, pinned: b.pinned });
      }
      if (typeof b.title !== "string") return json(res, 400, { error: "titolo mancante", error_code: "title_missing" });
      const title = b.title.trim();
      if (!title) return json(res, 400, { error: "titolo vuoto", error_code: "title_empty" });
      if (title.length > MAX_TITLE) return json(res, 400, { error: `titolo troppo lungo (max ${MAX_TITLE} caratteri)`, error_code: "title_too_long", error_args: [String(MAX_TITLE)] });
      if (/[\r\n\v\f\u0085\u2028\u2029]/.test(title)) return json(res, 400, { error: "il titolo non può andare a capo", error_code: "title_multiline" });
      if (!renameDebate(id, title)) return json(res, 404, { error: "non trovato", error_code: "not_found" });
      return json(res, 200, { ok: true, title });
    }

    if (req.method === "DELETE" && !sub) {
      if (running.has(id)) running.get(id)!.controller.abort();
      deleteDebate(id);
      return json(res, 200, { ok: true });
    }
  }

  json(res, 404, { error: "non trovato", error_code: "not_found" });
}

createServer((req, res) => {
  handle(req, res).catch((e) => {
    if (!res.headersSent) json(res, e instanceof BadRequest ? e.status : 500, { error: redact((e as Error).message) });
    else res.end();
  });
}).listen(PORT, "127.0.0.1", function (this: import("node:net").Server) {
  const addr = this.address();
  const port = typeof addr === "object" && addr ? addr.port : PORT;
  const on = config.models.filter(isAvailable).map((m) => m.label);
  // Riga letta dall'app Mac per sapere su quale porta collegarsi (PORT=0 = porta libera a caso).
  console.log(`COUNCIL_PORT=${port}`);
  console.log(`Motore Krites pronto su http://localhost:${port} (solo API${engineToken ? ", con token" : ", senza token: solo sviluppo"})`);
  console.log(`Modelli disponibili (${on.length}): ${on.join(", ")}`);
  // Controllo all'avvio in background: l'interfaccia mostra lo stato man mano.
  runHealthCheck().then(() => {
    for (const m of config.models) {
      const h = getHealth(m.id);
      console.log(`  ${m.label}: ${h.status}${h.note ? ` — ${h.note}` : ""}`);
    }
  }).catch(logError("controllo dei modelli"));
});

/** Chiusura ordinata: ferma i dibattiti e i processi `claude` ancora in corso, poi esce. */
function shutdown() {
  for (const r of running.values()) r.controller.abort();
  killCliChildren();
  process.exit(0);
}
process.on("SIGTERM", shutdown);
process.on("SIGINT", shutdown);

// Avviato dall'app Mac: se l'app si chiude (anche per crash) lo stdin si chiude e il server termina.
if (process.env.COUNCIL_PARENT === "app") {
  process.stdin.resume();
  process.stdin.on("end", shutdown);
}
