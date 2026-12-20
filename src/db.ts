import { DatabaseSync } from "node:sqlite";
import { mkdirSync } from "node:fs";
import { join } from "node:path";
import { DATA_DIR } from "./config.ts";

mkdirSync(join(DATA_DIR, "data"), { recursive: true });
const db = new DatabaseSync(join(DATA_DIR, "data", "council.db"));

// Ricerca senza distinzione di maiuscole e accenti ("perche" trova "PERCHÉ"):
// lower() e LIKE di SQLite trattano così solo i caratteri ASCII.
const fold = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();
db.function("fold", { deterministic: true }, (s) => (s == null ? null : fold(String(s))));

db.exec(`
  PRAGMA journal_mode = WAL;
  CREATE TABLE IF NOT EXISTS debates (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    question    TEXT NOT NULL,
    models      TEXT NOT NULL,
    status      TEXT NOT NULL DEFAULT 'running',
    verdict     TEXT,
    created_at  TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE TABLE IF NOT EXISTS messages (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    debate_id   INTEGER NOT NULL REFERENCES debates(id) ON DELETE CASCADE,
    model_id    TEXT NOT NULL,
    phase       TEXT NOT NULL,
    content     TEXT,
    error       TEXT,
    ms          INTEGER,
    created_at  TEXT NOT NULL DEFAULT (datetime('now'))
  );
  CREATE INDEX IF NOT EXISTS messages_debate ON messages(debate_id);
  -- Testo completo degli allegati: serve solo al motore (prompt), non torna all'app.
  -- Tabella a parte (non una colonna di debates) così SELECT * di getDebate non lo espone.
  CREATE TABLE IF NOT EXISTS attachments (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    debate_id   INTEGER NOT NULL REFERENCES debates(id) ON DELETE CASCADE,
    name        TEXT NOT NULL,
    kind        TEXT NOT NULL,
    text        TEXT NOT NULL
  );
  CREATE INDEX IF NOT EXISTS attachments_debate ON attachments(debate_id);
`);
// Migrazione per DB esistenti: aggiunge le colonne mancanti.
{
  const cols = new Set((db.prepare(`PRAGMA table_info(debates)`).all() as { name: string }[]).map((c) => c.name));
  const add: [string, string][] = [["options", "TEXT"], ["parent_id", "INTEGER"], ["finished_at", "TEXT"], ["title", "TEXT"], ["updated_at", "TEXT"], ["confidence", "TEXT"], ["debate_finished_at", "TEXT"], ["title_custom", "INTEGER"], ["pinned", "INTEGER"]];
  for (const [name, type] of add) if (!cols.has(name)) db.exec(`ALTER TABLE debates ADD COLUMN ${name} ${type}`);
  // Ultima attività (turno nuovo): ordina la cronologia. Le discussioni vecchie partono dalla creazione.
  db.exec(`UPDATE debates SET updated_at = created_at WHERE updated_at IS NULL`);
  // Modello che ha risposto davvero e quello che ha sostituito (riserve della stessa famiglia).
  const mcols = new Set((db.prepare(`PRAGMA table_info(messages)`).all() as { name: string }[]).map((c) => c.name));
  for (const name of ["model_used", "replaced", "confidence", "error_code"]) if (!mcols.has(name)) db.exec(`ALTER TABLE messages ADD COLUMN ${name} TEXT`);
  // Turni della chat continua: 0 = il dibattito originale (anche per tutte le righe già esistenti).
  if (!mcols.has("turn")) db.exec(`ALTER TABLE messages ADD COLUMN turn INTEGER NOT NULL DEFAULT 0`);
  // Round saltato (1): la voce resta nel dibattito. Le righe vecchie restano NULL (l'app ripiega sul testo).
  if (!mcols.has("skipped")) db.exec(`ALTER TABLE messages ADD COLUMN skipped INTEGER`);
  const acols = new Set((db.prepare(`PRAGMA table_info(attachments)`).all() as { name: string }[]).map((c) => c.name));
  if (!acols.has("turn")) db.exec(`ALTER TABLE attachments ADD COLUMN turn INTEGER NOT NULL DEFAULT 0`);
  // Immagine ridotta (JPEG base64) di un allegato "image": solo per le voci Gemini, mai restituita all'app.
  if (!acols.has("image")) db.exec(`ALTER TABLE attachments ADD COLUMN image TEXT`);
  // (Dopo le colonne dei messaggi: serve `messages.turn`.) Fine del turno 0 per le discussioni vecchie (una volta, quando la colonna nasce): senza seguiti è `finished_at`,
  // con seguiti l'ultimo messaggio del turno 0 (il verdetto), così la durata non include le domande di seguito.
  if (!cols.has("debate_finished_at")) {
    db.exec(`UPDATE debates SET debate_finished_at = CASE
        WHEN EXISTS (SELECT 1 FROM messages m WHERE m.debate_id = debates.id AND m.turn > 0)
          THEN (SELECT MAX(m.created_at) FROM messages m WHERE m.debate_id = debates.id AND m.turn = 0)
        ELSE finished_at END
      WHERE debate_finished_at IS NULL AND finished_at IS NOT NULL`);
  }
}
// Dibattiti rimasti a metà per un riavvio del server.
db.exec(`UPDATE debates SET status = 'interrupted' WHERE status = 'running'`);

