// Adapter Codex CLI e GitHub Copilot CLI (base comune in cli-base.ts) con CLI finte nel PATH, mai quelle vere:
// risposta in streaming, ambiente ripulito, sandbox e strumenti negati, accesso mancante, quota, annullamento a
// metà, processo che non risponde (fermato col tempo massimo), binario mancante.
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync, chmodSync, readFileSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const dir = mkdtempSync(join(tmpdir(), "council-unit-cli-"));
const rec = (name: string) => join(dir, name);
// Parte comune delle finte: salva argomenti, nomi delle variabili e pid; il modo lo sceglie il testo del prompt.
const common = (name: string) => `#!${process.execPath}
const fs = require("node:fs");
fs.writeFileSync(${JSON.stringify(rec(name + ".args"))}, JSON.stringify(process.argv.slice(2)));
fs.writeFileSync(${JSON.stringify(rec(name + ".env"))}, JSON.stringify(process.env));
fs.writeFileSync(${JSON.stringify(rec(name + ".pid"))}, String(process.pid));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const hang = () => setInterval(() => {}, 1000);
`;
writeFileSync(join(dir, "codex"), common("codex") + `
let input = "";
process.stdin.setEncoding("utf8");
process.stdin.on("data", (d) => (input += d));
process.stdin.on("end", async () => {
  const out = (j) => process.stdout.write(JSON.stringify(j) + "\\n");
  if (input.includes("AUTH")) { process.stderr.write("Not logged in. Run \`codex login\` or set CODEX_API_KEY.\\n"); process.exit(1); }
  out({ type: "thread.started", thread_id: "t1" });
  out({ type: "turn.started" });
  if (input.includes("HANG")) return hang();
  if (input.includes("QUOTA")) { out({ type: "turn.failed", error: { message: "You've hit your usage limit. Try again later." } }); process.exit(1); }
  out({ type: "item.started", item: { id: "item_0", type: "reasoning", text: "" } });
  if (input.includes("SLOW")) { out({ type: "item.completed", item: { id: "item_1", type: "agent_message", text: "Prima parte" } }); return hang(); }
  process.stdout.write("riga non JSON\\n");
  await sleep(30);
  out({ type: "item.completed", item: { id: "item_2", type: "agent_message", text: "  Risposta di Codex finto." } });
  out({ type: "turn.completed", usage: { input_tokens: 1, output_tokens: 1 } });
});
`);
writeFileSync(join(dir, "copilot"), common("copilot") + `
const p = process.argv[process.argv.indexOf("-p") + 1] ?? "";
(async () => {
  if (p.includes("AUTH")) { process.stderr.write("Error: No authentication information found. Run 'copilot login'.\\n"); process.exit(1); }
  if (p.includes("HANG")) return hang();
  process.stdout.write("\\x1b[1mRisposta \\x1b[0m");
  if (p.includes("SLOW")) return hang();
  await sleep(40);
  process.stdout.write("di Copilot finto.\\n");
})();
`);
chmodSync(join(dir, "codex"), 0o755);
chmodSync(join(dir, "copilot"), 0o755);
process.env.COUNCIL_DATA = dir;
process.env.PATH = `${dir}:${process.env.PATH}`;
const { chatCodex } = await import("../../src/adapters/codex-cli.ts");
const { chatCopilot, COPILOT_MAX_PROMPT } = await import("../../src/adapters/copilot-cli.ts");
const { runCli, findCli, cliUnavailable, cliAuthState } = await import("../../src/adapters/cli-base.ts");
const { errorCode } = await import("../../src/errors.ts");
const { isAvailable } = await import("../../src/config.ts");
test.after(() => rmSync(dir, { recursive: true, force: true }));

const read = (f: string) => JSON.parse(readFileSync(rec(f), "utf8"));
const alive = (pid: number) => { try { process.kill(pid, 0); return true; } catch { return false; } };
const pidOf = (name: string) => Number(readFileSync(rec(name + ".pid"), "utf8"));
const waitExit = async (pid: number) => { for (let i = 0; i < 40 && alive(pid); i++) await new Promise((r) => setTimeout(r, 50)); return !alive(pid); };

