// runCli: una CLI che ignora SIGTERM viene fermata con SIGKILL; un binario con percorso ha la sua cartella nel PATH.
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, rmSync, writeFileSync, chmodSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { runCli } from "../../src/adapters/cli-base.ts";

const dir = mkdtempSync(join(tmpdir(), "council-unit-kill-"));
test.after(() => rmSync(dir, { recursive: true, force: true }));
const unavailable = (e: unknown) => e as Error;

test("runCli: SIGTERM ignorato → SIGKILL dopo l'attesa", async () => {
  const bin = join(dir, "stubborn");
  writeFileSync(bin, `#!${process.execPath}\nprocess.on("SIGTERM", () => {});\nsetInterval(() => {}, 1000);\n`);
  chmodSync(bin, 0o755);
  const t0 = Date.now();
  const run = await runCli({ bin, args: [], env: { PATH: process.env.PATH ?? "" }, stdin: "", timeoutMs: 300, killGraceMs: 300, unavailable } as any);
  assert.equal(run.timedOut, true);
  assert.ok(Date.now() - t0 < 4000, "fermato entro pochi secondi");
});

test("runCli: la cartella del binario è in testa al PATH del figlio", async () => {
  const bin = join(dir, "showpath");
  writeFileSync(bin, `#!${process.execPath}\nprocess.stdout.write(process.env.PATH);\n`);
  chmodSync(bin, 0o755);
  const run = await runCli({ bin, args: [], env: { PATH: "/usr/bin" }, stdin: "", timeoutMs: 5000, unavailable } as any);
  assert.equal(run.out.split(":")[0], dir);
});
