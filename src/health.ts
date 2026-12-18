// Controllo all'avvio: verifica quali modelli del consiglio rispondono e, con la scelta
// automatica attiva, sostituisce quelli fuori uso con il migliore disponibile dello stesso provider.
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { config, isAvailable, isCliKind, DATA_DIR, saveReplacement, writeFileAtomic, type ModelDef } from "./config.ts";
import { listCatalog, probe, familyChain } from "./catalog.ts";
import { AUTO, familyOf } from "./family.ts";
import { redact } from "./redact.ts";

export interface Health {
  status: "checking" | "ok" | "busy" | "down" | "nokey" | "unchecked";
  using?: string;      // modello effettivamente in uso (se diverso dal configurato)
  chain?: string[];    // ordine dei modelli da provare: primo = in uso, poi le riserve
  note?: string;
  /** Codice stabile della nota (additivo): l'app mostra il testo tradotto, con `note_args` al posto dei %@; senza app resta `note`. */
  note_code?: string;
  note_args?: string[];
}

/** Nota con il suo codice stabile: `note` resta il testo italiano (cronologia, motore senza app). */
function noted(note: string, note_code: string, ...args: string[]): Pick<Health, "note" | "note_code" | "note_args"> {
  return { note, note_code, ...(args.length ? { note_args: args } : {}) };
}

const health = new Map<string, Health>();

/**
 * Una variante ha risposto dopo che quelle prima di lei nella catena hanno fallito:
 * diventa la prima scelta della voce (per i round successivi e i prossimi dibattiti),
 * le varianti fallite scivolano in fondo. Si evita così di riattendere ogni volta il timeout.
 */
/** Modello lento o sparito: va in fondo alla catena della voce (resta come ultima riserva). */
export function demote(voiceId: string, model: string): void {
  const h = health.get(voiceId);
  if (!h?.chain || h.chain.length < 2 || !h.chain.includes(model)) return;
  h.chain = [...h.chain.filter((x) => x !== model), model];
  if (h.using === model) h.using = h.chain[0];
  health.set(voiceId, h);
}

export function promote(voiceId: string, model: string, failed: string[]): void {
  const h = health.get(voiceId);
  if (!h) return;
  const chain = h.chain ?? [];
  const rest = chain.filter((x) => x !== model && !failed.includes(x));
  h.using = model;
  h.chain = [model, ...rest, ...failed.filter((x) => x !== model)];
  Object.assign(h, noted(`${failed[0]} non ha risposto: la voce ora usa ${model}`, "health_promoted", failed[0], model));
  health.set(voiceId, h);
}
let running: Promise<void> | null = null;

export function getHealth(id: string): Health {
  return health.get(id) ?? { status: "unchecked" };
}

/**
 * Ordine dei modelli da chiamare per una voce: la catena trovata al controllo d'avvio
 * (il primo che rispondeva, poi le altre varianti della famiglia), altrimenti quella del catalogo.
 */
export async function modelsToTry(m: ModelDef): Promise<string[]> {
  const h = health.get(m.id);
  const base = [h?.using, m.model === AUTO ? undefined : m.model, ...(h?.chain ?? []), ...(m.fallback ?? [])];
  let list = [...new Set(base.filter((x): x is string => Boolean(x)))];
  if (list.length <= 1 && m.provider) {
    try { list = [...new Set([...list, ...(await familyChain(m.provider, voiceFamily(m), m.model))])]; } catch { /* catalogo non raggiungibile */ }
  }
  return list.slice(0, 6);
}

function voiceFamily(m: ModelDef): string {
  return m.family ?? familyOf(m.model).id;
}

const MAX_REPLACEMENT_PROBES = 4;
/** Tempo massimo del controllo di una voce (le prove di una voce che non risponde durano fino a 45 s l'una). */
const VOICE_TIMEOUT_MS = Number(process.env.COUNCIL_HEALTH_VOICE_TIMEOUT_MS) || 90_000;

/** Aggiorna in modo permanente un membro del consiglio il cui modello è stato ritirato. */
function replaceForever(m: ModelDef, model: string, label: string): void {
  const old = m.model;
  m.model = model;
  m.label = label;
  m.fallback = undefined;
  // Su disco può esserci già una selezione nuova (in attesa del riavvio): saveReplacement non la sovrascrive.
  try { saveReplacement(m, old); } catch { /* resta valido almeno per questa sessione */ }
}

