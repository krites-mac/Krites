// Base comune degli adapter che usano una CLI in abbonamento (Claude Code, Codex, GitHub Copilot):
// avvio del processo in una cartella vuota, ambiente ripulito dalle chiavi, ricerca del binario, lettura
// dell'output (anche riga per riga), annullamento, tempo massimo totale e senza output, chiusura col motore.
import { spawn, type ChildProcess } from "node:child_process";
import { mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { appKeyNames } from "../bootstrap.ts";
import { config } from "../config.ts";
import { CLI_NOT_LOGGED_IN, CodedError } from "../errors.ts";
import { redact } from "../redact.ts";
export { findCli } from "./cli-find.ts";

/** Cartella vuota come cwd: la CLI non vede file di progetto (e le sandbox in sola lettura non hanno nulla da leggere). */
export const SANDBOX_DIR = mkdtempSync(join(tmpdir(), "krites-"));

/** Processi CLI in corso: alla chiusura del motore vanno fermati, o continuano a consumare l'abbonamento. */
/** Dopo SIGTERM, tempo concesso alla CLI per chiudersi prima di SIGKILL. */
export const KILL_GRACE_MS = 5_000;
const children = new Set<ChildProcess>();
export function killCliChildren(): void {
  for (const c of children) c.kill("SIGTERM");
}

/**
 * Ambiente per una CLI esterna: niente chiavi degli altri provider (da .env, dall'app o col nome scelto in
 * models.json), niente altri segreti (`*_KEY`, `*_TOKEN`) né variabili del motore (`COUNCIL_*`). `drop`: variabili
 * tolte sempre (es. la chiave API che la CLI userebbe al posto dell'abbonamento); `keep`: credenziali della CLI
 * stessa, che toglierle la romperebbe. Restano le variabili normali (PATH, HOME…).
 */
export function cliEnv(opts: { drop?: string[]; keep?: (name: string) => boolean } = {}): NodeJS.ProcessEnv {
  const env = { ...process.env };
  for (const k of opts.drop ?? []) delete env[k];
  const providerKeys = new Set(Object.values(config.providers).map((p) => p.keyEnv));
  for (const k of Object.keys(env)) {
    if (opts.keep?.(k)) continue;
    if (/_KEY$|_TOKEN$/.test(k) || k.startsWith("COUNCIL_") || appKeyNames.includes(k) || providerKeys.has(k)) delete env[k];
  }
  return env;
}

/** Prompt unico per le CLI senza un'opzione per il prompt di sistema: istruzioni, poi la richiesta. */
export function cliPrompt(system: string, user: string): string {
  return `${system}\n\nRispondi solo con il testo della risposta: non usare strumenti, comandi né file.\n\n---\n\n${user}`;
}

export interface CliSpec {
  /** Nome o percorso del binario. */
  bin: string;
  args: string[];
  env: NodeJS.ProcessEnv;
  /** Testo scritto sullo stdin, che poi viene chiuso. */
  stdin: string;
  /** Tempo massimo totale. */
  timeoutMs: number;
  /** Tempo massimo senza output su stdout (dall'avvio e tra due pezzi); undefined = nessuno. */
  idleMs?: number;
  /** Attesa dopo SIGTERM prima di SIGKILL (predefinita KILL_GRACE_MS). */
  killGraceMs?: number;
  signal?: AbortSignal;
  /** Stdout riga per riga (l'ultima anche senza a capo, alla chiusura); senza, stdout si accumula in `out`. */
  onLine?: (line: string) => void;
  /** Ogni pezzo di stdout (con `out` che si accumula), per mostrare il testo in diretta. */
  onChunk?: (chunk: string) => void;
  /** Errore da dare se il processo non parte (binario mancante, permessi). */
  unavailable: (e: Error) => Error;
}

export interface CliRun {
  code: number | null;
  /** Stdout intero (vuoto con `onLine`). */
  out: string;
  err: string;
  /** Con `onLine`: l'ultimo pezzo di riga, senza a capo finale. */
  rest: string;
  timedOut: boolean;
  stalled: boolean;
}

/**
 * Avvia la CLI e attende che si chiuda. Rifiuta solo se il segnale era già annullato (la CLI non parte e
 * l'abbonamento non si consuma) o se il processo non si avvia; tempo scaduto, silenzio e annullamento a metà
 * fermano il processo con SIGTERM e li riporta l'esito, che l'adapter interpreta.
 */
export function runCli(spec: CliSpec): Promise<CliRun> {
  return new Promise((resolve, reject) => {
    const { signal } = spec;
    if (signal?.aborted) return reject(signal.reason ?? Object.assign(new Error("annullato"), { name: "AbortError" }));
    // Binario trovato in una cartella di riserva (nvm, Volta…): spesso è uno script `#!/usr/bin/env node`, che
    // senza la sua cartella nel PATH non trova `node` (exit 127 invece di una risposta).
    const env = spec.bin.includes("/") ? { ...spec.env, PATH: [dirname(spec.bin), spec.env.PATH].filter(Boolean).join(":") } : spec.env;
    const child = spawn(spec.bin, spec.args, { cwd: SANDBOX_DIR, env, stdio: ["pipe", "pipe", "pipe"] });
    // SIGTERM, poi SIGKILL se il processo non si chiude (un wrapper che non inoltra il segnale lascerebbe la voce appesa).
    let killTimer: ReturnType<typeof setTimeout> | undefined;
    const stop = () => {
      child.kill("SIGTERM");
      killTimer ??= setTimeout(() => child.kill("SIGKILL"), spec.killGraceMs ?? KILL_GRACE_MS);
    };
    let out = "";
    let err = "";
    let pending = "";
    let timedOut = false;
    let stalled = false;
    let idleTimer: ReturnType<typeof setTimeout> | undefined;
    const touch = () => {
      if (spec.idleMs === undefined) return;
      clearTimeout(idleTimer);
      idleTimer = setTimeout(() => { stalled = true; stop(); }, spec.idleMs);
    };
    // Testo e non Buffer: un carattere accentato a cavallo di due pezzi non diventa "�".
    child.stdout.setEncoding("utf8");
    child.stderr.setEncoding("utf8");
    children.add(child);
    const timer = setTimeout(() => { timedOut = true; stop(); }, spec.timeoutMs);
    const onAbort = () => stop();
    signal?.addEventListener("abort", onAbort, { once: true });
    touch();

    child.stdout.on("data", (d: string) => {
      touch();
      if (!spec.onLine) { out += d; spec.onChunk?.(d); return; }
      pending += d;
      let nl: number;
      while ((nl = pending.indexOf("\n")) >= 0) { spec.onLine(pending.slice(0, nl)); pending = pending.slice(nl + 1); }
    });
    child.stderr.on("data", (d: string) => (err += d));
    child.on("error", (e) => {
      clearTimeout(timer);
      clearTimeout(idleTimer);
      children.delete(child);
      reject(spec.unavailable(e));
    });
    child.on("close", (code) => {
      clearTimeout(timer);
      clearTimeout(idleTimer);
      clearTimeout(killTimer);
      children.delete(child);
      signal?.removeEventListener("abort", onAbort);
      spec.onLine?.(pending);
      resolve({ code, out, err, rest: pending, timedOut, stalled });
    });
    // Se la CLI esce prima di leggere tutto il prompt (annullamento, timeout, errore d'avvio)
    // la scrittura dà EPIPE: l'esito si gestisce già in "close", qui va solo evitato il crash.
    child.stdin.on("error", () => {});
    child.stdin.end(spec.stdin);
  });
}

/**
 * Stato dell'accesso di ogni CLI, ricavato dall'esito delle chiamate fatte da questo motore (in memoria): "ok" dopo
 * una risposta riuscita, "missing" dopo un errore `cli_auth`. Senza chiamate resta sconosciuto: per saperlo prima
 * bisognerebbe leggere il Portachiavi o i file di credenziali delle CLI, e il motore non lo fa.
 */
export type CliAuth = "ok" | "missing" | "unknown";
const authSeen = new Map<string, Exclude<CliAuth, "unknown">>();
export function noteCliAuth(kind: string, outcome: "ok" | Error): void {
  if (outcome === "ok") authSeen.set(kind, "ok");
  else if ((outcome as { code?: string }).code === "cli_auth") authSeen.set(kind, "missing");
}
export function cliAuthState(kind: string): CliAuth {
  return authSeen.get(kind) ?? "unknown";
}

/** Errore d'avvio comune: la CLI non è installata o non si avvia. */
export const cliUnavailable = (label: string, bin: string) => (e: Error) =>
  new CodedError("cli_unavailable", `${label}: ${bin} non avviabile: ${e.message}`);

/**
 * Errore di una CLI con codice: accesso non fatto → `cli_auth`; il resto (quota, limite, rete) lo classifica
 * `errorCode` dal testo. Il testo è mascherato e corto, con il nome della CLI davanti.
 */
export function cliError(label: string, message: string): Error {
  const text = `${label}: ${redact(message.trim()).slice(0, 300) || "nessun output"}`;
  if (CLI_NOT_LOGGED_IN.test(message)) return new CodedError("cli_auth", text);
  // Le opzioni di indurimento esistono solo dalle versioni provate (Codex 0.179, Copilot 1.0.129): una CLI più vecchia
  // rifiuta l'opzione o la chiave -c e non parte. Senza questo l'errore resterebbe generico, senza la causa.
  if (CLI_OUTDATED.test(message)) return new CodedError("cli_unavailable", `${label}: versione non supportata, aggiornala (${text.slice(label.length + 2)})`);
  return new Error(text);
}

/** Testi di clap (Codex), commander (Copilot) e del caricamento della configurazione per un'opzione sconosciuta. */
export const CLI_OUTDATED = /unexpected argument|unknown (option|argument|flag)|unrecognized (option|argument)|unknown (configuration|config) (key|field|override)|unknown feature|unknown variant/i;

/** Esito non riuscito comune (tempo scaduto o annullamento), già col nome della CLI; undefined se il run va letto. */
export function cliStopped(label: string, run: CliRun, spec: Pick<CliSpec, "timeoutMs" | "signal">): Error | undefined {
  if (run.timedOut) return Object.assign(new Error(`${label}: nessuna risposta entro ${Math.round(spec.timeoutMs / 1000)} s`), { name: "TimeoutError" });
  if (spec.signal?.aborted) return spec.signal.reason instanceof Error ? spec.signal.reason : Object.assign(new Error("annullato"), { name: "AbortError" });
  return undefined;
}