export interface MessageRow {
  model_id: string;
  phase: string;
  content: string | null;
  error: string | null;
  ms: number | null;
  model_used?: string | null;
  replaced?: string | null;
  /** Solo nei messaggi del verdetto: "alta" | "media" | "bassa" | null (riga AFFIDABILITÀ del giudice). */
  confidence?: string | null;
  /** Turno della chat (0 = dibattito originale). */
  turn?: number;
  /** Codice stabile dell'errore (vedi errors.ts), solo con `error`; le righe vecchie non l'hanno. */
  error_code?: string | null;
  /** Solo con `error`: la voce ha saltato il round ma resta nel dibattito. Nel GET c'è solo quando è vero. */
  skipped?: boolean;
}

export interface StoredOptions {
  rounds: number;
  judge: string;
  claudeModel: string;
  /** Presente (true) solo se è stata chiesta la ricerca sul web. */
  webSearch?: boolean;
}

export function createDebate(question: string, models: string[], options: StoredOptions, parentId: number | null = null): number {
  const r = db.prepare(`INSERT INTO debates (question, models, options, parent_id, updated_at) VALUES (?, ?, ?, ?, datetime('now'))`)
    .run(question, JSON.stringify(models), JSON.stringify(options), parentId);
  return Number(r.lastInsertRowid);
}

export function saveMessage(debateId: number, m: MessageRow): void {
  // Solo se il dibattito esiste ancora: una risposta arrivata dopo l'eliminazione non lascia righe orfane.
  db.prepare(`INSERT INTO messages (debate_id, model_id, phase, content, error, ms, model_used, replaced, turn, confidence, error_code, skipped)
              SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM debates WHERE id = ?)`)
    .run(debateId, m.model_id, m.phase, m.content, m.error, m.ms, m.model_used ?? null, m.replaced ?? null, m.turn ?? 0, m.confidence ?? null, m.error_code ?? null, m.skipped ? 1 : null, debateId);
}

/** Esegue `fn` in una transazione: tutto o niente (un errore a metà annulla anche le scritture già fatte). */
function transaction<T>(fn: () => T): T {
  db.exec("BEGIN IMMEDIATE");
  try {
    const r = fn();
    db.exec("COMMIT");
    return r;
  } catch (e) {
    try { db.exec("ROLLBACK"); } catch { /* transazione già chiusa da SQLite */ }
    throw e;
  }
}

export function saveAttachments(debateId: number, list: { name: string; kind: string; text: string; imageData?: string }[], turn = 0): void {
  // Come saveMessage: solo se il dibattito esiste ancora (eliminato nel frattempo: nessuna riga orfana).
  const ins = db.prepare(`INSERT INTO attachments (debate_id, name, kind, text, turn, image)
                          SELECT ?, ?, ?, ?, ?, ? WHERE EXISTS (SELECT 1 FROM debates WHERE id = ?)`);
  transaction(() => { for (const a of list) ins.run(debateId, a.name, a.kind, a.text, turn, a.imageData ?? null, debateId); });
}

/** Testo completo degli allegati di tutti i turni (solo per i prompt, mai restituito all'app). */
export function getAttachments(debateId: number) {
  const rows = db.prepare(`SELECT name, kind, text, image, turn FROM attachments WHERE debate_id = ? ORDER BY turn, id`).all(debateId) as
    { name: string; kind: "pdf" | "text" | "image"; text: string; image: string | null; turn: number }[];
  return rows.map(({ image, ...a }) => (image ? { ...a, imageData: image } : a)) as
    { name: string; kind: "pdf" | "text" | "image"; text: string; imageData?: string; turn: number }[];
}

/** Messaggi con data, per ricostruire la conversazione nei turni successivi. */
export function getConversationRows(debateId: number) {
  return db.prepare(`SELECT model_id, phase, content, turn, created_at FROM messages WHERE debate_id = ? ORDER BY turn, id`).all(debateId) as
    { model_id: string; phase: string; content: string | null; turn: number; created_at: string }[];
}

