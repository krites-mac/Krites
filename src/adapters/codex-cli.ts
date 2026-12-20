// OpenAI Codex CLI con l'abbonamento ChatGPT (`codex exec`, verificato sui sorgenti di Codex CLI 0.179.0, dic 2026).
// Prompt sullo stdin (`-`), eventi JSONL su stdout (`--json`), niente sessione salvata né configurazione o regole
// dell'utente. Codex non manda il testo a pezzi: il messaggio arriva intero nell'evento `item.completed` di tipo
// `agent_message`.
//
// Indurimento: un'iniezione nel dossier di ricerca o in un allegato non deve far eseguire comandi né leggere file
// (`~/.ssh`, la cartella dati) da passare agli altri modelli. Per questo, con le override `-c` (vocabolario in
// codex-rs/utils/cli/src/legacy_fields.rs, una chiave sconosciuta fa fallire l'avvio invece di essere ignorata):
// - niente strumenti shell (`features.shell_tool`, `features.unified_exec`) né lettura di immagini dal disco;
// - profilo di permessi proprio al posto di `--sandbox read-only` (che lascia leggere tutto il disco): il file
//   system è leggibile solo per i percorsi di sistema `:minimal`, niente rete per i processi, approvazioni mai;
// - niente ricerca web, MCP, app/connettori ChatGPT, plugin, browser, computer use, sotto-agenti, hook, memoria.
import type { ChatRequest, ChatResult } from "./types.ts";
import { CodedError } from "../errors.ts";
import { cliEnv, cliError, cliPrompt, cliStopped, cliUnavailable, findCli, noteCliAuth, runCli } from "./cli-base.ts";

export const CODEX_BIN = "codex";
const LABEL = "Codex";
const TIMEOUT_MS = 240_000;

/** Nome del profilo di permessi definito con `-c` (non deve iniziare con `:`, riservato ai profili predefiniti). */
export const CODEX_PROFILE = "krites";
/** Funzioni di Codex spente: strumenti che eseguono, leggono, navigano o parlano con servizi esterni. */
export const CODEX_FEATURES_OFF = [
  "shell_tool", "unified_exec", "view_image", "apps", "plugins", "browser_use", "computer_use", "in_app_browser",
  "image_generation", "multi_agent", "multi_agent_v2", "code_mode", "hooks", "memories", "goals", "tool_suggest",
];

/** Override `-c` dell'indurimento (valori TOML). `--sandbox` non va passato: è incompatibile con `default_permissions`. */
export function codexOverrides(): string[] {
  return [
    `default_permissions="${CODEX_PROFILE}"`,
    `permissions.${CODEX_PROFILE}.filesystem={":minimal"="read"}`,
    `permissions.${CODEX_PROFILE}.network.enabled=false`,
    'approval_policy="never"',
    'web_search="disabled"',
    "mcp_servers={}",
    ...CODEX_FEATURES_OFF.map((f) => `features.${f}=false`),
  ];
}

/** Argomenti di `codex exec`: `model` "auto" lascia il modello predefinito della CLI. */
export function codexArgs(model: string): string[] {
  return [
    "exec", "--json", "--ephemeral", "--ignore-user-config", "--ignore-rules", "--skip-git-repo-check",
    ...codexOverrides().flatMap((o) => ["-c", o]),
    ...(model && model !== "auto" ? ["--model", model] : []),
    "-",
  ];
}

export async function chatCodex(model: string, req: ChatRequest): Promise<ChatResult> {
  const started = Date.now();
  // Con una chiave API nell'ambiente Codex fatturerebbe l'API invece di usare l'abbonamento.
  const env = cliEnv({ drop: ["OPENAI_API_KEY", "CODEX_API_KEY"] });
  let answer: string | undefined;
  let failure: string | undefined;
  let completed = false;
  let shown = false;
  const line = (l: string) => {
    if (!l.trim()) return;
    let j: any;
    try { j = JSON.parse(l); } catch { return; } // righe non JSON (avvisi): ignorate, gli errori sono su stderr
    if (j?.type === "item.completed" && j.item?.type === "agent_message" && typeof j.item.text === "string") {
      answer = j.item.text;
      const vis = answer!.trimStart();
      if (vis && req.onText) { shown = true; req.onText(vis, model); }
    } else if (j?.type === "turn.failed") {
      failure = String(j.error?.message ?? "turno non riuscito");
    } else if (j?.type === "error") {
      failure = String(j.message ?? "errore sconosciuto");
    } else if (j?.type === "turn.completed") {
      completed = true;
    }
  };
  const timeoutMs = req.timeoutMs ?? TIMEOUT_MS;
  const run = await runCli({
    bin: findCli(CODEX_BIN) ?? CODEX_BIN, args: codexArgs(model), env,
    stdin: cliPrompt(req.system, req.user), timeoutMs, signal: req.signal, onLine: line,
    unavailable: cliUnavailable(LABEL, CODEX_BIN),
  });
  const fail = (e: Error): never => { noteCliAuth("codex-cli", e); if (shown) req.onText?.("", model); throw e; };
  const stopped = cliStopped(LABEL, run, { timeoutMs, signal: req.signal });
  if (stopped) return fail(stopped);
  if (failure || (run.code !== 0 && !completed)) {
    // Testo già arrivato e poi un errore: la risposta è interrotta, non va presa per buona.
    if (answer && !failure) return fail(new CodedError("interrupted", `${LABEL}: risposta interrotta (exit ${run.code})`));
    return fail(cliError(LABEL, [failure, run.err, run.rest].filter(Boolean).join("\n")));
  }
  if (!answer?.trim()) return fail(new CodedError("empty", `${LABEL}: risposta vuota`));
  noteCliAuth("codex-cli", "ok");
  return { text: answer.trim(), ms: Date.now() - started };
}
