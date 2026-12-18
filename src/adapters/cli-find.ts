// Ricerca di una CLI installata (senza dipendenze dal resto del motore: la usa anche config.ts).
import { accessSync, constants, readdirSync, statSync } from "node:fs";
import { homedir } from "node:os";
import { delimiter, join } from "node:path";

/** Binari delle CLI in abbonamento, per tipo di voce. */
export const CLI_BINS = { "claude-cli": "claude", "codex-cli": "codex", "copilot-cli": "copilot" } as const;
export type CliKind = keyof typeof CLI_BINS;

/**
 * Cartelle dove cercare una CLI oltre al PATH (che l'app prende dalla shell di login): installazioni con
 * Homebrew, npm globale, ~/.local/bin, Volta, Bun e nvm. Lo stesso elenco di riserva usato per `node`.
 */
function fallbackDirs(): string[] {
  const home = homedir();
  const dirs = [join(home, ".local", "bin"), "/opt/homebrew/bin", "/usr/local/bin", join(home, ".npm-global", "bin"),
    join(home, ".volta", "bin"), join(home, ".bun", "bin")];
  try {
    const nvm = join(home, ".nvm", "versions", "node");
    for (const v of readdirSync(nvm).sort().reverse()) dirs.push(join(nvm, v, "bin"));
  } catch { /* nvm assente */ }
  return dirs;
}

const found = new Map<string, { at: number; path: string | undefined }>();
/** Una CLI installata dopo l'avvio del motore si vede entro un minuto. */
const FIND_TTL_MS = 60_000;

/** Percorso assoluto di una CLI (prima nel PATH, poi nelle cartelle di riserva), o undefined se non è installata. */
export function findCli(name: string): string | undefined {
  const hit = found.get(name);
  if (hit && Date.now() - hit.at < FIND_TTL_MS) return hit.path;
  let path: string | undefined;
  for (const dir of [...(process.env.PATH ?? "").split(delimiter), ...fallbackDirs()]) {
    if (!dir) continue;
    const p = join(dir, name);
    try {
      if (!statSync(p).isFile()) continue;
      accessSync(p, constants.X_OK);
      path = p;
      break;
    } catch { /* non c'è o non è eseguibile */ }
  }
  found.set(name, { at: Date.now(), path });
  return path;
}

