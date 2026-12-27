# Changelog

All notable changes to this project are documented here. Format loosely follows
[Keep a Changelog](https://keepachangelog.com/en/1.0.0/); this project is
pre-1.0, so APIs may still shift between minor versions.

## [Unreleased]

## [0.8.0] - 2026-12-27

- **Changed: requires `portage-ucp` `~> 0.18`,** for its per-currency minor units.
- **Fix: amounts in currencies without two decimals.** Every amount was sent as hundredths, so ¥5000 went out as `500000`, 100 times too much, and KWD 1.250 as `125`, a tenth of the price. They are now in the currency's own minor units, as UCP requires. The next release must require the `portage-ucp` release that adds `Support::Amounts.exponent`; the gemspec constraint changes in that release commit.
- **Added: `Adapter#list_orders`** (`app.portage-ucp.order_history`) over the Admin API's `orders` query, newest first, with `query:` passed through as Shopify order search syntax. Uses a lighter selection than `get_order` (up to 10 line items, no fulfillment orders, fulfillments or returns) and caps a page at 25 orders, to stay under Shopify's query cost limit. Needs the Admin token's `read_orders` scope. Requires the `portage-ucp` release that adds `OrderList`; the gemspec constraint changes in that release commit.

- **Changed: policy `plain` text now comes from `Portage::Ucp.html_to_text`** instead of a private copy in the adapter. The next release must require `portage-ucp` `~> 0.16`, the first release with that method; the gemspec constraint changes in that release commit.

## [0.7.0] - 2026-10-13

- **Added: cart, checkout and order responses carry the shop's `policies[]`** (UCP 2026-08-25). The Storefront `shop { refundPolicy shippingPolicy }` becomes `dev.ucp.shopping.policy.return` and the custom `com.shopify.policy.shipping`, each with the policy `url` and a `description` of the sanitized `html` plus a tag-stripped `plain`. A policy the merchant never wrote is omitted. It costs one extra Storefront request per adapter instance (cached for the process, so a policy edited later shows after a restart); a failed fetch, or a client without a `storefront_access_token`, yields no policies rather than an error. Catalog responses don't carry it. Requires `portage-ucp` 0.15 (design-log §60).

## [0.6.1] - 2026-10-07

- **Fixed: a checkout the shopper paid for in the browser now reads as `completed` from a new process.** Status lived only in the creating process, so `portage orders reconcile` always saw `incomplete`, or not-found once Storefront stopped returning the cart. `#get_checkout` now runs the Admin `orders(query: "cart_token:…")` search the adapter already used at completion, and when an order exists reports `completed` with the `order` confirmation (id and `statusPageUrl`), rebuilding the checkout from the order if the cart is gone. No order, or a failed search, keeps `incomplete`/not-found. Needs the Admin token, and `portage-ucp` 0.13.0 for the `CheckoutState` platform hook, so the gem now requires `portage-ucp` `~> 0.13`. Patch-level.

## [0.6.0] - 2026-10-05

- **Removed `Mapper.money`.** It was a one-line pass-through to `Support::Amounts.money` that nothing in the gem called. It is a public module function, so this is **breaking** for any caller using it directly; minor-level for a pre-1.0 gem.

## [0.5.1] - 2026-09-25

- `Client#post` now goes through `Portage::Ucp::Support::Connection.start`
  (route `:platform`) instead of a raw `Net::HTTP.start`, so Admin API calls
  honor `HTTPS_PROXY`/`https_proxy`, `NO_PROXY` and any `ProxyConfig` the
  host process installs. Requires `portage-ucp` `~> 0.10`, the first release
  with `Support::Connection`.

- Fixes a `NoMethodError` at launch: `exe/portage-ucp-shopify` handed the
  server `Server.build(adapter:).start`, but `Server.build` returns a plain
  `MCP::Server` (mcp gem 0.25.0), which has no `#start` — only
  `MCP::Server::Transports::StdioTransport#open` reads stdio frames. The exe
  now calls that directly, matching `portage-ucp-etsy`'s exe. Adds
  `spec/portage/ucp/shopify/exe_spec.rb`, which runs the exe as a real
  subprocess and pipes it a JSON-RPC `initialize` + `tools/list` handshake
  to prove it actually starts and answers requests.

- Documentation only, no code change. Confirmed live (2026-09-22) that the
  `resume-checkout` link `Mapper.checkout_links` builds from
  `Cart#checkoutUrl` lands on a *populated* checkout in a cold browser with no
  cookies — Shopify carries cart identity in the URL (`/cart/c/<cart-id>?key=…`),
  so it needs none of the `?session=<cart_token>` bridging
  `portage-ucp-woocommerce` had to add for WooCommerce's split Store-API/cookie
  sessions. See the README's "Checkout hand-off needs no session bridging"
  section for what was and wasn't covered by that pass.

## [0.5.0] - 2026-09-22

- Fixes catalog reads surfacing products that can't be bought. `search_catalog`,
  `get_product` and `lookup_catalog` now read through the **Storefront** API
  instead of Admin. Admin's `products` also returns `DRAFT`/`ARCHIVED` and
  unpublished products, which `cartCreate` then rejects outright ("The
  merchandise with id ... does not exist"), so an agent could search up a
  product and fail to buy it. Storefront omits those from search and returns
  `null` for them by id, so catalog and cart now agree by construction.
  A consequence worth knowing: catalog no longer needs an Admin token at all
  — a storefront token alone serves it. Orders still require Admin.
- **Breaking for anyone calling `Mapper` directly**: `Mapper#scalar_price` is
  removed and `Mapper#variant` no longer takes a `currency` argument, since
  Storefront returns variant `price`/`compareAtPrice` as `MoneyV2` objects
  rather than Admin's bare `Money` scalar. `Mapper#compare_at_price_range`
  also now treats an all-zero range as absent: Storefront always returns the
  range object (zeroed) where Admin returned `nil`, and `list_price_range`
  is meant to be absent rather than zero when no compare-at price is set.
- Note: Storefront only returns metafields a merchant has exposed to it, so a
  configured `metadata_field` can come back empty where Admin would have
  served it.

## [0.4.4] - 2026-09-17

- No behavior change — widens the `portage-ucp` dependency pin to `~> 0.8`
  so this gem can install alongside `portage-ucp` 0.8.0 (the `~> 0.7` pin
  published with 0.4.3 is pessimistic and excludes it). Also documents, at
  `Adapter#cart_lines`, that the conformance kit's `line_items[].product_id`
  means a `ProductVariant` GID here, not the parent `Product` GID — the
  caller resolves that, this adapter doesn't.

## [0.4.3] - 2026-09-16

- No behavior change — 0.4.2 was built and pushed with `gem build` run from
  the workspace root instead of this gem's own directory, so `spec.files =
  Dir[...]` resolved against the wrong working directory and packaged an
  empty gem. 0.4.2 has been yanked; 0.4.3 repackages the exact same 0.4.2
  code correctly.

## [0.4.2] - 2026-09-16

- Fix `GraphqlError` crashing with `NoMethodError` instead of surfacing the
  real message when Shopify's `errors` field is a bare string rather than
  the usual array of objects (confirmed live on an expired/invalid admin
  token).
- Add a live-store spec that searches the catalog, buys a random in-stock
  product through checkout creation, and retries past a line Storefront
  silently rejects (`quantity: 0`, empty `userErrors`) despite the Admin
  API reporting it available.
- Widens the `portage-ucp` dependency pin to `~> 0.7` so this gem can
  install alongside `portage-ucp` 0.7.0 (the pessimistic `~> 0.6` pin
  published with 0.4.1 excludes it).

## [0.4.1] - 2026-09-15

- No behavior change — widens the `portage-ucp` dependency pin to `~> 0.6`
  so this gem can install alongside `portage-ucp` 0.6.0 (the pessimistic
  `~> 0.5` pin published with 0.4.0 excludes it).

## [0.4.0] - 2026-09-14

- Added `Adapter#lookup_catalog(ids:)` — fetches several known product ids in
  one round trip via the Admin API's `nodes(ids:)` field, instead of one
  `get_product` call per id. Mirrors Shopify's real `search_catalog`/
  `lookup_catalog` split, and reuses `Mapper.product` against the same node
  shape `get_product`/`search_catalog` already use.
- Widened the `portage-ucp` dependency pin from `~> 0.4` to `~> 0.5` —
  `lookup_catalog` is only advertised by the base `Adapter` from
  `portage-ucp` 0.5.0 on.

## [0.3.1] - 2026-08-28

- Widened the `portage-ucp` dependency pin from `~> 0.3` to `~> 0.4` —
  `portage-ucp` bumped to 0.4.0 (reorder capability, correlation ids,
  PII redaction), and this gem is published, so its old pin would refuse
  the new core version on install. No code change in this gem itself.

## [0.3.0] - 2026-08-27

- `metadata_field` config DSL (`Configuration`) — lets a merchant map their
  own Shopify metafields onto UCP catalog attributes without a code change,
  instead of every merchant-specific field needing a fork of `mapper.rb`.
- Four catalog/cart GraphQL shape fixes against the real Admin/Storefront
  API, none catchable by `adapter_spec.rb`'s hand-rolled webmock stubs since
  those fabricate response shapes by hand:
  - `ProductVariant#price`/`#compareAtPrice` are the bare `Money` scalar (a
    decimal string), not a `MoneyV2` object — the live Admin API 2026-04
    schema rejects `{ amount currencyCode }` sub-selections on them.
  - `ProductCompareAtPriceRange`'s fields are `minVariantCompareAtPrice`/
    `maxVariantCompareAtPrice`, not `minVariantPrice`/`maxVariantPrice`
    (those belong to `ProductPriceRangeV2` and were copy-pasted onto the
    compare-at query and mapper).
  - Cart `deliveryGroups` is a connection (`.nodes`), not a bare array.
  - Cart `totalTaxAmount` is nullable — a fresh cart genuinely has no tax
    amount yet rather than a zero one, until Shopify has enough context
    (shipping address, tax-registered market) to compute it.
- Bounded retry with backoff and normalized conflict/throttle errors on
  requests to Shopify, via the core gem's new `Support::Retry`.
- Per-cart/checkout mutations against Shopify are now serialized per session
  (core gem's new `Support::SessionLock`), so two concurrent requests against
  the same cart can't race each other.
- `existing_variant_id` support in the adapter conformance kit — Shopify
  needs a Product GID for catalog lookups and a separate ProductVariant GID
  for cart line items, which `existing_product_id` alone can't express.
- Adapter now runs the core gem's conformance kit against a real `Adapter`
  through a real `Dispatcher` (`spec/portage/ucp/shopify/conformance_spec.rb`).

## [0.2.0] - 2026-08-21

- `CartInput.discountCodes` on create, `cartDiscountCodesUpdate` on update —
  backs the core gem's new `dev.ucp.shopping.discount` extension, same
  full-replacement posture `update_cart`'s line-item handling already uses.
  `CART_FIELDS` grows `discountCodes` and `discountAllocations`; `#discounts`
  treats the former as every code Shopify has on record and the latter as the
  applied list. `AppliedDiscount#allocations` is left unpopulated —
  `discountAllocations` doesn't resolve to a line-item index without a second
  per-line query this pass didn't add. Only Shopify implements this so far.
- `dev.ucp.shopping.fulfillment` mapped onto Cart `deliveryGroups`: an address
  via `cartDeliveryAddressesAdd`, a rate selection via
  `cartSelectedDeliveryOptionsUpdate`. Storefront has no "fulfillment method"
  above `deliveryGroups`, so the adapter synthesizes one `FulfillmentMethod`
  per checkout wrapping all of a cart's `deliveryGroups` underneath it — see
  design-log. The two mutations' input shapes
  (`CartSelectableAddressInput`, `CartSelectedDeliveryOptionInput`) are this
  pass's best-effort mapping, same unconfirmed-against-a-real-store caveat
  `cartPaymentUpdate` already carries; the nullability mismatch on
  `cartDiscountCodesUpdate`'s clear-codes path was caught and fixed against a
  dev store, this one is still pending.
- `#complete_checkout` now raises `Portage::Ucp::OutOfStockError` (design-log
  §16 "Stock/availability going stale") when a cart line is no longer
  available for sale, instead of the generic `Portage::Ucp::Shopify::Error`
  every other submission failure raises. Checked against a live dev store:
  `cartSubmitForCompletion`'s `SubmitFailed` result doesn't give a sold-out
  line its own error code — Shopify raises the same
  `NO_DELIVERY_GROUP_SELECTED` it uses for an ordinary in-progress checkout
  that hasn't picked a delivery option yet, so that mutation's errors can't
  tell stale stock apart from an ordinary incomplete checkout. Detection
  instead reads each line's `merchandise.availableForSale` off the cart
  itself, before a payment is attempted.
- `#cancel_order` (`orderCancel`), `#refund_order` (`suggestedRefund` +
  `refundCreate`), `#request_return` (`returnCreate`) — implements the core
  gem's new `dev.ucp.shopping.order` cancel/return/refund extension. Each
  re-fetches the order afterwards rather than trusting the mutation's own
  payload, same posture as `#cancel_checkout`; the resulting
  cancellation/refund/return state is read off `GET_ORDER`'s
  `cancelledAt`/`refunds`/`returns` fields into `Order#adjustments`.

## [0.1.0] - 2026-08-14

- Initial pre-release. Shopify adapter against the Admin (catalog, order) and
  Storefront (cart, checkout) GraphQL APIs.