/** Numero del prossimo turno (1 se la discussione ha solo il dibattito originale). */
export function nextTurn(debateId: number): number {
  const r = db.prepare(`SELECT COALESCE(MAX(turn), 0) + 1 AS n FROM messages WHERE debate_id = ?`).get(debateId) as { n: number };
  return Number(r.n);
}

/** Il turno 0 ha un verdetto o almeno una risposta di un partecipante (requisito per una domanda di seguito). */
export function hasTurnZeroContent(debateId: number): boolean {
  const r = db.prepare(`SELECT 1 FROM messages WHERE debate_id = ? AND turn = 0 AND content IS NOT NULL
                        AND substr(model_id, 1, 1) <> '_' AND model_id NOT LIKE 'research%' LIMIT 1`).get(debateId);
  return r !== undefined;
}

/** Un turno nuovo rimette la discussione in corso e la porta in cima alla cronologia. */
export function startTurn(id: number): void {
  db.prepare(`UPDATE debates SET status = 'running', updated_at = datetime('now') WHERE id = ?`).run(id);
}

/** Fine di un turno ≥ 1: cambia solo stato e ora, mai verdetto e titolo (restano quelli del turno 0). */
export function finishTurn(id: number, status: string): void {
  db.prepare(`UPDATE debates SET status = ?, finished_at = datetime('now') WHERE id = ?`).run(status, id);
}

export function finishDebate(id: number, status: string, verdict: string | null, title: string | null = null, confidence: string | null = null): string | null {
  // `finished_at` è la fine dell'ultimo turno (la sposta anche `finishTurn`); `debate_finished_at` resta
  // la fine del dibattito originale (turno 0), per la sua durata nell'intestazione.
  // Un titolo scelto dall'utente (Rinomina, `title_custom`) resta: il verdetto non lo sostituisce.
  // Restituisce il titolo in vigore, che è quello da mandare nell'evento `done`.
  const r = db.prepare(`UPDATE debates SET status = ?, verdict = ?, title = CASE WHEN title_custom = 1 THEN title ELSE ? END, confidence = ?,
                          finished_at = datetime('now'), debate_finished_at = datetime('now') WHERE id = ? RETURNING title`)
    .get(status, verdict, title, confidence, id) as { title: string | null } | undefined;
  return r?.title ?? null;
}

/** Rinomina scelta dall'utente: niente `updated_at` (la cronologia non si riordina). false = id sconosciuto. */
export function renameDebate(id: number, title: string): boolean {
  return Number(db.prepare(`UPDATE debates SET title = ?, title_custom = 1 WHERE id = ?`).run(title, id).changes) > 0;
}

/** Fissa o sgancia dalla cronologia: niente `updated_at` (l'ordine tra le altre non cambia). false = id sconosciuto. */
export function pinDebate(id: number, pinned: boolean): boolean {
  return Number(db.prepare(`UPDATE debates SET pinned = ? WHERE id = ?`).run(pinned ? 1 : 0, id).changes) > 0;
}

/** Massimo di `?limit=` in `GET /api/debates` (senza parametro restano 50, come sempre). */
export const LIST_MAX_LIMIT = 500;

/**
 * Parametri additivi di `GET /api/debates`: `limit` (1–`LIST_MAX_LIMIT`, predefinito 50) e `offset` (≥ 0, predefinito 0),
 * stesso ordine della cronologia. Valori non interi o fuori intervallo → errore (400), mai un taglio silenzioso.
 */
export function parseListQuery(params: URLSearchParams): { limit: number; offset: number } | { error: string; error_code: string } {
  const int = (name: string, def: number, min: number, max: number): number | null => {
    const raw = params.get(name);
    if (raw === null) return def;
    if (!/^\d{1,9}$/.test(raw)) return null;
    const n = Number(raw);
    return n >= min && n <= max ? n : null;
  };
  const limit = int("limit", 50, 1, LIST_MAX_LIMIT);
  if (limit === null) return { error: `limit deve essere un intero tra 1 e ${LIST_MAX_LIMIT}`, error_code: "limit_invalid" };
  const offset = int("offset", 0, 0, Number.MAX_SAFE_INTEGER);
  if (offset === null) return { error: "offset deve essere un intero ≥ 0", error_code: "offset_invalid" };
  return { limit, offset };
}

