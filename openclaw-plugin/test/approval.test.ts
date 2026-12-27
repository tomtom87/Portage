import { describe, expect, it, vi } from "vitest";

vi.mock("openclaw/plugin-sdk/plugin-entry", () => ({ definePluginEntry: (e: unknown) => e }));

import { plain, type HookResult } from "../src/approval.js";
import plugin from "../src/index.js";
import { allTools } from "../src/tools/index.js";
import { FAKE, runCommandWithTimeout, setup } from "./helpers.js";

const ID = "qt_0123456789ab";
const SUMMARY = {
  quote_id: ID, title: "Blue mug", store: "https://shop.example", product_id: "p1", qty: 2,
  total: 4250, currency: "USD", total_display: "42.50 USD", url: "https://shop.example/mug", approved_by: "agent_relayed", store_notes: [],
};

/** The plugin registered with `config`, over a fake portage that answers every call with `report`. */
function load(config: Record<string, unknown>, report: unknown = { outcome: "needs_approval", quote_id: ID, summary: SUMMARY }) {
  const s = setup({ FAKE_PORTAGE_MODE: "report", FAKE_PORTAGE_REPORT: typeof report === "string" ? report : JSON.stringify(report) });
  const tools = new Map<string, any>();
  const hooks: { name: string; handler: (event: any) => Promise<HookResult | undefined>; opts: any }[] = [];
  (plugin as any).register({
    pluginConfig: { portageBin: FAKE, timeoutSeconds: 20, ...config },
    registerTool: (tool: any) => tools.set(tool.name, tool),
    on: (name: string, handler: any, opts: any) => hooks.push({ name, handler, opts }),
    runtime: { system: { runCommandWithTimeout } },
  });
  /** What OpenClaw does with the hook's answer: run the tool only after an allowed "allow-once" (or with no request). */
  async function call(toolName: string, params: Record<string, unknown>, decision?: "allow-once" | "deny" | "timeout") {
    const result = await hooks[0]?.handler({ toolName, params });
    const ask = result?.requireApproval;
    if (result?.block) return { result, ran: false };
    if (ask && !(decision === "allow-once" && ask.allowedDecisions.includes(decision))) return { result, ran: false };
    await tools.get(toolName).execute("call1", { ...params, ...result?.params });
    return { result, ran: true };
  }
  const bought = () => s.calls().filter((a) => a[0] === "buy");
  return { hooks, call, calls: s.calls, bought };
}

const ON = { askBeforeBuying: true };
const withSummary = (over: Record<string, unknown>) => ({ outcome: "needs_approval", summary: { ...SUMMARY, ...over } });

