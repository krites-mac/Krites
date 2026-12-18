// GitHub Copilot CLI con l'abbonamento Copilot (`copilot -p`, documentato su Copilot CLI 1.0.129, dic 2026).
// Prompt come argomento (con `-p` lo stdin è ignorato), solo la risposta su stdout (`-s`), nessuna domanda
// all'utente, niente aggiornamento automatico né istruzioni personalizzate, strumenti che scrivono, eseguono
// comandi o aprono pagine negati. Il testo su stdout si mostra man mano che arriva.
import type { ChatRequest, ChatResult } from "./types.ts";
import { CodedError } from "../errors.ts";
import { cliEnv, cliError, cliPrompt, cliStopped, cliUnavailable, findCli, runCli } from "./cli-base.ts";

export const COPILOT_BIN = "copilot";
const LABEL = "Copilot";
const TIMEOUT_MS = 240_000;
/** Il prompt va sulla riga di comando: oltre questo (macOS ammette circa 1 MB con l'ambiente) si rifiuta prima. */
export const COPILOT_MAX_PROMPT = 200_000;
/** Strumenti negati (categorie della documentazione dei permessi): niente comandi, file scritti, web, memoria. */
const DENIED_TOOLS = ["shell", "write", "url", "memory"];

/** Sequenze ANSI (colori, cursore): nel testo della risposta non servono. */
const ANSI = /\x1b\[[0-9;?]*[A-Za-z]/g;

export function copilotArgs(model: string, prompt: string): string[] {
  return [
    "-p", prompt, "-s", "--no-ask-user", "--no-auto-update", "--no-custom-instructions",
    ...DENIED_TOOLS.flatMap((t) => ["--deny-tool", t]),
    ...(model && model !== "auto" ? ["--model", model] : []),
  ];
}

export async function chatCopilot(model: string, req: ChatRequest): Promise<ChatResult> {
  const started = Date.now();
  const prompt = cliPrompt(req.system, req.user);
  if (prompt.length > COPILOT_MAX_PROMPT) throw new CodedError("too_long", `${LABEL}: richiesta troppo lunga per la riga di comando (${prompt.length} caratteri)`);
  // Token generici di GitHub (precedenza sull'accesso salvato, ambito più largo): via. Resta quello dedicato.
  const env = cliEnv({
    drop: ["GH_TOKEN", "GITHUB_TOKEN", "COPILOT_ALLOW_ALL", "COPILOT_MODEL"],
    keep: (k) => k === "COPILOT_GITHUB_TOKEN",
  });
  env.COPILOT_AUTO_UPDATE = "false";
  let text = "";
  let shown = false;
  const timeoutMs = req.timeoutMs ?? TIMEOUT_MS;
  const run = await runCli({
    bin: findCli(COPILOT_BIN) ?? COPILOT_BIN, args: copilotArgs(model, prompt), env, stdin: "",
    timeoutMs, signal: req.signal,
    onChunk: (d) => {
      text += d;
      const vis = text.replace(ANSI, "").trimStart();
      if (vis && req.onText) { shown = true; req.onText(vis, model); }
    },
    unavailable: cliUnavailable(LABEL, COPILOT_BIN),
  });
  const fail = (e: Error): never => { if (shown) req.onText?.("", model); throw e; };
  const stopped = cliStopped(LABEL, run, { timeoutMs, signal: req.signal });
  if (stopped) return fail(stopped);
  const out = run.out.replace(ANSI, "").trim();
  if (run.code !== 0) {
    if (out && !run.err.trim()) return fail(new CodedError("interrupted", `${LABEL}: risposta interrotta (exit ${run.code})`));
    return fail(cliError(LABEL, run.err || out));
  }
  if (!out) return fail(new CodedError("empty", `${LABEL}: risposta vuota`));
  return { text: out, ms: Date.now() - started };
}