const generation = new Map<string, number>();
const bump = (id: string) => generation.set(id, (generation.get(id) ?? 0) + 1);

async function checkOne(m: ModelDef): Promise<void> {
  // Se il controllo scade (checkGuarded) la generazione cambia: gli esiti tardivi di questa esecuzione si scartano,
  // così non sovrascrivono lo stato di un controllo più recente né sondano oltre in parallelo.
  const gen = generation.get(m.id) ?? 0;
  const stale = () => (generation.get(m.id) ?? 0) !== gen;
  const put = (h: Health) => { if (!stale()) health.set(m.id, h); };
  if (!isAvailable(m)) { put({ status: "nokey" }); return; }
  put({ status: "checking" });
  const provider = m.provider!;
  const fixed = m.model === AUTO ? undefined : m.model;

  // Catena della voce: modello scelto (se fisso), poi le varianti della famiglia dalla migliore.
  let chain: string[] = [];
  // Catalogo letto una volta sola, dentro il try: un errore (rete, cache scaduta tra due letture) vale come
  // catalogo non raggiungibile e non lascia la voce in "checking".
  let catalog: Awaited<ReturnType<typeof listCatalog>> = [];
  let catalogOk = true;
  try {
    catalog = await listCatalog(provider);
    chain = await familyChain(provider, voiceFamily(m), fixed);
  } catch { catalogOk = false; }
  chain = [...new Set([...(fixed ? [fixed] : []), ...chain, ...(m.fallback ?? [])])];
  // Modello fisso non più elencato dal provider: ritirato. La voce passa ad "Automatico".
  if (fixed && catalogOk) {
    const listed = catalog.some((c) => c.id === fixed);
    if (!listed) {
      const old = m.label;
      replaceForever(m, AUTO, familyOf(voiceFamily(m)).label);
      chain = chain.filter((x) => x !== fixed);
      put({ status: "checking", ...noted(`${old} non esiste più: ora la voce sceglie da sola il modello migliore`, "health_retired", old) });
    }
  }
  if (chain.length === 0) {
    // Famiglia rimasta solo a pagamento (es. DeepSeek tra i ":free" di OpenRouter, nov 2026): lo si dice,
    // così l'utente sa che deve sostituire la voce. La voce salvata resta com'è: cambiarla è una sua scelta.
    const paidOnly = catalogOk && catalog.some((c) => c.family === voiceFamily(m));
    put({ status: "down", ...(paidOnly
      ? noted("questa famiglia non ha più modelli gratuiti presso il provider: sostituisci la voce nelle Impostazioni", "health_paid_only")
      : noted("nessun modello di questa famiglia disponibile", "health_no_family_model")) });
    return;
  }

  let lastBusy = false;
  const notes: string[] = [];
  const prev = health.get(m.id);
  const prevNote = prev?.note ? { note: prev.note, note_code: prev.note_code, note_args: prev.note_args } : undefined;
  for (const name of chain.slice(0, MAX_REPLACEMENT_PROBES)) {
    const r = await probe(provider, name);
    if (stale()) return;
    if (r.status === "ok") {
      const rest = chain.filter((x) => x !== name);
      const first = fixed && m.model !== AUTO ? fixed : undefined;
      const nota = prevNote ?? (first && name !== first ? noted(`${first} non risponde: uso ${name}`, "health_using_other", first, name) : undefined);
      put({ status: "ok", using: name, chain: [name, ...rest], ...nota });
      return;
    }
    if (r.status === "busy") lastBusy = true;
    if (r.status === "auth") { put({ status: "down", ...noted("chiave non valida", "health_invalid_key") }); return; }
    notes.push(`${name}: ${r.status}`);
  }
  put(lastBusy
    ? { status: "busy", chain, ...noted("tutte le varianti sono sovraccariche: durante il dibattito riproverà", "health_all_busy") }
    : { status: "down", chain, ...noted(`non risponde nessuna variante (${notes.slice(0, 3).join(", ")})`, "health_no_variant", notes.slice(0, 3).join(", ")) });
}

/**
 * Controllo di una voce che non lascia mai eccezioni: un errore imprevisto diventa "down" con la sua nota,
 * così la voce non resta in "checking", le altre del provider vengono controllate e la cache si scrive.
 */
