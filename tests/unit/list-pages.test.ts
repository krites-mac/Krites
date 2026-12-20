// Pagine della cronologia: `?limit=` e `?offset=` additivi di GET /api/debates (db.ts), usati da Spotlight.
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const dir = mkdtempSync(join(tmpdir(), "council-unit-pages-"));
process.env.COUNCIL_DATA = dir;
const db = await import("../../src/db.ts");
test.after(() => rmSync(dir, { recursive: true, force: true }));

const opts = { rounds: 0, judge: "a", claudeModel: "sonnet" };
for (let i = 1; i <= 120; i++) db.createDebate(`domanda ${i}`, ["a"], opts);
const ids = (rows: unknown) => (rows as { id: number }[]).map((r) => r.id);
const parse = (qs: string) => db.parseListQuery(new URLSearchParams(qs));

test("senza parametri: 50 e offset 0, come prima", () => {
  assert.deepEqual(parse(""), { limit: 50, offset: 0 });
  assert.equal(ids(db.listDebates()).length, 50);
});

test("limit e offset validi, fino al massimo", () => {
  assert.deepEqual(parse("limit=200&offset=40"), { limit: 200, offset: 40 });
  assert.deepEqual(parse(`limit=${db.LIST_MAX_LIMIT}`), { limit: db.LIST_MAX_LIMIT, offset: 0 });
  assert.deepEqual(parse("limit=1"), { limit: 1, offset: 0 });
});

test("valori non validi: errore con codice, mai un taglio silenzioso", () => {
  for (const qs of ["limit=0", "limit=-1", "limit=abc", "limit=2.5", "limit=", `limit=${db.LIST_MAX_LIMIT + 1}`, "limit=1e3", "limit= 5"]) {
    assert.equal((parse(qs) as { error_code?: string }).error_code, "limit_invalid", qs);
  }
  for (const qs of ["offset=-1", "offset=x", "offset=", "offset=1.0", "offset=9999999999"]) {
    assert.equal((parse(qs) as { error_code?: string }).error_code, "offset_invalid", qs);
  }
});

test("le pagine coprono tutta la cronologia, senza doppioni, nello stesso ordine", () => {
  const all = ids(db.listDebates(500));
  assert.equal(all.length, 120);
  const pages: number[] = [];
  for (let off = 0; ; off += 50) {
    const page = ids(db.listDebates(50, undefined, off));
    pages.push(...page);
    if (page.length < 50) break;
  }
  assert.deepEqual(pages, all);
  assert.deepEqual(ids(db.listDebates(50)), all.slice(0, 50), "la prima pagina è la lista di sempre");
  assert.equal(ids(db.listDebates(50, undefined, 1000)).length, 0, "oltre la fine: lista vuota");
});

test("offset anche con la ricerca", () => {
  const hits = ids(db.listDebates(500, "domanda 1"));
  assert.ok(hits.length > 2);
  assert.deepEqual(ids(db.listDebates(2, "domanda 1", 1)), hits.slice(1, 3));
});
