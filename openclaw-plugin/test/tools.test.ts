import { describe, expect, it } from "vitest";
import { runTool } from "../src/execute.js";
import { allTools } from "../src/tools/index.js";
import { setup } from "./helpers.js";

const tool = (n: string) => allTools.find((t) => t.name === n)!;
const args = (n: string, p: Record<string, unknown> = {}) => tool(n).buildArgs(p);

describe("argument building", () => {
  it("covers exactly the 14 read-only tools (on by default) and the 11 optional ones", () => {
    const readonly = [
      "portage_doctor", "portage_find", "portage_find_store", "portage_check", "portage_ask", "portage_compare",
      "portage_index_search", "portage_index_show", "portage_index_sources", "portage_history",
      "portage_orders_reconcile", "portage_policy_show", "portage_payment_list", "portage_browser_profile_status",
    ];
    const optional = [
      "portage_pick", "portage_dry_run", "portage_approve", "portage_buy_quote", "portage_handoff",
      "portage_index_add", "portage_index_remove", "portage_index_build", "portage_index_refresh",
      "portage_browser_import", "portage_watch",
    ];
    expect(allTools).toHaveLength(25);
    expect(allTools.filter((t) => !t.optional).map((t) => t.name).sort()).toEqual([...readonly].sort());
    expect(allTools.filter((t) => t.optional).map((t) => t.name).sort()).toEqual([...optional].sort());
  });

  it("builds each command", () => {
    expect(args("portage_doctor")).toEqual(["doctor", "--json"]);
    expect(args("portage_find", { query: "red mug", max_price: 20, limit: 5 })).toEqual(
      ["find", "--query", "red mug", "--max-price", "20", "--limit", "5", "--json"],
    );
    expect(args("portage_find_store", { store: "https://shop.example", query: "mug", max_price: 9.5 })).toEqual(
      ["find", "--store", "https://shop.example", "--query", "mug", "--max-price", "9.5", "--json"],
    );
    expect(args("portage_check", { url: "https://shop.example" })).toEqual(["check", "https://shop.example", "--json"]);
    expect(args("portage_ask", { url: "https://shop.example", question: "MOQ for 10 units?" })).toEqual(
      ["ask", "https://shop.example", "MOQ for 10 units?", "--json"],
    );
    expect(args("portage_ask", { url: "https://shop.example", question: "Lead time?", product_ids: ["a-1", "gid://x/1"], conversation_id: "c1" })).toEqual(
      ["ask", "https://shop.example", "Lead time?", "--product-id", "a-1", "--product-id", "gid://x/1", "--conversation", "c1", "--json"],
    );
    expect(args("portage_compare", { url: "http://s.example/p", product_id: "42", ids: ["a", "b"], results: 3 })).toEqual(
      ["compare", "http://s.example/p", "--product-id", "42", "--id", "a", "--id", "b", "--results", "3", "--json"],
    );
    expect(args("portage_index_search", { query: "lamp", category: "home", store: "x.com", limit: 4 })).toEqual(
      ["index", "search", "lamp", "--category", "home", "--store", "x.com", "--limit", "4", "--json"],
    );
    expect(args("portage_index_show")).toEqual(["index", "show", "--json"]);
    expect(args("portage_index_show", { view: "products", page: 2, per_page: 10 })).toEqual(
      ["index", "show", "--products", "--page", "2", "--per-page", "10", "--json"],
    );
    expect(args("portage_index_show", { view: "stores" })).toEqual(["index", "show", "--stores", "--json"]);
    expect(args("portage_index_sources")).toEqual(["index", "sources", "--json"]);
    expect(args("portage_history")).toEqual(["history", "list", "--json"]);
    expect(args("portage_history", { kind: "purchases", limit: 3 })).toEqual(["history", "list", "--purchases", "--limit", "3", "--json"]);
    expect(args("portage_orders_reconcile")).toEqual(["orders", "reconcile", "--json"]);
    expect(args("portage_orders_reconcile", { checkout: "c_1" })).toEqual(["orders", "reconcile", "--checkout", "c_1", "--json"]);
    expect(args("portage_orders_reconcile", { order_id: "o_1" })).toEqual(["orders", "status", "o_1", "--json"]);
    expect(args("portage_orders_reconcile", { pending_payment: "c_1" })).toEqual(["orders", "status", "--checkout", "c_1", "--json"]);
    expect(() => args("portage_orders_reconcile", { order_id: "o_1", checkout: "c_1" })).toThrow(/at most one/);
    expect(args("portage_find", { query: "lp", secondhand: true })).toEqual(["find", "--query", "lp", "--secondhand", "--json"]);
    expect(args("portage_find", { query: "lp", secondhand: false })).toEqual(["find", "--query", "lp", "--json"]);
    expect(args("portage_policy_show")).toEqual(["policy", "show", "--json"]);
    expect(args("portage_payment_list")).toEqual(["payment", "list", "--json"]);
    expect(args("portage_browser_profile_status")).toEqual(["browser", "profile", "status", "--json"]);
  });

  it("rejects invalid values", () => {
    expect(() => args("portage_find", { query: "" })).toThrow();
    expect(() => args("portage_find", { query: "x", limit: 0 })).toThrow(/positive/);
    expect(() => args("portage_find", { query: "x", limit: 1.5 })).toThrow();
    expect(() => args("portage_find", { query: "x", max_price: -1 })).toThrow();
    expect(() => args("portage_find", { query: "x", max_price: "5" })).toThrow();
    expect(() => args("portage_find", { query: 5 })).toThrow();
    expect(() => args("portage_find_store", { store: "ftp://x.com", query: "a" })).toThrow(/http/);
    expect(() => args("portage_find_store", { store: "file:///etc/passwd", query: "a" })).toThrow();
    expect(() => args("portage_find_store", { store: "javascript:alert(1)", query: "a" })).toThrow();
    expect(() => args("portage_check", { url: "not a url" })).toThrow();
    expect(() => args("portage_index_show", { view: "products", page: -2 })).toThrow();
    expect(() => args("portage_index_show", { page: 1 })).toThrow(/products/);
    expect(() => args("portage_index_show", { view: "all" })).toThrow();
    expect(() => args("portage_history", { kind: "everything" })).toThrow();
    expect(() => args("portage_compare", { url: "https://s.example", product_id: "1", ids: "a" })).toThrow();
    expect(() => args("portage_ask", { url: "not a url", question: "q" })).toThrow();
    expect(() => args("portage_ask", { url: "https://s.example", question: "q", product_ids: "a" })).toThrow();
    expect(() => args("portage_ask", { url: "https://s.example", question: "q", product_ids: ["a b"] })).toThrow(/spaces/);
    expect(() => args("portage_ask", { url: "https://s.example", question: "q", product_ids: Array(21).fill("a") })).toThrow(/too many/);
  });
});

