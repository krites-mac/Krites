import type { ChatRequest, ChatResult, SearchStep } from "./types.ts";
import { redact } from "../redact.ts";
import { CodedError, isClaudeCreditsMessage } from "../errors.ts";
import { cliEnv, findCli, killCliChildren, noteCliAuth, runCli } from "./cli-base.ts";
import { CLI_BINS } from "./cli-find.ts";

/** Avviso in fondo a una risposta tagliata dal limite di token (lo stesso dell'adapter OpenAI-compat). */
const TRUNCATION_NOTE = "\n\n[…risposta troncata dal limite di lunghezza]";

/**
 * Errore di Claude: se chiede un credito o un piano separato per l'uso programmatico (`claude -p`) ha un codice
 * suo, così l'app non lo confonde con un errore generico del provider né con il limite di utilizzo di Pro.
 */
const claudeError = (message: string): Error =>
  isClaudeCreditsMessage(message) ? new CodedError("claude_credits", message) : new Error(message);

/** Streaming: tempo massimo senza alcuna riga dalla CLI (vedi STREAM_IDLE_MS in openai-compat.ts). */
const STREAM_IDLE_MS = 20_000;

const TIMEOUT_MS = 240_000;
/** Unici strumenti concessi per la ricerca sul web (inclusi nell'abbonamento). */
const WEB_TOOLS = "WebSearch,WebFetch";
/** Immagini che Claude riceve al massimo (tante quante gli allegati ammessi dal motore). */
const MAX_IMAGES = 5;
/** Aggiunta al testo quando le immagini vere sono unite al messaggio. */
const IMAGES_NOTE = "\n\nLe immagini allegate sono unite a questo messaggio.";

/** Immagini da mandare a Claude (JPEG base64 non vuoti, al massimo `MAX_IMAGES`). */
export function claudeImages(images?: string[]): string[] {
  return (images ?? []).filter((b) => typeof b === "string" && b.length > 0).slice(0, MAX_IMAGES);
}

/** Messaggio utente per `--input-format stream-json`: blocchi `image` base64 (formato dell'API Messages), poi il testo. */
export function claudeStdinMessage(user: string, images: string[], total: number): string {
  const note = images.length < total
    ? `${IMAGES_NOTE} Per limiti ne ricevi solo ${images.length} su ${total}: delle altre hai solo il testo estratto.`
    : IMAGES_NOTE;
  return JSON.stringify({
    type: "user",
    message: {
      role: "user",
      content: [
        ...images.map((data) => ({ type: "image", source: { type: "base64", media_type: "image/jpeg", data } })),
        { type: "text", text: user + note },
      ],
    },
  }) + "\n";
}

/** Ferma i processi delle CLI in corso (Claude compresa): alla chiusura del motore, o consumano l'abbonamento. */
export const killClaudeChildren = killCliChildren;

/** Chiamata a uno strumento di ricerca (blocco `tool_use` di un messaggio dell'assistente). */
function stepFromToolUse(block: any): SearchStep | undefined {
  if (block?.type !== "tool_use" || typeof block.id !== "string") return undefined;
  const { query, url } = block.input ?? {};
  if (block.name === "WebSearch" && typeof query === "string") return { id: block.id, kind: "search", query };
  if (block.name === "WebFetch" && typeof url === "string") return { id: block.id, kind: "fetch", url };
  return undefined;
}

/** Esito di uno strumento (`tool_result`): per le ricerche, le pagine trovate dalla riga "Links: [{title, url}]". */
function stepFromResult(block: any, steps: Map<string, SearchStep>): SearchStep | undefined {
  const step = block?.type === "tool_result" ? steps.get(block.tool_use_id) : undefined;
  if (!step) return undefined;
  if (block.is_error) return { ...step, failed: true };
  if (step.kind !== "search") return undefined;
  const text = typeof block.content === "string" ? block.content
    : Array.isArray(block.content) ? block.content.map((c: any) => c?.text ?? "").join("\n") : "";
  try {
    const links = JSON.parse(text.match(/^Links: (\[.*\])\s*$/m)?.[1] ?? "null");
    if (!Array.isArray(links)) return undefined;
    return { ...step, results: links.filter((l) => typeof l?.url === "string").map((l) => ({ title: l.title, url: l.url })) };
  } catch {
    return undefined; // formato diverso: il passo resta senza l'elenco dei risultati
  }
}

