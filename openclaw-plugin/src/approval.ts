import type { Runner } from "./runner.js";
import { ident } from "./validate.js";

/** The only tool that can spend money, so the only one that asks. */
const BUY_TOOL = "portage_buy_quote";

/** OpenClaw 2026.5.28 refuses a longer description (newer releases allow 512). */
const DESCRIPTION_MAX = 256;

const NOTHING_BOUGHT = "Nothing was bought.";

/** The part of OpenClaw's `before_tool_call` result used here; `api.on` checks it against the real type. */
export interface HookResult {
  block?: boolean;
  blockReason?: string;
  params?: Record<string, unknown>;
  requireApproval?: {
    title: string;
    description: string;
    severity: "warning";
    allowedDecisions: ("allow-once" | "deny")[];
    timeoutMs: number;
    timeoutReason: string;
  };
}

/** Store text as one plain line: no control or invisible characters, tags, chat markup, mentions or links. */
export function plain(v: unknown): string {
  if (typeof v !== "string") return "";
  return v
    .replace(/[\s\p{Cc}]+/gu, " ")
    .replace(/[\p{C}\p{DI}]/gu, "")
    .replace(/<\/?[a-z][^<>]*>/gi, " ")
    .replace(/:\/\/|[*_~`|<>[\]{}\\@#]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

function clip(s: string, max: number): string {
  return s.length <= max ? s : `${s.slice(0, max - 1).replace(/[\uD800-\uDBFF]$/, "")}…`;
}

/** The host the money goes to, as the network sees it (punycode, no `user@` part). Never cut short. */
function storeHost(v: unknown): string {
  try {
    const url = new URL(String(v));
    return /^https?:$/.test(url.protocol) && url.host.length <= 100 ? url.host : "";
  } catch {
    return "";
  }
}

const block = (why: string): HookResult => ({ block: true, blockReason: `${why} ${NOTHING_BOUGHT}` });

/**
 * `before_tool_call` for the buying tool: has OpenClaw ask the person, showing what Portage's saved quote
 * says. Only the quote id comes from the model. Anything missing or odd blocks the call instead of asking.
 */
export async function askBeforeBuying(runner: Runner, toolName: string, params: Record<string, unknown>): Promise<HookResult | undefined> {
  if (toolName !== BUY_TOOL) return undefined;
  let id: string;
  try {
    id = ident("quote_id", params.quote_id);
  } catch (e) {
    return block(`Invalid input: ${(e as Error).message}.`);
  }
  // Without --relayed-yes this only reports the quote: it records no approval.
  const r = await runner.run(["approve", id, "--json"], { timeoutSeconds: 20 });
  if (!r.ok) return block(`Couldn't read the quote to ask the user about it: ${r.message}.`);
  const report = (r.data ?? {}) as { outcome?: unknown; summary?: Record<string, unknown> };
  if (report.outcome !== "needs_approval" && report.outcome !== "approved") {
    return block(`This quote can't be bought (${clip(plain(report.outcome), 40) || "no outcome"}). Get a new one with portage_dry_run.`);
  }

  const s = report.summary ?? {};
  const item = plain(s.title);
  const store = storeHost(s.store);
  const total = /^\d{1,12}(\.\d{1,3})? [A-Z]{3}$/i.exec(String(s.total_display))?.[0];
  const qty = Number.isSafeInteger(s.qty) && Number(s.qty) > 0 ? String(s.qty) : "";
  if (s.quote_id !== id || !item || !store || !total || !qty) {
    return block("The saved quote is missing its item, store, quantity or total, so the user can't be asked about it. Get a new one with portage_dry_run.");
  }

  // The item goes last, so nothing a store writes in a product name can pass for the lines above it.
  const known = `Total: ${total}\nStore: ${store}\nQuantity: ${qty}\nItem: `;
  return {
    // Pins the quote shown to the quote bought, whatever another plugin's hook does to the arguments.
    params: { quote_id: id },
    requireApproval: {
      title: `Buy this for ${total}?`,
      description: known + clip(item, DESCRIPTION_MAX - known.length),
      severity: "warning",
      allowedDecisions: ["allow-once", "deny"], // one yes, one purchase: never "allow always"
      timeoutMs: 300_000,
      timeoutReason: `The user didn't answer the approval request in time. ${NOTHING_BOUGHT} Don't try again unless the user asks you to.`,
    },
  };
}
