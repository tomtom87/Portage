import { Type } from "typebox";
import { httpUrl, ident, oneOf, opt, posNum, str, token, InputError } from "../validate.js";
import { watchOutput } from "./outputs.js";
import { LONG_TIMEOUT_SECONDS, UNTRUSTED, type ToolSpec } from "./types.js";

const ACTIONS = ["add", "check", "list", "remove"] as const;
type Action = (typeof ACTIONS)[number];

/** The params each `portage watch` subcommand takes. */
const PARAMS: Record<Action, readonly string[]> = {
  add: ["offer", "query", "store", "product_id", "target", "currency"],
  check: ["watch_id"],
  list: [],
  remove: ["watch_id"],
};

function currency(v: unknown): string {
  const s = str("currency", v);
  if (!/^[A-Za-z]{3}$/.test(s)) throw new InputError("currency must be a three-letter code such as USD");
  return s;
}

/** `--offer REF`, or `--query Q --currency CUR [--store URL [--product-id ID]]`, plus `--target N`. */
function targetArgs(p: Record<string, unknown>): string[] {
  const given = (k: string) => p[k] !== undefined;
  if (!given("target")) throw new InputError("add needs target");
  if (given("offer") && ["query", "store", "product_id"].some(given)) {
    throw new InputError("give either offer, or query with currency, not both");
  }
  if (!given("offer") && !(given("query") && given("currency"))) throw new InputError("add needs offer, or query with currency");
  if (given("product_id") && !given("store")) throw new InputError("product_id needs store");

  const a = given("offer") ? ["--offer", ident("offer", p.offer)] : ["--query", str("query", p.query)];
  if (given("store")) a.push("--store", httpUrl("store", p.store));
  if (given("product_id")) a.push("--product-id", token("product_id", p.product_id));
  opt(a, "--target", posNum("target", p.target));
  if (given("currency")) a.push("--currency", currency(p.currency));
  return a;
}

export const watchTools: ToolSpec[] = [
  {
    name: "portage_watch",
    optional: true,
    sideEffecting: true,
    description: `Save what the user wants to pay for something, and look later whether a store got there (needs portage-cli 0.21.0). It never buys, quotes or approves. action add saves a watch: agree the item and target with the user, then give target with an offer (an of_... ref from portage_find), or with query and currency, plus store, and product_id for one item or size; without store the cheapest match anywhere counts, which can be the wrong thing. check looks prices up live, once: every active watch, or only watch_id. Nothing checks by itself, so schedule check once a day with OpenClaw's own scheduler. list shows saved watches. remove deletes one: only when the user asks. add and remove return the watch; list returns watches[]; check returns hits and watches[], each with an outcome. Only hit is a price drop: tell the user title, store, amount (minor units, before shipping and tax) and url. A watch ends after its hit; a hit with notify_error stays on. Any other outcome is not a drop, and not_found doesn't mean sold out; if misses reaches 3, say the price can't be seen and why (message). A hit is not approval to buy: if the user wants it, pass its offer_ref to portage_dry_run and start there. check also sends the user's own notifications if they set any up. ${UNTRUSTED}`,
    parameters: Type.Object({
      action: Type.Union(ACTIONS.map((a) => Type.Literal(a)), { description: "What to do." }),
      offer: Type.Optional(Type.String({ description: "add: offer ref to watch, e.g. of_1a2b3c. Not with query, store or product_id." })),
      query: Type.Optional(Type.String({ description: "add: what to look for, when there is no offer; with currency." })),
      store: Type.Optional(Type.String({ description: "add: only at this store URL (http or https); with query." })),
      product_id: Type.Optional(Type.String({ description: "add: only this product, or this variant (size, colour); with store." })),
      target: Type.Optional(
        Type.Number({ exclusiveMinimum: 0, description: "add: the most the user would pay, in major units (45.5 = 45.50)." }),
      ),
      currency: Type.Optional(
        Type.String({ description: "add: the currency the store charges in, e.g. USD. Needed with query; an offer brings its own." }),
      ),
      watch_id: Type.Optional(Type.String({ description: "check or remove: the watch's id, e.g. w_1a2b3c4d." })),
    }),
    outputSchema: watchOutput,
    buildArgs(p) {
      const action = oneOf("action", p.action, ACTIONS);
      if (!action) throw new InputError(`action must be one of: ${ACTIONS.join(", ")}`);
      const stray = Object.values(PARAMS).flat().filter((k) => p[k] !== undefined && !PARAMS[action].includes(k));
      if (stray.length > 0) throw new InputError(`${action} does not take ${[...new Set(stray)].join(", ")}`);
      if (action === "remove" && p.watch_id === undefined) throw new InputError("remove needs watch_id");

      const a = ["watch", action, ...(action === "add" ? targetArgs(p) : [])];
      if (p.watch_id !== undefined) a.push(ident("watch_id", p.watch_id));
      return [...a, "--json"];
    },
    // Up to 50 watches, each a live search.
    timeoutFor: (p) => (p.action === "check" && p.watch_id === undefined ? LONG_TIMEOUT_SECONDS : undefined),
  },
];