/**
 * Chiama Claude Code in modalità non interattiva usando l'abbonamento Pro.
 * Nessun tool, nessun MCP, nessuna impostazione utente: solo testo. Con `webSearch` può usare
 * solo gli strumenti di ricerca e lettura di pagine web (niente file, niente comandi).
 */
export async function chatClaude(model: string, req: ChatRequest): Promise<ChatResult> {
  const images = claudeImages(req.images);
  if (!images.length) return runClaude(model, { ...req, images: undefined });
  try {
    return await runClaude(model, { ...req, images }, req.images?.length ?? images.length);
  } catch (e) {
    // La CLI rifiuta le immagini (formato, dimensione): una volta sola si riprova col solo testo, invece di far fallire la voce.
    const m = (e as Error).message ?? "";
    if (req.signal?.aborted || e instanceof CodedError || ["AbortError", "TimeoutError", "StallError"].includes((e as Error).name)
      || !/image|immagin|media[_ ]type|base64|too large/i.test(m)) throw e;
    console.error("[immagini] Claude ha rifiutato le immagini: riprovo con il solo testo");
    return runClaude(model, { ...req, images: undefined });
  }
}

async function runClaude(model: string, req: ChatRequest, totalImages = 0): Promise<ChatResult> {
  const started = Date.now();
  // Se fosse impostata una API key, Claude Code la userebbe al posto dell'abbonamento. Le altre chiavi e i
  // segreti li toglie `cliEnv`; restano le credenziali di Claude Code stesso (abbonamento, gateway, Bedrock).
  const env = cliEnv({
    drop: ["ANTHROPIC_API_KEY"],
    keep: (k) => k.startsWith("CLAUDE_CODE_") || k.startsWith("AWS_") || k === "ANTHROPIC_AUTH_TOKEN",
  });

  // Streaming (`stream-json` con i pezzi del messaggio): eventi `stream_event` con i `content_block_delta`
  // dell'API, poi la riga finale `result`, che resta l'unica fonte del testo definitivo. Con la ricerca sul
  // web arrivano anche i messaggi con le chiamate agli strumenti (`tool_use`) e i loro esiti (`tool_result`).
  const streaming = !!(req.onText || req.onStep);
  // Con le immagini il prompt va sullo stdin come stream-json, che vuole anche l'uscita stream-json (--verbose).
  const withImages = !!req.images?.length;
  const parseStream = streaming || withImages;
  const args = [
    "-p",
    ...(withImages ? ["--input-format", "stream-json"] : []),
    ...(parseStream ? ["--output-format", "stream-json", "--verbose", ...(streaming ? ["--include-partial-messages"] : [])] : ["--output-format", "json"]),
    ...(req.webSearch
      ? ["--tools", WEB_TOOLS, "--allowedTools", WEB_TOOLS]
      : ["--tools", ""]),
    "--no-session-persistence",
    "--strict-mcp-config",
    "--setting-sources", "",
    "--system-prompt", req.system,
    "--model", model,
  ];

  // Streaming: testo del messaggio in corso, esito finale (riga `result`).
  let text = "";
  let shown = false;
  let final: { result?: string; is_error?: boolean; stop_reason?: unknown } | undefined;
  // Limite di token in uscita: `stop_reason: "max_tokens"` nel `message_delta` dell'API (streaming) o nella riga finale.
  let maxTokens = false;
  const idleMs = req.idleMs ?? STREAM_IDLE_MS;
  // Passi della ricerca in corso, per completarli quando arriva l'esito dello strumento.
  const steps = new Map<string, SearchStep>();
  const line = (l: string) => {
    if (!l.trim()) return;
    let j: any;
    try { j = JSON.parse(l); } catch { return; }
    // Riga finale; senza `type` è il formato `json` (una CLI che ignora lo streaming).
    if (j?.type === "result" || (j && j.type === undefined && "result" in j)) { final = j; return; }
    if (req.onStep && Array.isArray(j?.message?.content)) {
      for (const block of j.message.content) {
        const step = j.type === "assistant" ? stepFromToolUse(block) : j.type === "user" ? stepFromResult(block, steps) : undefined;
        if (step) { steps.set(step.id, step); req.onStep(step); }
      }
    }
    const ev = j?.type === "stream_event" ? j.event : undefined;
    // Un messaggio nuovo dell'assistente riparte da capo (succede solo con gli strumenti).
    if (ev?.type === "message_start") { maxTokens = false; if (text) { text = ""; req.onText?.("", model); } }
    if (ev?.type === "message_delta" && ev.delta?.stop_reason) maxTokens = ev.delta.stop_reason === "max_tokens";
    if (ev?.type === "content_block_delta" && ev.delta?.type === "text_delta" && typeof ev.delta.text === "string") {
      text += ev.delta.text;
      const vis = text.trimStart();
      if (vis && req.onText) { shown = true; req.onText(vis, model); }
    }
  };

  // Già annullato (dibattito fermato prima di arrivare qui): `claude` non parte, l'abbonamento non si consuma.
  const run = await runCli({
    // Lo stesso percorso che `/api/cli` e la disponibilità della voce trovano (anche nelle cartelle di riserva).
    bin: findCli(CLI_BINS["claude-cli"]) ?? CLI_BINS["claude-cli"], args, env,
    stdin: withImages ? claudeStdinMessage(req.user, req.images!, totalImages) : req.user,
    timeoutMs: TIMEOUT_MS,
    // Con gli strumenti la CLI tace a lungo tra una pagina e l'altra: vale solo il tempo massimo totale.
    idleMs: streaming && !req.webSearch ? idleMs : undefined,
    signal: req.signal,
    onLine: parseStream ? line : undefined,
    unavailable: (e) => new CodedError("claude_unavailable", `claude non avviabile: ${e.message}`),
  });
  const { code, out, err, rest } = run;
  const fail = (e: Error): never => { if (shown) req.onText?.("", model); throw e; };
  // Fermato da noi: l'output vuoto non è un errore di Claude ma un tempo scaduto.
  if (run.timedOut) return fail(Object.assign(new Error(`Claude: nessuna risposta entro ${TIMEOUT_MS / 1000} s`), { name: "TimeoutError" }));
  if (run.stalled && !req.signal?.aborted) return fail(new CodedError("timeout", `Claude: nessun testo da ${Math.round(idleMs / 1000)} s`, "StallError"));
  let j: { result?: string; is_error?: boolean; stop_reason?: unknown } | undefined;
  try {
    j = parseStream ? final : (JSON.parse(out) as { result?: string; is_error?: boolean; stop_reason?: unknown });
    // Flusso finito senza la riga `result`: se era già arrivato del testo, la risposta è interrotta.
    if (!j && text) return fail(new CodedError("interrupted", `Claude: risposta interrotta (exit ${code})`));
    if (!j) throw new Error("nessun esito");
  } catch (e) {
    if (e instanceof CodedError) throw e;
    return fail(claudeError(`Claude (exit ${code}): ${redact((err || out || rest).slice(0, 300)) || "nessun output"}`));
  }
  if (j.is_error || typeof j.result !== "string") {
    return fail(claudeError(`Claude: ${redact(String(j.result ?? "errore sconosciuto").slice(0, 300))}`));
  }
  const truncated = maxTokens || j.stop_reason === "max_tokens";
  noteCliAuth("claude-cli", "ok");
  return { text: j.result.trim() + (truncated ? TRUNCATION_NOTE : ""), ms: Date.now() - started, truncated };
}