export function listDebates(limit = 50, q?: string, offset = 0) {
  // `pinned` è 0/1 (le righe vecchie hanno NULL = non fissata): sempre un numero nel JSON.
  const cols = `id, question, title, status, created_at, parent_id, finished_at, updated_at, confidence, COALESCE(pinned, 0) AS pinned`;
  // Fissate in cima, poi ultima attività: una discussione con un turno nuovo sale in cima alle sue pari.
  const order = `ORDER BY COALESCE(pinned, 0) DESC, updated_at DESC, id DESC`;
  const term = q?.trim();
  if (!term) return db.prepare(`SELECT ${cols} FROM debates ${order} LIMIT ? OFFSET ?`).all(limit, offset);
  const like = `%${fold(term).replace(/[\\%_]/g, (c) => "\\" + c)}%`;
  // Anche le domande di seguito (messaggi "_user").
  const followups = `EXISTS (SELECT 1 FROM messages m WHERE m.debate_id = debates.id AND m.model_id = '_user' AND fold(m.content) LIKE ? ESCAPE '\\')`;
  return db
    .prepare(`SELECT ${cols} FROM debates WHERE fold(question) LIKE ? ESCAPE '\\' OR fold(title) LIKE ? ESCAPE '\\' OR fold(verdict) LIKE ? ESCAPE '\\' OR ${followups} ${order} LIMIT ? OFFSET ?`)
    .all(like, like, like, like, limit, offset);
}

export function getDebate(id: number) {
  const d = db.prepare(`SELECT * FROM debates WHERE id = ?`).get(id) as
    | {
        id: number; question: string; title: string | null; models: string; status: string; verdict: string | null; created_at: string;
        options: string | null; parent_id: number | null; finished_at: string | null; updated_at: string | null; confidence: string | null;
        debate_finished_at: string | null;
      }
    | undefined;
  if (!d) return undefined;
  const rows = db.prepare(`SELECT model_id, phase, content, error, ms, model_used, replaced, turn, confidence, error_code, skipped FROM messages WHERE debate_id = ? ORDER BY turn, id`).all(id) as unknown as (Omit<MessageRow, "skipped"> & { skipped: number | null })[];
  // `skipped` solo sulle righe dei round saltati (true): le altre restano come prima.
  const messages: MessageRow[] = rows.map(({ skipped, ...m }) => (skipped ? { ...m, skipped: true } : m));
  let options: StoredOptions | null = null;
  try { options = d.options ? (JSON.parse(d.options) as StoredOptions) : null; } catch { /* valore rovinato */ }
  return { ...d, models: parseModels(d.models), options, messages };
}

/** Elenco dei modelli salvato come JSON: una riga rovinata dà un elenco vuoto invece di far fallire il caricamento. */
function parseModels(raw: string): string[] {
  try {
    const list: unknown = JSON.parse(raw);
    return Array.isArray(list) ? list.filter((m): m is string => typeof m === "string") : [];
  } catch { return []; }
}

export function deleteDebate(id: number): void {
  // In una transazione: un errore a metà non lascia una discussione senza messaggi o allegati senza discussione.
  transaction(() => {
    db.prepare(`DELETE FROM messages WHERE debate_id = ?`).run(id);
    db.prepare(`DELETE FROM attachments WHERE debate_id = ?`).run(id);
    db.prepare(`DELETE FROM debates WHERE id = ?`).run(id);
  });
}

const MEDIAN_SAMPLES = 20;
/** Chiave dei verdetti in `medianMsByModel` (non può essere un id di modello). */
export const JUDGE_KEY = "\u0000judge";

/**
 * Tempo di risposta tipico: mediana degli ultimi 20 `ms` riusciti per ogni model_id (una sola query).
 * Esclude note, metadati, domande, ricerca ed errori; i verdetti (`judge:*`) vanno tutti sotto JUDGE_KEY.
 */
export function medianMsByModel(): Map<string, number> {
  const rows = db.prepare(`
    SELECT k, ms FROM (
      SELECT CASE WHEN phase = 'verdict' THEN ? ELSE model_id END AS k, ms,
             ROW_NUMBER() OVER (PARTITION BY CASE WHEN phase = 'verdict' THEN ? ELSE model_id END ORDER BY id DESC) AS rn
      FROM messages
      WHERE ms IS NOT NULL AND ms >= 0 AND error IS NULL AND content IS NOT NULL
        AND substr(model_id, 1, 1) <> '_' AND model_id NOT LIKE 'research%'
    ) WHERE rn <= ?`).all(JUDGE_KEY, JUDGE_KEY, MEDIAN_SAMPLES) as { k: string; ms: number }[];
  const by = new Map<string, number[]>();
  for (const r of rows) (by.get(r.k) ?? by.set(r.k, []).get(r.k)!).push(Number(r.ms));
  const out = new Map<string, number>();
  for (const [k, v] of by) {
    v.sort((a, b) => a - b);
    out.set(k, Math.round(v.length % 2 ? v[(v.length - 1) / 2] : (v[v.length / 2 - 1] + v[v.length / 2]) / 2));
  }
  return out;
}
