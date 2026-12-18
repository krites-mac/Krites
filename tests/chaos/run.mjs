// Test di stress del motore ("cerca di rompere le cose").
// Uso: npm run test:chaos   (oppure node tests/chaos/run.mjs [lettere scenari, es. "a,d,j"])
//
// Avvia il provider finto e il motore con dati e configurazione temporanei, esegue gli
// scenari via API e stampa PASS/FAIL. Non usa mai Claude e non tocca la cartella dati reale.


import "./scenarios/base.mjs";
import "./scenarios/chiavi.mjs";
import "./scenarios/ricerca.mjs";
import "./scenarios/chat.mjs";
import "./scenarios/ricerca-live.mjs";
import "./scenarios/immagini.mjs";
import "./scenarios/ruoli-verdetto.mjs";
import "./scenarios/providers.mjs";
import "./scenarios/turni.mjs";
import "./scenarios/streaming.mjs";
import "./scenarios/motore.mjs";
import "./scenarios/rete-tm.mjs";
import "./scenarios/za-qualita.mjs";
import "./scenarios/zz-cli.mjs";
import { mkdtemp, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { MODELS } from "./mock-provider.mjs";
import { ctx, SCENARIOS, HERE, TOKEN, CHAOS_KEY, CHAOS_BAD_KEY, startProcess, cleanup, api } from "./lib.mjs";
import { RESEARCH_TIMEOUT_S } from "./scenarios/ricerca.mjs";
import { DESCR } from "./scenarios/descr.mjs";

// ---------- main ----------

async function main() {
  const only = process.argv[2]?.split(",").map((s) => s.trim()).filter(Boolean);
  ctx.dataDir = await mkdtemp(join(tmpdir(), "council-chaos-"));

  const m = await startProcess(process.execPath, [join(HERE, "mock-provider.mjs"), "0"], { ...process.env }, "MOCK_PORT");
  ctx.mock = m.proc; ctx.mockPort = m.port;

  const cfgPath = join(ctx.dataDir, "models.chaos.json");
  const member = (id) => ({ id, label: `Chaos ${id}`, kind: "openai", provider: "chaos", model: id, family: id, default: false });
  await writeFile(cfgPath, JSON.stringify({
    providers: {
      chaos: { name: "Chaos", baseUrl: `http://127.0.0.1:${ctx.mockPort}/v1`, keyEnv: "CHAOS_KEY" },
      chaosbad: { name: "Chaos chiave rovinata", baseUrl: `http://127.0.0.1:${ctx.mockPort}/v1`, keyEnv: "CHAOS_BAD_KEY" },
      // "groq" finto: la voce GPT-OSS fa la ricerca sul web (browser_search) negli scenari aa, ac, ag.
      groq: { name: "Groq finto", baseUrl: `http://127.0.0.1:${ctx.mockPort}/v1`, keyEnv: "CHAOS_KEY" },
    },
    // Giudice predefinito non Claude: un modello "ritirato", così la catena di riserva passa ai partecipanti.
    judge: { id: "chaos-judge", label: "Chaos giudice predefinito", kind: "openai", provider: "chaos", model: "gone" },
    // Voce di famiglia: il modello principale si blocca, deve rispondere la riserva ok-b.
    models: [...MODELS.map(member), { id: "voce", label: "Voce di famiglia", kind: "openai", provider: "chaos", family: "voce", model: "hang", fallback: ["ok-b"], default: false },
      { id: "badkey", label: "Chiave rovinata", kind: "openai", provider: "chaosbad", model: "ok-a", family: "badkey", default: false },
      { id: "gptoss", label: "GPT-OSS", kind: "openai", provider: "groq", model: "openai/gpt-oss-120b", family: "gpt-oss", default: false }],
  }, null, 2));

  // Avviato come dall'app: token sulla prima riga dello stdin, chiusura con lo stdin.
  // Ricerca sul web con tempo massimo breve (6 s invece di 180 s): scenari ac e ag.
  const env = { ...process.env, COUNCIL_DATA: ctx.dataDir, COUNCIL_MODELS: cfgPath, PORT: "0", CHAOS_KEY, CHAOS_BAD_KEY, COUNCIL_PARENT: "app",
    COUNCIL_RESEARCH_TIMEOUT_MS: String(RESEARCH_TIMEOUT_S * 1000) };
  delete env.ANTHROPIC_API_KEY;
  const e = await startProcess(process.execPath, ["--disable-warning=ExperimentalWarning", "src/server.ts"], env, "COUNCIL_PORT",
    JSON.stringify({ token: TOKEN }));
  ctx.engine = e.proc; ctx.enginePort = e.port;
  ctx.engine.removeAllListeners("exit");
  ctx.engine.on("exit", (code) => { ctx.engine.exited = code ?? "signal"; });

  // Attende la fine del controllo d'avvio (le prove ricevono sempre "OK" dal mock).
  for (let i = 0; i < 60; i++) {
    const r = await api("GET", "/api/models");
    if (r.status === 200 && !r.body.checking) break;
    await new Promise((res) => setTimeout(res, 500));
  }
  console.log(`mock :${ctx.mockPort}  motore :${ctx.enginePort}  dati ${ctx.dataDir}\n`);

  const results = [];
  const run = async (k) => {
    try {
      const [pass, why, secs] = await SCENARIOS[k]();
      results.push({ k, pass, why, secs });
    } catch (err) {
      results.push({ k, pass: false, why: `eccezione: ${err.message}`, secs: 0 });
    }
    const x = results[results.length - 1];
    console.log(`${x.pass ? "PASS" : "FAIL"} ${k}. ${DESCR[k]} — ${x.why} (${x.secs.toFixed(1)} s)`);
  };

  const keys = Object.keys(SCENARIOS).filter((k) => !only || only.includes(k));
  if (keys.includes("j")) await run("j");
  // Partenze scaglionate: tutti gli scenari insieme aprivano più connessioni della coda d'ascolto di
  // macOS (kern.ipc.somaxconn = 128) e qualcuno riceveva ECONNRESET a 0,0 s. 100 ms l'uno: ~7 s in tutto.
  await Promise.all(keys.filter((k) => k !== "j").map((k, i) => new Promise((ok) => setTimeout(ok, i * 100)).then(() => run(k))));

  // k. dopo tutto: motore vivo e raggiungibile.
  const r = await api("GET", "/api/models").catch((err) => ({ status: err.message }));
  const alive = ctx.engine.exitCode === null && ctx.engine.exited === undefined;
  const pass = r.status === 200 && alive;
  results.push({ k: "k", pass, why: `/api/models ${r.status}, processo ${alive ? "vivo" : `terminato (${ctx.engine.exited})`}`, secs: 0 });
  console.log(`${pass ? "PASS" : "FAIL"} k. ${DESCR.k} — ${results.at(-1).why}`);
  if (!alive) console.log("Ultime righe del motore:\n" + ctx.engine.log.slice(-15).join("\n"));

  const stats = await api("GET", "/stats", { port: ctx.mockPort }).catch(() => null);
  if (stats?.body) console.log(`\nchiamate al mock: ${JSON.stringify(stats.body.calls)} (connessioni hang aperte: ${stats.body.hanging})`);

  const failed = results.filter((x) => !x.pass).length;
  console.log(`\n${results.length - failed} passati, ${failed} falliti`);
  return failed;
}

const t0 = Date.now();
main()
  .then(async (failed) => {
    console.log(`tempo totale ${((Date.now() - t0) / 1000).toFixed(0)} s`);
    await cleanup();
    process.exit(failed ? 1 : 0);
  })
  .catch(async (err) => {
    console.error(`Errore della suite: ${err.message}`);
    if (ctx.engine?.log) console.error(ctx.engine.log.slice(-15).join("\n"));
    await cleanup();
    process.exit(1);
  });