describe("portage_watch", () => {
  const watch = (p: Record<string, unknown>) => args("portage_watch", p);
  const byQuery = { action: "add", query: "red mug", target: 45.5, currency: "USD" };

  it("builds each action", () => {
    expect(watch({ action: "add", offer: "of_1a2b3c", target: 20 })).toEqual(["watch", "add", "--offer", "of_1a2b3c", "--target", "20", "--json"]);
    expect(watch(byQuery)).toEqual(["watch", "add", "--query", "red mug", "--target", "45.5", "--currency", "USD", "--json"]);
    expect(watch({ ...byQuery, store: "https://s.example", product_id: "gid://x/1" })).toEqual(
      ["watch", "add", "--query", "red mug", "--store", "https://s.example", "--product-id", "gid://x/1", "--target", "45.5", "--currency", "USD", "--json"],
    );
    expect(watch({ action: "check" })).toEqual(["watch", "check", "--json"]);
    expect(watch({ action: "check", watch_id: "w_1a2b3c4d" })).toEqual(["watch", "check", "w_1a2b3c4d", "--json"]);
    expect(watch({ action: "list" })).toEqual(["watch", "list", "--json"]);
    expect(watch({ action: "remove", watch_id: "w_1a2b3c4d" })).toEqual(["watch", "remove", "w_1a2b3c4d", "--json"]);
  });

  it("refuses a missing or unknown action, and params the action doesn't take", () => {
    expect(() => watch({})).toThrow(/action must be one of/);
    expect(() => watch({ action: "buy" })).toThrow(/action must be one of/);
    expect(() => watch({ action: "list", watch_id: "w_1" })).toThrow(/list does not take watch_id/);
    expect(() => watch({ action: "check", offer: "of_1" })).toThrow(/check does not take offer/);
    expect(() => watch({ ...byQuery, watch_id: "w_1" })).toThrow(/add does not take watch_id/);
    expect(() => watch({ action: "remove" })).toThrow(/needs watch_id/);
  });

  it("refuses an add that doesn't name one item, a target and its currency", () => {
    expect(() => watch({ action: "add", offer: "of_1" })).toThrow(/needs target/);
    expect(() => watch({ action: "add", target: 5 })).toThrow(/needs offer, or query/);
    expect(() => watch({ ...byQuery, currency: undefined })).toThrow(/needs offer, or query/);
    expect(() => watch({ ...byQuery, offer: "of_1" })).toThrow(/not both/);
    expect(() => watch({ ...byQuery, product_id: "1" })).toThrow(/needs store/);
    expect(() => watch({ ...byQuery, store: "ftp://s.example" })).toThrow(/http/);
    for (const target of [0, -1, "5", null, NaN]) expect(() => watch({ ...byQuery, target })).toThrow(/positive number/);
    for (const currency of ["US", "USDT", "$", "U D"]) expect(() => watch({ ...byQuery, currency })).toThrow(/three-letter/);
  });

  it("gives a check of every watch the long timeout, and nothing else", () => {
    const timeout = (p: Record<string, unknown>) => tool("portage_watch").timeoutFor!(p);
    expect(timeout({ action: "check" })).toBe(1800);
    expect(timeout({ action: "check", watch_id: "w_1" })).toBeUndefined();
    expect(timeout({ action: "list" })).toBeUndefined();
  });
});

