import { Value } from "typebox/value";
import { describe, expect, it } from "vitest";
import { allTools } from "../src/tools/index.js";

/** Canned CLI-shaped reports (and the plugin's own error shape) every output schema must accept. */
const SAMPLES: unknown[] = [
  { ok: true, argv: ["find"] },
  { error: "invalid input: query must be a string" },
  {},
  { search_id: "se_0123456789ab", offers: [{ offer_ref: "of_1a2b3c", store: "shop.example", product_id: "1", title: "Mug", amount: 1200, currency: "USD", checkout: "ucp", url: "https://shop.example/p/1", product: { media: [] } }] },
  { offers: [], warnings: ["x"] },
  { verdict: "automated", next_step: null, native_ucp: true, adapter: { gem: null, installed: false, missing_env: [] }, webmcp: { status: "skipped", tools: [] } },
  { outcome: "dry_run", quote_id: "qt_0123456789ab", total: 2400, currency: "USD", checkout_mismatch: false, warnings: [], decisions: { escalation: null } },
  { outcome: "needs_approval", quote_id: "qt_0123456789ab", summary: { title: "Mug", store: "shop.example", qty: 2, total: 2400, total_display: "24.00", currency: "USD", url: "https://shop.example/p/1", approved_by: null } },
  { outcome: "needs_pick", search_id: "se_0123456789ab", choices: [{ ref: "of_1a2b3c", label: "Mug", url: "https://shop.example" }, { ref: "compare", label: "Compare", url: null }] },
  { outcome: "quote_changed", quoted_total: 2400, current_total: 2600, checkout_url: null },
  { verdict: "automated", store_signals: { notes: ["Registered 12 days ago."], payee: { status: "first_seen" }, reviews: { status: "not_configured" }, lookalike_of: null } },
  { outcome: "dry_run", quote_id: "qt_0123456789ab", store_signals: { notes: [] }, check_held: true, warnings: ["acme held it"], decisions: { checks: { proceed: false, reason: "check_held", check: "acme", error: "x" } } },
  { outcome: "untrusted_connection", checkout_url: null, message: "The certificate didn't check out." },
  { outcome: "purchased", warnings: ["The store's final total is 52.50 USD, 2.50 USD more; the approved total was 50.00 USD."] },
  { outcome: "purchased", checkout: true, browse: false, handoff: { url: "u", opened: true, handoff_target: "default" } },
  { status: "needs_approval", needs_approval: true },
  { checks: [{ name: "shipping", ok: true }], ok: false },
  { url: "https://shop.example", native_ucp: null, platform: "Shopify", recommended_gem: "portage-ucp-shopify", handoff_only: false, adapter: null, webmcp: { status: "skipped", tools: [], reason: "x" }, live_probe: { status: "ok" }, verdict: "automated", next_step: "Run portage buy.", index_hint: "portage index add https://shop.example --crawl" },
  { query: "mug", search_id: "se_0123456789ab", candidates: ["https://shop.example"], stores: [{ origin: "https://shop.example", source: null, checkout: true, handoff_only: false }], offers: [{ offer_ref: "of_1a2b3c", match: "likely", store_host: "shop.example", identity_values: { barcodes: [], sku: null } }], message: "Found 1 offer(s)." },
  { url: "https://s.example", query: "MOQ?", ids: ["a"], outcome: "answered", answer: { plain: "10 units." }, links: [{ title: "Terms", url: "https://s.example/t" }], conversation: { id: "c1", expires_at: null }, messages: [{ type: "info", code: "operation_not_performed" }], message: null },
  { url: "https://s.example", query: "q", ids: [], outcome: "not_offered", answer: null, links: [], conversation: null, messages: [], message: "This store doesn't offer ask." },
  { purchases: [{ url: "https://shop.example", query: "mug", outcome: "purchased", source: null, checkout_id: "c1", checkout_status: "completed", checkout_url: null, total: 2400, currency: "USD", items: [{ id: "1", title: "Mug", quantity: 2 }], message: "ok", at: 1790000000 }], searches: [] },
  { purchases: [], searches: [{ search_id: "se_0123456789ab", query: "mug", url: null, offer_count: 1, message: "m", offers: [{ offer_ref: "of_1a2b3c", found_at: 1790000000 }], at: 1790000000 }, { query: "old", offer_count: 0, message: "m", at: 1 }] },
  { id: "w_1a2b3c4d", query: "mug", store: null, product_id: null, target: 2000, currency: "USD", status: "active", misses: 0, created_at: 1790000000 },
  { watches: [] },
  { hits: 1, watches: [{ id: "w_1a2b3c4d", outcome: "hit", query: "mug", target: 2000, currency: "USD", amount: 1800, offer_ref: "of_1a2b3c", misses: 0 }] },
];

/** `doctor --json` prints a bare array of findings. */
const DOCTOR_FINDINGS = [
  [],
  [{ check: "seller", message: "Seller checks skipped", level: "info" }, { check: "env_file", message: "Loaded ~/.portage/.env", level: "info", details: { path: "/p", mode: "600" } }],
];

describe("output schemas", () => {
  const withSchema = allTools.filter((t) => t.outputSchema);

  it("covers find, find_store, check, ask, compare, doctor, history, pick, dry_run, approve, buy_quote, handoff and watch", () => {
    expect(withSchema.map((t) => t.name).sort()).toEqual(
      ["portage_approve", "portage_ask", "portage_buy_quote", "portage_check", "portage_compare", "portage_doctor", "portage_dry_run",
        "portage_find", "portage_find_store", "portage_handoff", "portage_history", "portage_pick", "portage_watch"].sort(),
    );
  });

  for (const t of withSchema) {
    it(`${t.name} accepts every sample report and the error shape`, () => {
      for (const sample of SAMPLES) expect(Value.Check(t.outputSchema!, sample), JSON.stringify(sample)).toBe(true);
    });
    if (t.name === "portage_doctor") continue;
    it(`${t.name} is a top-level object that allows extra fields`, () => {
      expect((t.outputSchema as any).type).toBe("object");
      expect((t.outputSchema as any).additionalProperties).toBe(true);
    });
  }

  it("portage_doctor accepts the CLI's bare findings array as well as the error shape", () => {
    const schema = withSchema.find((t) => t.name === "portage_doctor")!.outputSchema!;
    for (const sample of DOCTOR_FINDINGS) expect(Value.Check(schema, sample), JSON.stringify(sample)).toBe(true);
    expect(Value.Check(schema, { error: "x" })).toBe(true);
  });
});