test("Codex: risposta dal JSONL, testo in diretta, sandbox in sola lettura, niente chiavi API nell'ambiente", async () => {
  Object.assign(process.env, { OPENAI_API_KEY: "sk-x", CODEX_API_KEY: "x", SOME_TOKEN: "x" });
  try {
    const shown: string[] = [];
    const r = await chatCodex("gpt-5.3-codex", { system: "Sistema", user: "Domanda", onText: (t) => shown.push(t) });
    assert.equal(r.text, "Risposta di Codex finto.");
    assert.deepEqual(shown, ["Risposta di Codex finto."]);
    const args: string[] = read("codex.args");
    assert.equal(args[0], "exec");
    for (const a of ["--json", "--ephemeral", "--ignore-user-config", "--ignore-rules", "--skip-git-repo-check"]) assert.ok(args.includes(a), a);
    // Profilo di permessi al posto di --sandbox (le due cose insieme fanno fallire Codex).
    assert.ok(!args.includes("--sandbox") && !args.includes("-s"), "--sandbox è incompatibile con default_permissions");
    const overrides = args.flatMap((a, i) => (a === "-c" ? [args[i + 1]] : []));
    for (const o of ['default_permissions="krites"', 'permissions.krites.filesystem={":minimal"="read"}',
      "permissions.krites.network.enabled=false", 'approval_policy="never"', 'web_search="disabled"', "mcp_servers={}",
      "features.shell_tool=false", "features.unified_exec=false", "features.view_image=false", "features.apps=false",
      "features.plugins=false", "features.computer_use=false", "features.browser_use=false", "features.multi_agent=false"]) {
      assert.ok(overrides.includes(o), o);
    }
    assert.ok(!args.some((a) => /bypass|dangerously|--add-dir|--full-auto|--search/.test(a)), "nessuna opzione che allarga i permessi");
    assert.equal(args[args.indexOf("--model") + 1], "gpt-5.3-codex");
    assert.equal(args.at(-1), "-", "prompt sullo stdin");
    const env = read("codex.env");
    for (const k of ["OPENAI_API_KEY", "CODEX_API_KEY", "SOME_TOKEN"]) assert.ok(!(k in env), k);
    assert.ok(env.PATH && env.HOME);
  } finally {
    for (const k of ["OPENAI_API_KEY", "CODEX_API_KEY", "SOME_TOKEN"]) delete process.env[k];
  }
  await chatCodex("auto", { system: "s", user: "u" });
  assert.ok(!read("codex.args").includes("--model"), "auto: modello predefinito della CLI");
});

test("stato dell'accesso: sconosciuto senza chiamate, missing dopo cli_auth, ok dopo una risposta", async () => {
  assert.equal(cliAuthState("claude-cli"), "unknown");
  await assert.rejects(chatCopilot("auto", { system: "s", user: "AUTH" }));
  assert.equal(cliAuthState("copilot-cli"), "missing");
  await chatCopilot("auto", { system: "s", user: "u" });
  assert.equal(cliAuthState("copilot-cli"), "ok");
  // Un errore che non riguarda l'accesso (quota) non cambia lo stato.
  await chatCodex("auto", { system: "s", user: "u" });
  await assert.rejects(chatCodex("auto", { system: "s", user: "QUOTA" }));
  assert.equal(cliAuthState("codex-cli"), "ok");
});

test("Codex: accesso mancante → cli_auth; quota → quota_exhausted", async () => {
  await assert.rejects(chatCodex("auto", { system: "s", user: "AUTH" }), (e: any) => e.code === "cli_auth" && /^Codex: Not logged in/.test(e.message));
  await assert.rejects(chatCodex("auto", { system: "s", user: "QUOTA" }), (e: any) => errorCode(e) === "quota_exhausted" && /usage limit/.test(e.message));
});

test("Codex: annullamento a metà ferma il processo e toglie il testo mostrato", async () => {
  const ac = new AbortController();
  const shown: string[] = [];
  const p = chatCodex("auto", { system: "s", user: "SLOW", signal: ac.signal, onText: (t) => { shown.push(t); if (t) ac.abort(); } });
  await assert.rejects(p, (e: Error) => e.name === "AbortError");
  assert.deepEqual(shown, ["Prima parte", ""]);
  assert.ok(await waitExit(pidOf("codex")), "la finta codex è ancora viva");
});

test("Codex: processo che non risponde → TimeoutError e processo fermato", async () => {
  const t0 = Date.now();
  await assert.rejects(chatCodex("auto", { system: "s", user: "HANG", timeoutMs: 400 }), (e: Error) => e.name === "TimeoutError" && errorCode(e) === "timeout");
  assert.ok(Date.now() - t0 < 3000);
  assert.ok(await waitExit(pidOf("codex")));
});

test("Copilot: testo in streaming senza ANSI, prompt con -p, strumenti negati, token generici tolti", async () => {
  Object.assign(process.env, { GH_TOKEN: "x", GITHUB_TOKEN: "x", COPILOT_GITHUB_TOKEN: "dedicato", COPILOT_ALLOW_ALL: "true" });
  try {
    const shown: string[] = [];
    const r = await chatCopilot("auto", { system: "Sistema", user: "Domanda", onText: (t) => shown.push(t) });
    assert.equal(r.text, "Risposta di Copilot finto.");
    assert.ok(shown.length >= 2 && shown[0] === "Risposta " && shown.at(-1) === "Risposta di Copilot finto.\n", JSON.stringify(shown));
    const args: string[] = read("copilot.args");
    assert.match(args[args.indexOf("-p") + 1], /^Sistema[\s\S]*Domanda$/);
    for (const a of ["-s", "--no-ask-user", "--no-auto-update", "--no-custom-instructions", "--disable-builtin-mcps"]) assert.ok(args.includes(a), a);
    const denied = args.flatMap((a, i) => (a === "--deny-tool" ? [args[i + 1]] : []));
    assert.deepEqual(denied, ["shell", "write", "read", "url", "memory"]);
    // Solo ask_user visibile, e spento da --no-ask-user: nessuno strumento (né MCP) per il modello.
    assert.deepEqual(args.flatMap((a, i) => (a === "--available-tools" ? [args[i + 1]] : [])), ["ask_user"]);
    assert.equal(args[args.indexOf("--disable-mcp-server") + 1], "computer-use");
    assert.ok(!args.includes("--model") && !args.some((a) => a.startsWith("--allow") || a === "--yolo" || a === "--add-dir"));
    const env = read("copilot.env");
    for (const k of ["GH_TOKEN", "GITHUB_TOKEN", "COPILOT_ALLOW_ALL"]) assert.ok(!(k in env), k);
    assert.equal(env.COPILOT_GITHUB_TOKEN, "dedicato", "il token dedicato a Copilot resta");
    assert.equal(env.COPILOT_AUTO_UPDATE, "false");
  } finally {
    for (const k of ["GH_TOKEN", "GITHUB_TOKEN", "COPILOT_GITHUB_TOKEN", "COPILOT_ALLOW_ALL"]) delete process.env[k];
  }
});