describe("flag injection", () => {
  const flagish = ["--yes", "-y", "--relayed-yes", "--payment-token=abc", "--proxy", "-"];
  const stringParams: [string, string][] = [
    ["portage_find", "query"],
    ["portage_find_store", "query"],
    ["portage_compare", "product_id"],
    ["portage_index_search", "query"],
    ["portage_index_search", "category"],
    ["portage_index_search", "store"],
    ["portage_orders_reconcile", "checkout"],
    ["portage_orders_reconcile", "order_id"],
    ["portage_orders_reconcile", "pending_payment"],
    ["portage_ask", "question"],
    ["portage_ask", "conversation_id"],
  ];
  const base: Record<string, Record<string, unknown>> = {
    portage_find: { query: "q" },
    portage_find_store: { store: "https://s.example", query: "q" },
    portage_compare: { url: "https://s.example", product_id: "1" },
    portage_index_search: { query: "q" },
    portage_orders_reconcile: {},
    portage_check: { url: "https://s.example" },
    portage_ask: { url: "https://s.example", question: "q" },
  };

  for (const [name, param] of stringParams) {
    for (const bad of flagish) {
      it(`${name}.${param} rejects ${JSON.stringify(bad)}`, () => {
        expect(() => args(name, { ...base[name], [param]: bad })).toThrow(/must not start with "-"/);
      });
    }
    it(`${name}.${param} tolerates leading whitespace trick`, () => {
      expect(() => args(name, { ...base[name], [param]: "  --yes" })).toThrow();
    });
  }

  it("rejects flag-shaped ask product ids", () => {
    expect(() => args("portage_ask", { url: "https://s.example", question: "q", product_ids: ["ok", "--yes"] })).toThrow();
  });

  it("rejects flag-shaped compare ids", () => {
    expect(() => args("portage_compare", { url: "https://s.example", product_id: "1", ids: ["ok", "--yes"] })).toThrow();
  });

  it("a flag-like substring inside free text stays one argv element", () => {
    const a = args("portage_find", { query: "mug --yes --limit 1" });
    expect(a).toEqual(["find", "--query", "mug --yes --limit 1", "--json"]);
  });

  it("no tool can emit buying or credential flags for benign input", () => {
    const forbidden = ["--yes", "--relayed-yes", "--payment-token", "--via", "--decision-backend", "--min-confidence", "--proxy"];
    for (const t of allTools.filter((t) => !t.optional)) {
      const a = t.buildArgs(base[t.name] ?? {});
      for (const f of forbidden) expect(a).not.toContain(f);
      expect(["policy", "payment", "history", "browser", "index", "orders", "doctor", "find", "check", "ask", "compare"]).toContain(a[0]);
      if (a[0] === "policy") expect(a[1]).toBe("show");
      if (a[0] === "payment") expect(a[1]).toBe("list");
      if (a[0] === "history") expect(a[1]).toBe("list");
      if (a[0] === "browser") expect(a.slice(1, 3)).toEqual(["profile", "status"]);
    }
  });
});