export async function checkGuarded(m: ModelDef, check: (m: ModelDef) => Promise<void> = checkOne, timeoutMs = VOICE_TIMEOUT_MS): Promise<void> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  bump(m.id);
  try {
    // Tempo massimo per voce: una voce che non risponde (ogni variante attende fino a 45 s) non tiene "in corso"
    // il controllo per minuti, né fa aspettare le altre voci dello stesso provider (si controllano in sequenza).
    await Promise.race([
      check(m),
      new Promise<void>((resolve) => {
        timer = setTimeout(() => {
          bump(m.id);
          if (health.get(m.id)?.status === "checking" || !health.has(m.id)) {
            health.set(m.id, { status: "down", ...noted("non ha risposto nel tempo previsto", "health_timeout") });
          }
          resolve();
        }, timeoutMs);
      }),
    ]);
  } catch (e) {
    const msg = redact((e as Error)?.message ?? String(e)).slice(0, 200);
    health.set(m.id, { status: "down", ...noted(`controllo non riuscito: ${msg}`, "health_check_failed", msg) });
  } finally { clearTimeout(timer); }
}

/**
 * Sostituzione presa dal catalogo (non una riserva dichiarata): non va in cache,
 * così al prossimo avvio si ricontrolla e, se il modello è ritirato, si rende definitiva.
 */
function isTemporary(h: Health): boolean {
  // Esiti senza catena (vecchio formato della cache) si ricontrollano.
  return !h.chain;
}

// ---- Memoria degli esiti ----
// I piani gratuiti hanno quote giornaliere minuscole (es. Gemini Flash: 20 richieste al giorno):
// provare ogni modello a ogni apertura dell'app ne consumerebbe una parte. Un esito positivo
// si riusa per CACHE_TTL; se nel frattempo il modello esaurisce la quota, durante il dibattito
// l'app passa comunque alle riserve.
const CACHE_FILE = join(DATA_DIR, "health.json");
const CACHE_TTL = 12 * 60 * 60_000;
type CacheEntry = { sig: string; at: number; health: Health };

function signature(m: ModelDef): string {
  return [m.provider, m.model, ...(m.fallback ?? [])].join("|");
}

function readCache(): Record<string, CacheEntry> {
  try { return JSON.parse(readFileSync(CACHE_FILE, "utf8")); } catch { return {}; }
}

function writeCache(): void {
  const out: Record<string, CacheEntry> = {};
  const now = Date.now();
  const old = readCache();
  for (const m of config.models) {
    if (m.kind !== "openai") continue;
    const h = health.get(m.id);
    if (h?.status !== "ok" || isTemporary(h)) continue;
    // Conserva la data della prova originale se l'esito arrivava già dalla memoria.
    const prev = old[m.id];
    out[m.id] = { sig: signature(m), at: prev && prev.sig === signature(m) && cachedIds.has(m.id) ? prev.at : now, health: h };
  }
  try { writeFileAtomic(CACHE_FILE, JSON.stringify(out, null, 2)); } catch { /* non essenziale */ }
}

const cachedIds = new Set<string>();

/**
 * Esegue il controllo su tutti i modelli (Claude escluso: costa limiti del Pro).
 * Con force=false riusa gli esiti positivi recenti invece di riprovare i modelli.
 */
export function runHealthCheck(force = false): Promise<void> {
  if (running) return running;
  const cache = force ? {} : readCache();
  cachedIds.clear();
  // Per provider in sequenza (limiti di frequenza), provider diversi in parallelo.
  const byProvider = new Map<string, ModelDef[]>();
  for (const m of config.models) {
    if (m.kind === "claude-cli") { health.set(m.id, { status: "ok" }); continue; }
    // Codex e Copilot: nessuna prova (consumerebbe l'abbonamento), solo se il binario c'è.
    if (isCliKind(m.kind)) {
      health.set(m.id, isAvailable(m) ? { status: "ok" } : { status: "nokey", ...noted("CLI non installata", "health_cli_missing") });
      continue;
    }
    const c = cache[m.id];
    if (c && c.sig === signature(m) && Date.now() - c.at < CACHE_TTL && isAvailable(m) && !isTemporary(c.health)) {
      health.set(m.id, c.health);
      cachedIds.add(m.id);
      continue;
    }
    const list = byProvider.get(m.provider!) ?? [];
    list.push(m);
    byProvider.set(m.provider!, list);
  }
  running = Promise.all(
    [...byProvider.values()].map(async (list) => { for (const m of list) await checkGuarded(m); }),
  ).then(writeCache).finally(() => { running = null; });
  return running;
}

export function isChecking(): boolean {
  return running !== null;
}