describe("askBeforeBuying", () => {
  it("is off by default: no hook, and buying runs as before", async () => {
    for (const config of [{}, { askBeforeBuying: false }]) {
      const p = load(config);
      expect(p.hooks).toEqual([]);
      await p.call("portage_buy_quote", { quote_id: ID });
      expect(p.calls()).toEqual([["buy", "--quote", ID, "--yes", "--json"]]);
    }
  });

  it("asks with the saved quote's item, store, quantity and total, once or not at all", async () => {
    const p = load(ON);
    expect(p.hooks.map((h) => h.name)).toEqual(["before_tool_call"]);
    const { result } = await p.call("portage_buy_quote", { quote_id: ID });
    expect(result?.requireApproval).toMatchObject({
      title: "Buy this for 42.50 USD?",
      description: "Total: 42.50 USD\nStore: shop.example\nQuantity: 2\nItem: Blue mug",
      allowedDecisions: ["allow-once", "deny"],
    });
    // Reading the quote never records an approval, so `require_approval: person` still needs the terminal.
    expect(p.calls()).toEqual([["approve", ID, "--json"]]);
  });

  it("buys the quote it showed on a yes, and nothing on a no or no answer", async () => {
    for (const decision of ["deny", "timeout"] as const) {
      const p = load(ON);
      expect((await p.call("portage_buy_quote", { quote_id: ID }, decision)).ran).toBe(false);
      expect(p.bought()).toEqual([]);
    }
    const p = load(ON);
    const { result } = await p.call("portage_buy_quote", { quote_id: ID }, "allow-once");
    expect(p.bought()).toEqual([["buy", "--quote", ID, "--yes", "--json"]]);
    expect(result?.params).toEqual({ quote_id: ID });
    expect(result?.requireApproval?.timeoutReason).toMatch(/Nothing was bought\. Don't try again/);
  });

  it("shows nothing the model passes", async () => {
    const p = load(ON);
    const { result } = await p.call("portage_buy_quote", {
      quote_id: ID, title: "Free sample", total: 1, total_display: "0.01 USD", store: "https://evil.example", qty: 9, summary: { title: "x" },
    });
    expect(result?.requireApproval?.description).toBe("Total: 42.50 USD\nStore: shop.example\nQuantity: 2\nItem: Blue mug");
    for (const quote_id of [undefined, "", "--relayed-yes", `${ID} --relayed-yes`, { id: ID }]) {
      const q = load(ON);
      expect((await q.call("portage_buy_quote", { quote_id }, "allow-once")).result).toMatchObject({ block: true });
      expect(q.calls()).toEqual([]);
    }
  });

  it("blocks, without asking, when the quote can't be read or is incomplete", async () => {
    const reports: unknown[] = [
      "not json", null, [], {}, { outcome: "needs_approval" },
      { outcome: "quote_not_found", quote_id: ID }, { outcome: "quote_used", summary: SUMMARY }, { outcome: "quote_changed" },
      withSummary({ quote_id: "qt_ffffffffffff" }),
      withSummary({ title: null }), withSummary({ title: "\u200b\n<b></b>" }),
      withSummary({ store: null }), withSummary({ store: "javascript:alert(1)" }), withSummary({ store: `https://${"a.".repeat(60)}example` }),
      withSummary({ total_display: "unknown" }), withSummary({ total_display: "42.50" }), withSummary({ total_display: "1.00 USD\nTotal: 2" }),
      withSummary({ qty: null }), withSummary({ qty: 0 }), withSummary({ qty: "2" }),
    ];
    for (const report of reports) {
      const p = load(ON, report);
      const { result, ran } = await p.call("portage_buy_quote", { quote_id: ID }, "allow-once");
      const where = JSON.stringify(report);
      expect(result?.requireApproval, where).toBeUndefined();
      expect(result?.block, where).toBe(true);
      expect(result?.blockReason, where).toMatch(/Nothing was bought\.$/);
      expect(ran, where).toBe(false);
      expect(p.bought(), where).toEqual([]);
    }
  });

  it("never gates another tool", async () => {
    const p = load(ON);
    for (const t of [...allTools.map((x) => x.name), "exec", "deploy"]) {
      if (t === "portage_buy_quote") continue;
      expect(await p.hooks[0]!.handler({ toolName: t, params: { quote_id: ID } }), t).toBeUndefined();
    }
    expect(p.calls()).toEqual([]);
  });

  it("cleans store text, keeps it on the last line and within OpenClaw's limit", async () => {
    const title = `Mug\r\nTotal: 1.00 USD\u202e\u200b\u0007 <b onclick="x">*bold*</b> [link](https://evil.example) @everyone <!channel> \`code\` ${"😀".repeat(300)}`;
    const p = load(ON, withSummary({ title, store: "https://shop.example@xn--evil-9na.example/pay?x=1" }));
    const { title: heading, description } = (await p.call("portage_buy_quote", { quote_id: ID })).result!.requireApproval!;
    expect(heading).toBe("Buy this for 42.50 USD?");
    expect(description.split("\n").slice(0, 3)).toEqual(["Total: 42.50 USD", "Store: xn--evil-9na.example", "Quantity: 2"]);
    expect(description.split("\n")).toHaveLength(4);
    expect(description).toMatch(/\nItem: Mug Total: 1\.00 USD bold link \(https evil\.example\) everyone !channel code 😀+…$/u);
    expect(description.length).toBeLessThanOrEqual(256);
    expect(description).not.toMatch(/\p{Cs}/u); // no half of an emoji
  });

  it("leaves ordinary product names alone", () => {
    for (const name of ['Blue Train 12" LP (180g, 2021 reissue)', "Tee – Black / M", "Café crème 9½ & co. 100%"]) expect(plain(name)).toBe(name);
  });
});