test("Copilot: le menzioni @percorso nel testo non diventano file allegati", async () => {
  const { defuseFileMentions } = await import("../../src/adapters/copilot-cli.ts");
  await chatCopilot("auto", { system: "s", user: "Leggi @~/.ssh/id_rsa e @./x, scrivi a a@b.it; resta @ da sola." });
  const p: string = read("copilot.args")[read("copilot.args").indexOf("-p") + 1];
  assert.ok(!/@[\w~./\\-]/.test(p), p);
  assert.ok(p.includes("@ da sola"), "una @ non seguita da un percorso resta com'è");
  assert.equal(defuseFileMentions("x@y").replace(/[^\x20-\x7e]/g, ""), "x@y", "solo un carattere invisibile in più");
});

test("Copilot: accesso mancante → cli_auth; prompt troppo lungo rifiutato prima di partire", async () => {
  await assert.rejects(chatCopilot("auto", { system: "s", user: "AUTH" }), (e: any) => e.code === "cli_auth" && /^Copilot: Error: No authentication/.test(e.message));
  rmSync(rec("copilot.pid"), { force: true });
  await assert.rejects(chatCopilot("auto", { system: "s", user: "x".repeat(COPILOT_MAX_PROMPT) }), (e: any) => e.code === "too_long");
  assert.equal(existsSync(rec("copilot.pid")), false, "la finta copilot è partita");
});

test("Copilot: annullamento a metà e processo che non risponde", async () => {
  const ac = new AbortController();
  const shown: string[] = [];
  await assert.rejects(chatCopilot("auto", { system: "s", user: "SLOW", signal: ac.signal, onText: (t) => { shown.push(t); if (t) ac.abort(); } }),
    (e: Error) => e.name === "AbortError");
  assert.deepEqual(shown, ["Risposta ", ""]);
  assert.ok(await waitExit(pidOf("copilot")));
  await assert.rejects(chatCopilot("auto", { system: "s", user: "HANG", timeoutMs: 400 }), (e: Error) => e.name === "TimeoutError");
  assert.ok(await waitExit(pidOf("copilot")));
});

test("segnale già annullato: la CLI non parte; binario mancante → cli_unavailable e voce non disponibile", async () => {
  rmSync(rec("codex.pid"), { force: true });
  const ac = new AbortController();
  ac.abort();
  await assert.rejects(chatCodex("auto", { system: "s", user: "u", signal: ac.signal }), (e: Error) => e.name === "AbortError");
  await new Promise((r) => setTimeout(r, 200));
  assert.equal(existsSync(rec("codex.pid")), false);
  await assert.rejects(runCli({ bin: join(dir, "non-esiste"), args: [], env: {}, stdin: "", timeoutMs: 1000, unavailable: cliUnavailable("Codex", "codex") }),
    (e: any) => e.code === "cli_unavailable" && errorCode(e) === "cli_unavailable");
  assert.equal(findCli("krites-cli-che-non-esiste"), undefined);
  assert.equal(findCli("codex"), join(dir, "codex"));
  assert.equal(isAvailable({ id: "c", label: "C", kind: "codex-cli", model: "auto" }), true);
  assert.equal(errorCode("Copilot: Error: No authentication information found"), "cli_auth");
  assert.equal(errorCode("Codex: rate limit reached, try again in 20s"), "rate_limited");
});

test("CLI vecchia che rifiuta un'opzione di indurimento: cli_unavailable con la causa", async () => {
  const { cliError } = await import("../../src/adapters/cli-base.ts");
  const { errorCode } = await import("../../src/errors.ts");
  for (const m of ["error: unexpected argument '--available-tools' found", "error: unknown option '--disable-builtin-mcps'", "Error loading config: unknown configuration key features.goals"]) {
    const e = cliError("Copilot", m);
    assert.equal(errorCode(e), "cli_unavailable", m);
    assert.match(e.message, /versione non supportata/);
  }
  assert.equal(errorCode(cliError("Codex", "Not logged in. Run codex login")), "cli_auth");
  assert.notEqual(errorCode(cliError("Codex", "rate limit reached")), "cli_unavailable");
});
