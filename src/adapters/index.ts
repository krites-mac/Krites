import { config, type ModelDef } from "../config.ts";
import { modelsToTry, promote, demote } from "../health.ts";
import { chatClaude } from "./claude-cli.ts";
import { chatCodex } from "./codex-cli.ts";
import { chatCopilot } from "./copilot-cli.ts";
import { chatOpenAI } from "./openai-compat.ts";
import type { ChatRequest, ChatResult } from "./types.ts";

export type { ChatRequest, ChatResult } from "./types.ts";

export async function chat(m: ModelDef, req: ChatRequest): Promise<ChatResult> {
  if (m.kind === "claude-cli") return chatClaude(m.model, req);
  if (m.kind === "codex-cli") return chatCodex(m.model, req);
  if (m.kind === "copilot-cli") return chatCopilot(m.model, req);
  const p = m.provider ? config.providers[m.provider] : undefined;
  if (!p) throw new Error(`provider "${m.provider}" non definito in models.json`);
  // Catena della voce: il modello che rispondeva al controllo d'avvio, poi le altre varianti.
  const list = await modelsToTry(m);
  if (list.length === 0) throw new Error("nessun modello disponibile per questa voce");
  // Chi riceve le immagini vere lo decide `imagesFor` per modello (Gemini, Qwen 3.8 27B su Groq; Claude è sopra,
  // con `claudeImages`); gli altri restano col testo OCR dell'allegato.
  const r = await chatOpenAI(p, list, { ...req, onModelFail: (model) => demote(m.id, model) });
  const replaced = r.model && r.model !== list[0] ? list[0] : undefined;
  // Ha risposto una riserva: la voce resta su di lei (niente nuova attesa del timeout al round dopo).
  if (replaced && r.model) promote(m.id, r.model, list.slice(0, list.indexOf(r.model)));
  return { ...r, replaced };
}
