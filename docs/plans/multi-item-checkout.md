# Several Products in One Checkout

**Status:** Started 2026-12-27. Phase 1 is built on branch `pin-quoted-item`, not released. Revised the same day after live WebMCP checks. Five decisions are open, see [Open decisions](#open-decisions).

**Driver:** `portage buy` puts one product in a checkout. Five things from one supplier are five orders, five approvals and possibly five shipping charges. The 0.14.0 plugins say so to the shopper ([restock.md:60](../../plugins/buy/skills/buy/restock.md#L60)) but can't fix it.

**Goal:** several products from one store go into one checkout, one quote, one approval and one payment or hand-off. A single-product buy keeps its flags and its behaviour.

## What the code does today

**The limit is only in the CLI.** Everything below it already takes a list:

| Layer | Where | Several lines? |
|---|---|---|
| Client wire body | [ucp_wire_shape.rb:106](../../portage-ucp-client/lib/portage/ucp/client/transports/ucp_wire_shape.rb#L106) | Yes, maps every line |
| Real Shopify stores over UCP | [design-log.md](../design-log.md) §43 | Yes, live on 2026-09-22: three variants at quantity two came back as three correct lines, and `create_checkout` returned `requires_escalation` |
| Own-store adapters | [shopify:327](../../portage-ucp-shopify/lib/portage/ucp/shopify/adapter.rb#L327), [woocommerce:193](../../portage-ucp-woocommerce/lib/portage/ucp/woocommerce/adapter.rb#L193), [bigcommerce:209](../../portage-ucp-bigcommerce/lib/portage/ucp/bigcommerce/adapter.rb#L209), [magento:229](../../portage-ucp-magento/lib/portage/ucp/magento/adapter.rb#L229), [wix:177](../../portage-ucp-wix/lib/portage/ucp/wix/adapter.rb#L177) | Yes. WooCommerce and Magento add lines one request at a time |
| Etsy and Instagram adapters | [etsy mapper.rb:79](../../portage-ucp-etsy/lib/portage/ucp/etsy/mapper.rb#L79), [instagram mapper.rb:102](../../portage-ucp-instagram/lib/portage/ucp/instagram/mapper.rb#L102) | **No.** One link per listing, no shared basket |
| Report `items[]`, history `items[]` | [buy.rb:1794](../../portage-cli/lib/portage/cli/buy.rb#L1794), [cli.rb:802](../../portage-cli/lib/portage/cli.rb#L802) | Yes |
| Journal | [purchase_journal.rb:50](../../portage-ucp-journal/lib/portage/ucp/journal/purchase_journal.rb#L50) | Yes, one row per line |

**One product is built in at five places in `buy.rb`, not three:**

- `create_cart`: [buy.rb:659](../../portage-cli/lib/portage/cli/buy.rb#L659)
- `create_checkout`: [buy.rb:907](../../portage-cli/lib/portage/cli/buy.rb#L907)
- the WebMCP dry run's `would.line_items`: [buy.rb:701](../../portage-cli/lib/portage/cli/buy.rb#L701)
- `redirect_checkout`, the link-only adapters: [buy.rb:880](../../portage-cli/lib/portage/cli/buy.rb#L880)
- the Amazon basket link: [buy.rb:268](../../portage-cli/lib/portage/cli/buy.rb#L268)

The rest reads the single `@query`, `@product_id`, `@qty` and `@product`: the mismatch check ([buy.rb:931](../../portage-cli/lib/portage/cli/buy.rb#L931)), product choice ([buy.rb:1080](../../portage-cli/lib/portage/cli/buy.rb#L1080), [1136](../../portage-cli/lib/portage/cli/buy.rb#L1136)) and the confidence state ([buy.rb:1403](../../portage-cli/lib/portage/cli/buy.rb#L1403)). The quote is flat too ([quotes.rb:32](../../portage-cli/lib/portage/cli/quotes.rb#L32)).

## Found while planning: a quote doesn't pin the exact item

**Fixed in Phase 1** (`portage-cli` 0.20.1, design log §75). The text below describes 0.20.0. It affected single-product buys, and several lines would have multiplied it.

A quote saves the `--product-id` flag's value ([cli.rb:625](../../portage-cli/lib/portage/cli.rb#L625)), not the id that went into the checkout. `buy --quote` then searches and chooses again ([cli.rb:501](../../portage-cli/lib/portage/cli.rb#L501)). The mismatch check compares the checkout with that new choice, not with what was approved.

Reproduced on 2026-12-27 against the current code with stubbed stores, at an unchanged price:

| Quoted and approved | Changed before the buy | Bought | Report |
|---|---|---|---|
| Size M, `--product-id` naming the whole product | M sells out, L in stock | **Size L** | `purchased`, no warnings |
| Product A, no `--product-id` | The store ranks B first | **Product B** | `purchased`, no warnings |

This breaks "one yes covers one quote". The docs also say a quote buys "exactly it" ([cli-json.md:475](../api/cli-json.md#L475)). Related: the quote's title is the first line in the checkout ([cli.rb:636](../../portage-cli/lib/portage/cli.rb#L636)), so a free gift listed first would name the whole purchase. That one is from reading the code, not reproduced.

Phase 1 fixes both. Line references in this plan are to `9d64b44`, before that fix.

## Found while validating: WebMCP on Shopify is out of date

Checked live on 2026-12-27 against The Light Yard, Allbirds, ColourPop and tentree, with Chrome 159 and this repo's own bridge. [Shopify replaced `add_to_cart`](https://shopify.engineering/webmcp) with `create_cart` and `update_cart`. All four stores register the same 12 tools with the same schemas. Four things break, for single products too:

| # | Fault | Seen |
|---|---|---|
| 1 | The preset only matches the old 11 names ([presets.rb:49](../../portage-ucp-webmcp/lib/portage/ucp/webmcp/presets.rb#L49)) | `detect` returns nil. Under `--json`, `Buy`'s WebMCP flow stops at `webmcp_mapping_unconfirmed` |
| 2 | The fallback matcher ([matcher.rb:67](../../portage-ucp-webmcp/lib/portage/ucp/webmcp/matcher.rb#L67)) proposes `update_cart` for `get_cart` | A read is mapped to a tool that writes. The person is asked first, but the proposal is wrong |
| 3 | Shopify's search results carry `variant_id`, not `variants[]` | With fault 1 patched in memory, a dry run would send the whole product's id where `create_cart` needs a size's id. Passing a size's id gives `no_match` |
| 4 | The cart calls the price `unit_price`. The mismatch check reads `price` ([buy.rb:978](../../portage-cli/lib/portage/cli/buy.rb#L978)) | A deliberately wrong catalogue price gave no warning |

**Order matters too.** `buy` tries native UCP first and WebMCP only if there is none ([buy.rb:206](../../portage-cli/lib/portage/cli/buy.rb#L206)). All four stores also answer `/.well-known/ucp`, so on stores like these WebMCP is never reached, even with `--handoff-target profile`. See decision 7.

**The good news for baskets.** The new `create_cart` takes 1 to 100 lines in one call. A two-line cart (quantities 2 and 1) built through Portage's own `Session` came back correct on The Light Yard and tentree in under two seconds, with a `totals[]` the old tool didn't have. Both carts were emptied afterwards and checkout was never opened.

## Rules this plan keeps

- One yes covers one quote. A basket is one quote and lists every line in the approval.
- No gate is loosened, reordered or skipped. The order stays as in [cli-json.md:264](../api/cli-json.md#L264).
- All or nothing. Portage never drops, swaps or reduces a line by itself.
- One store per checkout, https only, no scraping.
- Every line names its product. With several lines, a search ranking never picks one, and the approval shows the exact size of each.

## Design

### 1. CLI input: `--next`

```bash
portage buy --offer of_1a2b3c --qty 2 --next --offer of_4d5e6f --dry-run --json
portage buy https://shop.example --query "cold brew" --product-id v1 --qty 2 --next --query "filters" --product-id v9 --dry-run --json
```

`--next` starts another line, as in `curl`. `--offer`, `--query`, `--product-id` and `--qty` belong to the line they are in. Every other flag covers the whole run. A command without `--next` parses as it does now.

| Option | For | Against |
|---|---|---|
| **`--next` (recommended)** | Reuses today's flags and their validation, no new syntax, each value stays its own argument | Order matters after `--next` |
| `--items '[{...}]'` | One value, easy for programs | Shell quoting, a second parser and validator on the payment path |
| Repeated `--offer` | Shortest | `--qty` has no clear owner, and `--qty 2 --offer REF` works in either order today |

Refused with `invalid_option` before any store call:

- a line without `--offer`, or without both `--query` and `--product-id`
- lines from different stores (compare the parsed https host)
- the same id on two lines ("use --qty"). Adding them up silently could double an order. Check again once ids are resolved, before a checkout is created
- more than 10 lines (see [Risks](#risks))
- `--next` together with `--quote`
- `--qty` below 1. The CLI accepts `0` and negatives today ([cli.rb:855](../../portage-cli/lib/portage/cli.rb#L855)); the MCP tools already refuse them

An offer names the whole product, not a size ([cli.rb:477](../../portage-cli/lib/portage/cli.rb#L477)), so an `--offer` line gets the first size in stock, as today. The dry run and the approval show which one, and the quote pins it. For a particular size, add that size's id as `--product-id` on the same line. The CLI already lets it win over the offer's id ([cli.rb:569](../../portage-cli/lib/portage/cli.rb#L569)).

`--max-price` stays a limit per unit ([buy.rb:82](../../portage-cli/lib/portage/cli/buy.rb#L82)) and applies to every line. It isn't a basket limit.

An older CLI answers `invalid option: --next` and does nothing, so a newer skill fails safely.

### 2. Inside `Buy`

`Buy.new` gains `items:` (an array of `query`, `product_id`, `qty`). Left nil, it builds one line from today's keywords, so library callers don't change. A small `Struct` holds a line and its resolved product. `select_product`, `line_item_id_of`, `within_max_price?` and `picked_title` take the line instead of reading instance variables.

- One catalogue search per line, as now. `lookup_catalog` could fetch all at once, but six adapters lack it ([capability-coverage.md:20](../capability-coverage.md#L20)).
- With several lines, the report's `products[]` holds the chosen product per line, not ten results for each.
- Shipping needs no change: `select_cheapest_shipping` already handles several groups and re-sends every line ([buy.rb:1024](../../portage-cli/lib/portage/cli/buy.rb#L1024)).

### 3. Quote format and old quotes

**One line:** today's flat file plus `item_id`, the id actually sent to the store. `buy --quote` buys that id. `variant_matching` ([buy.rb:1090](../../portage-cli/lib/portage/cli/buy.rb#L1090)) already finds a product by its variant's id. That isn't enough alone: a product quoted with no sizes that has them later would match by its own id and get a size chosen again. So the pin is its own argument (`quote_item_id:`), and a product counts only if the id it would send is the pinned one. If it's gone, the run ends in `no_match`, `store_refused` or a mismatch stop, never in another size.

**Several lines:** `lines[]`, each with `item_id`, `product_id`, `query`, `qty`, `title`, `amount`, `url` and `offer_ref`. Store, total, currency, notes, approval and use stay once at the top. The flat product keys are left out. One reader, `Quotes.lines(quote)`, returns `lines` or builds one line from the flat keys, so `approve` and `buy --quote` have one path.

**The id starts with `qm_`, not `qt_`.** Versions up to 0.20.0 only accept `qt_` ([quotes.rb:18](../../portage-cli/lib/portage/cli/quotes.rb#L18)). One sharing `~/.portage` therefore answers `quote_not_found` before contacting a store, instead of reading a basket as one unnamed product.

**Quotes saved before Phase 1** have no `item_id`, so what they would buy isn't certain. Recommended: refuse them in both `approve` and `buy --quote` with `quote_changed`, "dry-run again". That outcome already covers a quote with no total ([buy.rb:1199](../../portage-cli/lib/portage/cli/buy.rb#L1199)). The cost is one new dry run and a fresh yes.

### 4. Mismatch check per line

`reconcile_checkout` runs today's checks for each requested line, then treats whatever is left over as unrequested:

- line missing, quantity different, currency different, or unit price different from the catalogue: a warning, which stops a real run
- a leftover line that costs something, or whose cost can't be read: a warning. A free one is allowed, as now
- a second line with a requested id: still a leftover, so it still stops

With several lines each warning starts with the item's title and id, because "Store checked out quantity 1, not the requested 2" doesn't say which. Single-line wording doesn't change, since specs assert it ([buy_spec.rb:1703](../../portage-cli/spec/portage/cli/buy_spec.rb#L1703)).

A dry run with several lines and a mismatch saves **no quote**. Otherwise the person would be asked to approve three items at a total that covers two. "No `quote_id` means nothing to approve" is already the rule for agents.

### 5. `quote_changed`

The rule stays: stop if the total is higher, missing or in another currency ([buy.rb:1183](../../portage-cli/lib/portage/cli/buy.rb#L1183)). Items and quantities are pinned by the quote, and each line's price is checked against the live catalogue.

New, for information: `changed_lines[]` (`item_id`, `title`, `was`, `now`) when the run stops, so the person sees what moved.

A line can rise while another falls and the total stays within the approved one. Recommended: allow it, since the person gets the approved items for no more than the approved total. The stricter choice is an open decision.

### 6. Approval summary

`Approve.summary` ([approve.rb:53](../../portage-cli/lib/portage/cli/approve.rb#L53)) gains `lines[]` (`title`, `item_id`, `qty`, `amount`, `url`). With several lines:

- `title` becomes the whole list, "2 × Cold Brew, 1 × Filters". An older skill that shows only `title` and `total_display` still shows everything
- `qty`, `product_id` and `url` are null. Filling them from the first line would describe a smaller purchase than the one approved
- the terminal prompt prints one line per product, then the total
- `--view` answers `view_refused` and lists the links, rather than opening ten tabs

Titles are the store's text. Before saving, control characters are replaced with spaces and titles are cut to 200 characters, so a title containing a line break can't fake an extra line or a total in the prompt.

### 7. Spending caps

No code change. `PolicyGuard` only sees the checkout's total ([policy_guard.rb:40](../../portage-ucp/lib/portage/ucp/policy_guard.rb#L40)), and a basket has one. In practice:

- **Per-transaction cap:** applies to the whole basket. A basket can be `policy_blocked` where separate orders would each have passed. That is the cap working. The skill must never split a basket to get under it (already a rule, [restock.md:61](../../plugins/buy/skills/buy/restock.md#L61)).
- **Rolling cap:** counts the same money as before.
- **Velocity limit:** counts payments ([policy_guard.rb:76](../../portage-ucp/lib/portage/ucp/policy_guard.rb#L76)), so a basket counts once. It never counted quantity either.

A dry run doesn't check caps. The skill compares the total with `policy show` before asking for a yes, as it does now.

### 8. When one line is sold out

| Where it shows | Result |
|---|---|
| Not in the store's search results | `no_match`, with `missing_items[]` naming every such line. No checkout is created |
| Store refuses the checkout | `store_refused` with the store's own text, which may not name the line. The agent dry-runs the lines one by one to find it |
| Store silently drops the line or cuts its quantity | Dry run: `checkout_mismatch: true`, no quote. Real run: stops with `checkout_mismatch` before payment |
| WooCommerce or Magento refuses the second add | `adapter_error`. Nothing is paid, but earlier lines may stay in that server-side cart |

The agent then asks whether to drop the line, prices the rest and asks for a new yes. A catalogue's "available" flag isn't used to refuse a line early, because live stores' search and cart disagree about stock (design log §43).

### 9. Hand-off and WebMCP

- **Stores that need the shopper to finish** (the usual live result): one link holding every line, paid once. No change to the hand-off itself. The payload already carries `items[]` ([buy.rb:1570](../../portage-cli/lib/portage/cli/buy.rb#L1570)).
- **New outcome `multi_item_unsupported`** where no shared basket can be built. Nothing is created and the message says to buy the lines separately. It covers hand-off-only shops ([buy.rb:233](../../portage-cli/lib/portage/cli/buy.rb#L233)), Etsy and Instagram ([buy.rb:865](../../portage-cli/lib/portage/cli/buy.rb#L865), where the report would otherwise link only the first listing), and pages whose own cart tool takes one product per call.
- **Amazon:** the link uses `ASIN.1` and `Quantity.1`, which suggests more lines could be numbered. Not checked, and not in these phases.

**WebMCP is part of every phase that builds a basket.** It puts the basket in the browser the shopper is signed in to and pays from, and it needs no quote, because Portage never pays on this path.

- **Build:** one `create_cart` call with every line, then `get_cart`, then the per-line check, then `proceed_to_checkout`. Lines came back in a different order from the one sent, so match them by id, never by position.
- **Something already in the cart:** `create_cart` changes nothing and answers `cart_not_empty`. The read-back then doesn't match, so the run stops before checkout. Say what is in the cart and let the shopper decide. Never use `update_cart` or `cancel_cart` to clear it: `update_cart` removes every line it isn't given, and those lines are the shopper's.
- **Running it twice:** a second identical call leaves the cart as it is, so it can't double the order. The old `add_to_cart` could.
- **Exact sizes:** search first, then `get_product` for the chosen product, which returns `variants[]` with prices.
- **Dry run:** it still builds no cart. It can add up the goods from those prices, shown as an estimate without shipping. It saves no quote for a basket.
- **Other platforms' pages:** a basket is sent only to a cart tool whose schema takes a list of lines.

### 10. Confidence check and shoppers' own checks

Both get `ConfidenceState` ([confidence_state.rb:46](../../portage-cli/lib/portage/cli/confidence_state.rb#L46)), which knows one requested item. Passing only the first would mark the others "not requested" and hold good baskets.

- `request.items[]` and `approved_quote.items[]` (`item_id`, `title`, `quantity`) are added, still copied field by field. The single `item_id`, `item_title` and `quantity` are null when there are several lines.
- `requested` is true for any requested id. `INSTRUCTIONS` ([confidence_check.rb:50](../../portage-cli/lib/portage/cli/confidence_check.rb#L50)) mentions several items.
- This JSON is a published contract for third-party checks ([cli-json.md:316](../api/cli-json.md#L316)). For one line its fields don't change. One value does, from Phase 1: `approved_quote.product_id` becomes the exact item id, where today it can be the whole product's.

### 11. History and journal

- **History:** one entry per checkout with every line in `items[]`, as now. `query` holds the lines' queries joined with commas.
- **Transaction log, reconcile and journal:** no change. The reconciler already passes every line on ([wire_adapters.rb:22](../../portage-cli/lib/portage/cli/handoff_reconciler/wire_adapters.rb#L22)).
- **`orders list`:** one fix. It adds up the lines that have an amount and ignores the rest ([order_history.rb:70](../../portage-cli/lib/portage/cli/order_history.rb#L70)), so an order with one unpriced line shows too low a total. Show null unless every line has an amount.

### 12. MCP and OpenClaw tools

- `quote_purchase` and `hand_off` gain optional `items[]` (1 to 10): each `offer` (with an optional `product_id` for the size), or `query` with `product_id`, plus `qty`. `store` stays outside the list. Give `items` or today's fields, not both.
- One builder changes on each side: `buy_target` ([tools.rb:115](../../portage-cli/lib/portage/cli/mcp/tools.rb#L115)) and `buyTarget` ([buying.ts:19](../../openclaw-plugin/src/tools/buying.ts#L19)). They join lines with `--next`.
- `approve_quote` and `buy_quote` keep their arguments. Their descriptions say to show every `lines[]` entry, and that ids can start with `qm_`.
- `--yes` still appears in the same two places. Values starting with `-` are already refused ([tools.rb:37](../../portage-cli/lib/portage/cli/mcp/tools.rb#L37)), so no value can add a `--next`.
- No new tools. The count stays at 15.

## Phases

One phase per session, each on its own branch from `main`. Each ends with `LC_ALL=en_US.UTF-8 bundle exec rspec && bundle exec rubocop` green in the gems it touched, a design-log entry (next is §76), a progress-log row, a commit and a restart prompt. Don't push unless asked.

| Phase | Result | Main files |
|---|---|---|
| **1. Pin the item** (recommended first) | A single-product quote buys exactly the item it priced, or nothing | `buy.rb`, `cli.rb`, `quotes.rb`, `approve.rb`, `cli-json.md` |
| **2. Repair WebMCP** | One product works again through Shopify's page tools, with the right size and a working price check | `presets.rb`, `matcher.rb`, `buy.rb`, `portage-ucp-webmcp/README.md` |
| **3. Basket the shopper pays for** | `--next` prices a basket and hands it over as one checkout, through native UCP and WebMCP. Portage can't pay for one yet | `cli.rb`, `buy.rb`, `confidence_state.rb`, `confidence_check.rb`, `order_history.rb` |
| **4. Approve it and let Portage pay** | `qm_` quotes, approval summary, `buy --quote` | `quotes.rb`, `approve.rb`, `cli.rb`, `buy.rb` |
| **5. Agents** | `items[]` in the MCP and OpenClaw tools; skills and docs | `mcp/tools.rb`, `buying.ts`, `outputs.ts`, `plugins/buy/**`, `docs/**` |
| **6. Release** | Release set, by the `release` skill | versions, changelogs, pins |

**Why this order.** Phases 1 and 2 fix things that are wrong today, don't depend on each other, and are what baskets stand on. Phase 3 comes before paying because the live multi-line checkouts in design log §43 ended in a hand-off anyway. The shopper gets one basket to pay without any change to quotes, approval or payment.

**Phase 1 in detail**

1. Turn the two reproduced cases into failing specs.
2. `dry_run_report` ([buy.rb:1728](../../portage-cli/lib/portage/cli/buy.rb#L1728)) reports `requested[]`: `item_id`, `title`, `quantity`.
3. `save_quote` stores that `item_id` and title instead of guessing from the flag and the first line.
4. `buy_from_quote` passes `item_id` as `quote_item_id:`. `approve` and `buy --quote` refuse a quote without one (decision 2).

**Phase 2 in detail**

1. Save the live 12-tool list as a spec fixture. Replace the fingerprint and drop the `add_to_cart` mapping, since the names now match Portage's own. Matching stays exact.
2. In the matcher, an exact name match wins. Failing that, it never proposes a tool the page marks `readOnlyHint: false` for a read. The order matters: Shopify marks its own `get_product` that way, because it can also open the product page.
3. When the chosen product has no `variants[]`, call `get_product` before choosing the size. A size's id that isn't in the results is looked up the same way.
4. The mismatch check reads `unit_price` when there is no `price`, with its own currency.
5. Apply decision 7 on when WebMCP is used.
6. Finish with a live run up to the cart read-back, then empty that cart.

**Phase 3 in detail.** A basket with `--yes` returns `multi_item_unsupported` until Phase 4, including with `require_approval: off`. Without `--yes`, today's code never charges: it hands off or answers `needs_confirmation` ([buy.rb:1157](../../portage-cli/lib/portage/cli/buy.rb#L1157)). Basket dry runs save no quote yet. Finish with a live two-product run on each path.

**Phase 5 in detail.** `restock.md` moves from one approval per line to one basket per supplier: price it, show every line and the total, then hand it over or get one yes and buy. Remove "One checkout holds one product" from [restock.md:60](../../plugins/buy/skills/buy/restock.md#L60), its OpenClaw copy and [docs/skills/buy.md:52](../skills/buy.md#L52), and keep the one-by-one steps for `multi_item_unsupported` and older CLIs.

## Tests

**Phase 1**
- The approved size sells out and another is in stock: the other is never sent to the store.
- No `--product-id` and the ranking changes: the approved product is bought, or nothing.
- A free gift is the first checkout line: the quote is named after the requested item.
- A quote with no `item_id` is refused by `approve` and `buy --quote`, with no store call.

**Phase 2**
- The live tool list is detected as Shopify. One tool more or fewer isn't.
- The matcher never maps a read to a tool that writes.
- A size's id reaches `create_cart` when search returns no `variants[]`.
- A wrong `unit_price` stops the run before `proceed_to_checkout`.

**Phases 3 and 4**
- WebMCP: every line goes in one `create_cart` call, and lines returned in another order still match.
- WebMCP: a cart that already holds something stops before checkout, and neither `update_cart` nor `cancel_cart` is called.
- A basket with `--yes` and no approved quote never reaches `complete_checkout`.
- Every existing spec in `buy_spec.rb`, `quotes_spec.rb`, `approve_spec.rb` and `cli_spec.rb` for one line passes unedited after Phase 1.
- Three lines reach `create_checkout` in one call with the right ids and quantities.
- For each line position: dropped, quantity cut, price changed, wrong currency. Each stops before `complete_checkout` and names the right line.
- An extra priced line, a duplicated line and an unreadable line stop. A free one doesn't.
- Each refusal in [section 1](#1-cli-input---next) makes no store call.
- A total one cent over the quote stops with `quote_changed`, no hand-off, and the quote stays usable.
- A basket over the per-transaction cap is `policy_blocked`. A completed basket counts once towards velocity.
- `require_approval: person` refuses a relayed yes for a basket.
- A title with a line break or escape code stays on one line in the prompt.
- An unpaid basket hands off one link, writes one pending record, and `orders reconcile` writes one journal row per line.

**Phase 5**
- The fuzz tests ([guardrails.test.ts:40](../../openclaw-plugin/test/guardrails.test.ts#L40), `mcp/tools_spec.rb`) put their hostile values inside `items[]`. `--yes` still appears only where allowed.

## Risks

- **Time limit during payment.** The MCP server kills a command after 120 seconds ([runner.rb:18](../../portage-cli/lib/portage/cli/mcp/runner.rb#L18), [113](../../portage-cli/lib/portage/cli/mcp/runner.rb#L113)), and OpenClaw's default is the same. Each line adds a search before the charge, so a long basket at a slow store could be killed while paying. The pending transaction record survives and the tools already say to check `list_orders` first. Hence the limit of 10. Measure it in Phase 4 before raising it.
- **Shopify can change its tools again without notice.** It did between 2026-09-28 and 2026-12-27, and Portage's specs stayed green because they hold the old list. An exact match still fails safely, by stopping. A small scheduled live check of the tool names would show it sooner; it isn't in these phases.
- **Shipping often isn't in the quote.** Many stores add shipping only once the shopper finishes ([restock.md:59](../../plugins/buy/skills/buy/restock.md#L59)). One basket means one shipping charge there, but the dry run can't always show the saving. Keep saying "shipping not included".
- **More to go wrong per order.** One bad line stops the whole basket. That is deliberate, but large baskets will need re-quoting more often.

## Open decisions

| # | Decision | Recommended | Alternative |
|---|---|---|---|
| 1 | How to write several lines | `--next` | `--items` with JSON |
| 4 | A line's price rises but the total doesn't | Buy: the total is what was approved | Stop with `quote_changed` on any line that rose |
| 5 | One line is sold out | Stop, ask, re-quote the rest | Price the rest in the same run and offer that quote. It still needs its own yes |
| 6 | Most lines per basket | 10, measured in Phase 4 | 20, with a longer tool time limit |
| 7 | When `buy` uses WebMCP on a store that also has native UCP | With `--handoff-target profile` and no `--yes` or `--quote`: the shopper has chosen to pay in that browser. Native UCP otherwise, because only it gives a quote Portage can pay | Keep native first always, so WebMCP stays unused on stores like the four checked |

Settled (user, 2026-12-27):

- WebMCP is in scope from the start.
- Decision 2: quotes saved before Phase 1 are refused, dry-run again.
- Decision 3: Phase 1 is released alone, as a `portage-cli` patch.

Phase 2 needs 7. Phase 3 needs 1, 5 and 6. Phase 4 needs 4.

## Not in this plan

- One checkout across several stores.
- Splitting a basket to fit a cap, or buying part of an approved basket.
- Saved baskets or scheduled restocking.
- Discount codes, and numbered Amazon basket links.
- Shopify's new checkout-page tools (`get_checkout`, `update_checkout`, `complete_checkout`). `get_checkout` could later show the real total with shipping before the shopper pays. `complete_checkout` places orders, so it needs a plan of its own.

## Progress log

| Date | Phase | Result |
|---|---|---|
| 2026-12-27 | Plan | Written. Code read end to end. The unpinned quote was reproduced with stubbed stores, no repo files changed. |
| 2026-12-27 | Validation | WebMCP checked live. Four faults found in the Shopify path and multi-line `create_cart` confirmed on two stores. WebMCP moved from an optional last phase into Phases 2 and 3, and hand-off moved ahead of payment. Not checked: a basket through `proceed_to_checkout`, and basket timing at a slow store. |
| 2026-12-27 | 1 | Done on branch `pin-quoted-item`, not merged or released. Quotes save `item_id`, `Buy` takes it as `quote_item_id:`, and old quotes are refused by `buy --quote` and `approve`. `portage-cli` 0.20.1, `buy` and OpenClaw plugins 0.14.1. Specs, rubocop, `npm test` and `tsc` green. Not checked against a live store. |

## Restart prompt (next session)

> Read `docs/plans/multi-item-checkout.md`. Phase 1 is done on branch `pin-quoted-item`. Confirm decision 7 with the user, then do Phase 2 only (repair WebMCP for one product) on a branch from `main` once Phase 1 is merged. Start by listing the live tools again and saving them as a spec fixture. Run specs and rubocop in each gem you touch with a Ruby that has the locked gems (on this machine `mise exec ruby@3.4.9`, not the default 3.3.9). Log it, commit, don't push, and stop with a prompt for Phase 3.
