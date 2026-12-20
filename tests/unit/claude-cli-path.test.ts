// La voce Claude parte dal percorso che trova cli-find.ts (lo stesso di /api/cli e della disponibilità), anche
// quando `claude` è solo in una cartella di riserva e non nel PATH. Finta `claude` in ~/.local/bin di una HOME
// temporanea; il test si ferma se trova una claude diversa dalla finta, così quella vera non parte mai.
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, mkdirSync, rmSync, writeFileSync, chmodSync, existsSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const home = mkdtempSync(join(tmpdir(), "council-unit-claude-path-"));
const bin = join(home, ".local", "bin");
mkdirSync(bin, { recursive: true });
const marker = join(home, "partita");
writeFileSync(join(bin, "claude"), `#!${process.execPath}
require("node:fs").writeFileSync(${JSON.stringify(marker)}, "1");
process.stdin.resume();
process.stdin.on("end", () => {
  process.stdout.write(JSON.stringify({ type: "result", is_error: false, result: "Risposta dalla cartella di riserva." }) + "\\n");
});
`);
chmodSync(join(bin, "claude"), 0o755);
process.env.HOME = home;
process.env.COUNCIL_DATA = home;
// PATH senza claude: solo cartelle di sistema (lì claude non si installa).
process.env.PATH = "/usr/bin:/bin";
const { findCli } = await import("../../src/adapters/cli-find.ts");
const { chatClaude } = await import("../../src/adapters/claude-cli.ts");
test.after(() => rmSync(home, { recursive: true, force: true }));

test("claude solo in ~/.local/bin: la voce usa quel percorso, non \`claude\` dal PATH", async (t) => {
  const found = findCli("claude");
  if (found !== join(bin, "claude")) return t.skip(`trovata un'altra claude (${found}): non la avvio`);
  const r = await chatClaude("sonnet", { system: "s", user: "u" });
  assert.equal(existsSync(marker), true, "la finta claude non è partita");
  assert.match(r.text, /cartella di riserva/);
});