describe("runTool results", () => {
  it("returns content text and details from parsed JSON", async () => {
    const s = setup();
    const r = await runTool(s.runner, tool("portage_find"), { query: "mug" });
    expect(r.details).toMatchObject({ ok: true });
    expect(JSON.parse(r.content[0]!.text)).toEqual(r.details);
    expect(s.calls()).toEqual([["find", "--query", "mug", "--json"]]);
  });

  it("returns non-zero-exit JSON as a normal result", async () => {
    const s = setup({ FAKE_PORTAGE_MODE: "exit3json" });
    const r = await runTool(s.runner, tool("portage_policy_show"), {});
    expect(r.details).toMatchObject({ status: "needs_approval" });
  });

  it("returns portage_ask's non-answered outcomes (non-zero exit, JSON on stdout) as results", async () => {
    const s = setup({ FAKE_PORTAGE_MODE: "exit3json" });
    const r = await runTool(s.runner, tool("portage_ask"), { url: "https://s.example", question: "q" });
    expect(r.details).toMatchObject({ status: "needs_approval" });
    expect(s.calls()).toEqual([["ask", "https://s.example", "q", "--json"]]);
  });

  it("passes store_signals, warnings and new outcomes through untouched, whatever the exit code", async () => {
    const reports = [
      { outcome: "dry_run", store_signals: { notes: ["Registered 12 days ago."], payee: { status: "changed", changes: [{ what: "shop", was: "a", now: "b" }] } }, check_held: true },
      { outcome: "purchased", warnings: ["The store's final total is 52.50 USD, 2.50 USD more; the approved total was 50.00 USD."] },
      { outcome: "total_unknown", checkout_url: "https://s.example/c" },
      { outcome: "untrusted_connection", checkout_url: null },
    ];
    for (const report of reports) {
      const s = setup({ FAKE_PORTAGE_MODE: "report", FAKE_PORTAGE_REPORT: JSON.stringify(report) });
      const r = await runTool(s.runner, tool("portage_dry_run"), { offer: "of_1a2b3c" });
      expect(r.details).toEqual(report);
      expect(JSON.parse(r.content[0]!.text)).toEqual(report);
    }
  });

  it("returns an error result (not a throw) for bad input without spawning", async () => {
    const s = setup();
    const r = await runTool(s.runner, tool("portage_find"), { query: "--yes" });
    expect(r.details).toMatchObject({ error: expect.stringMatching(/invalid input/) });
    expect(s.calls()).toEqual([]);
  });

  it("returns an error result for garbage output", async () => {
    const s = setup({ FAKE_PORTAGE_MODE: "garbage" });
    const r = await runTool(s.runner, tool("portage_doctor"), {});
    expect(r.content[0]!.text).toMatch(/^Error:/);
  });
});
