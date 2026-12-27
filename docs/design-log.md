# Design log — Portage::Ucp

**This is a historical record, not current documentation.** It captures the
research and the decisions behind the gem's shape, dated as they were made
against the specs as they read at the time. Where it disagrees with the code,
the code wins; where it disagrees with a README, the README wins. Kept because
the *reasoning* is hard to reconstruct from a diff — particularly §1 (what the
specs actually say), §7 (resolved decisions), §9 (the payment boundary), and §14
(why Etsy and Instagram can't back a real checkout).

**Naming (decided 2026-07-27)**: drafted under the name `ucp_mcp`, shipped as
**`Portage::Ucp`** — gem `portage-ucp` (core), `portage-ucp-<platform>`
(adapters). "Portage" — carrying cargo overland between waterways it can't sail
directly between — reflects what the gem does: carries commerce operations
across platforms (§14) that don't natively speak UCP or speak to each other,
without overclaiming a frictionless crossing (see §14's Wix checkout-redirect
finding). Considered and rejected: `ucp_mcp` (too acronym-dense, reads as *the*
canonical UCP implementation rather than *an* adapter), `Vessel` (taken on
RubyGems — unrelated web-crawler gem, 40k downloads), `ShopBot` (implies an
autonomous agent/chatbot, which this isn't — no LLM call or decision loop lives
here), `UniCart` (narrows five capabilities to one, and "Uni-" overclaims
uniformity the Wix finding disproves), `Active UCP` (borrows Rails-core
"Active*" naming equity the gem hasn't earned and still centers the acronym).
Names below are shown as shipped, not as drafted.

## 0. What this is, in one paragraph

An open-source Ruby gem — for anyone in the world, on any e-commerce stack — that lets a
commerce backend expose itself to AI shopping agents over two protocols at once: **MCP**
(Model Context Protocol — the tool/resource interface an LLM agent talks over) and **UCP**
(Universal Commerce Protocol — the commerce-specific capability/negotiation layer that sits
on top of MCP, REST, or A2A as a transport). It is tied to no single merchant's
business logic: the gem must not assume any particular consumer's deployment
shape, hosting model, existing API client stack, or domain concerns. That
coupling would defeat the point of an open, general-purpose gem.

**Correction / provenance note**: an earlier draft of this plan proposed a
Shopify-only gem called `shopify_mcp` with invented dependencies (`json-rpc ~> 0.2`,
`shopify_api >= 14.0`). That draft is discarded. Names, dependencies, and scope below come
from reading the actual current specs.

## 1. Grounding: what the specs actually say (checked 2026-07-23)

**MCP** — [modelcontextprotocol/modelcontextprotocol](https://github.com/modelcontextprotocol/modelcontextprotocol), spec at modelcontextprotocol.io:
- Latest stable spec version: **2025-11-25** (prior stable: 2025-06-18; baseline: 2024-11-05).
- Wire format: JSON-RPC 2.0. Lifecycle: `initialize` handshake with capability
  negotiation, then `tools/list`, `tools/call`, plus optional `resources/*` and `prompts/*`.
- Transports: stdio, and Streamable HTTP (SSE-capable, Rack-compatible).
- **There is an official Ruby SDK**: the [`mcp`](https://rubygems.org/gems/mcp) gem
  (current **`0.24.0`**, released 2026-07-12), maintained under the modelcontextprotocol org
  (`modelcontextprotocol/ruby-sdk`, developed in collaboration with Shopify). It already
  implements JSON-RPC 2.0 handling, tool / resource / prompt registration, stdio transport,
  Streamable HTTP transport (Rack app), and has first-class Rails mount/controller integration.
  Licensed **Apache-2.0** (not MIT — matters for §7 decision 4).
  → **We build on top of this gem, we do not hand-roll JSON-RPC.** Reinventing the
  transport layer would immediately be behind "latest tech."

> Update 2026-10-22: MCP 2026-07-28 is now the latest stable spec; the `mcp` gem is 1.8.1 and Portage depends on `~> 1.8`. The gem negotiates 2026-07-28 only through stateless `server/discover`; `initialize` tops out at 2025-11-25.

**UCP** — [universal-commerce-protocol/ucp](https://github.com/universal-commerce-protocol/ucp), spec at [ucp.dev](https://ucp.dev/2026-04-08/specification/overview/), also documented by Google ([developers.google.com/merchant/ucp](https://developers.google.com/merchant/ucp)):
- Current spec version: **2026-04-08**.
- UCP is **transport-agnostic**: capabilities can be offered over REST, over MCP
  (`tools/call` with dual `structuredContent` + serialized `content` output), or over A2A.
  MCP is a supported binding, not the foundation.
- Discovery: a `/.well-known/ucp` JSON manifest — business profile, supported
  capabilities, payment handlers, signing keys.
- Capabilities are namespaced reverse-domain style (e.g. `dev.ucp.shopping.checkout`) and
  version-negotiated: platform and business each advertise supported capability versions,
  server picks the intersection.
- Core capability families: **Checkout**, **Cart**, **Catalog**, **Order** (lifecycle /
  webhooks), **Identity Linking** (OAuth 2.0), plus payment-token-exchange handlers.
- Repo ships machine-readable schemas per service (e.g.
  `source/services/shopping/{mcp,rest,embedded,permalink}.openrpc|openapi.json`) — these
  are the actual contract to validate against, not hand-derived JSON.

**Shopify's own UCP story** (verified 2026-07-23 against ucpchecker.com, ucptools.dev,
wearepresta.com, shopify.engineering — independently corroborated, claim confirmed):
- Shopify ships a **native "Universal Commerce Agent" app** (Shopify App Store, real,
  confirmed by three independent sources) that auto-generates and serves `/.well-known/ucp`
  for a store, with no manual config, currently advertising protocol version `2026-01-23`
  (confirmed verbatim — "vast majority of Shopify stores already on this version"). It
  covers standard Checkout + Orders capabilities out of the box.
- The guide's explicit advice: **don't reimplement this for a standard store** — install
  the app, validate the manifest, test with real agent sessions.
- **Gap found, strengthens this gem's case**: Shopify's native app does **NOT** generate
  cryptographic signing keys for its manifest. Agents that verify manifest authenticity
  (Google's agents specifically) treat a `signing_keys`-less manifest as unverified. This
  is a concrete, documented shortfall of the native app — not hypothetical — and directly
  motivates §9's manifest-signing requirement (consumer-provided keys, rotation-ready key
  set) as a real differentiator, not just defensive hardening.
- **Implication for this gem**: this gem's Shopify adapter is for the case Shopify's own
  app doesn't cover — a merchant or developer running their own Ruby app/gateway who wants
  a drop-in UCP/MCP layer over standard Shopify Admin/Storefront primitives (catalog,
  cart, checkout, orders), generically, **or who needs a signed manifest the native app
  can't provide**. It does not model any one merchant's bespoke checkout logic
  (subscriptions, bundles, whatever) — a merchant with custom semantics writes their own
  thin `Adapter`, same as anyone on any other backend would (§3).
- Note: the app's advertised protocol version (`2026-01-23`) trails the current spec
  version this plan targets (`2026-04-08`, §41) — consistent with the app lagging spec,
  another reason a from-scratch gem tracking latest spec has a niche.

## 2. Architectural shape

Two gems, not one, mirroring how Faraday/Devise/OmniAuth split core-protocol-vs-adapter:

```
portage-ucp                  (core gem — protocol-only, zero commerce-backend deps)
portage-ucp-shopify          (adapter gem — depends on portage-ucp + shopify_api)
```

Rationale: an open-source gem "for anyone in the world on Shopify or any stack" cannot
force a `shopify_api` runtime dependency onto a Sinatra-plus-WooCommerce-REST user. The
core gem defines the protocol plumbing and an `Adapter` contract; backend-specific gems
(Shopify first, others as the community wants them) implement that contract.

### 2.1 `portage-ucp` (core)

```
portage-ucp.gemspec
lib/portage/ucp.rb                      # namespace entrypoint, config
lib/portage/ucp/version.rb
lib/portage/ucp/configuration.rb        # Portage::Ucp.configure { |c| c.adapter = ... }
lib/portage/ucp/adapter.rb              # abstract contract (see §3)
lib/portage/ucp/manifest.rb             # builds /.well-known/ucp JSON from an Adapter
lib/portage/ucp/capability.rb           # capability registry + reverse-domain namespacing
                                     #   + advertise-if-adapter-method-overridden (§3, §7.6)
lib/portage/ucp/capability_negotiator.rb # single negotiator, transport-independent (§10):
                                     #   UCP-Agent header (HTTP) or initialize params (stdio)
lib/portage/ucp/value_objects.rb        # Money/Product/LineItem/Cart/Checkout/Order/Identity (§3.1)
lib/portage/ucp/authenticator.rb        # pluggable auth contract; no anon-mutation default (§9)
lib/portage/ucp/capabilities/
  checkout.rb                       # dev.ucp.shopping.checkout — maps to Adapter#create_checkout etc.
  cart.rb                           # dev.ucp.shopping.cart
  catalog.rb                        # dev.ucp.shopping.catalog
  order.rb                          # dev.ucp.shopping.order
  identity_linking.rb               # dev.ucp.shopping.identity (OAuth 2.0 token exchange)
lib/portage/ucp/mcp/
  server.rb                         # thin wrapper: builds an MCP::Server (from the `mcp`
                                     #   gem) whose tools are generated from registered
                                     #   Capabilities, so tool schemas and REST/UCP schemas
                                     #   stay in sync instead of hand-duplicated
  tools/                            # one MCP::Tool subclass per capability action
    search_catalog_tool.rb
    get_product_tool.rb
    create_checkout_tool.rb
    update_checkout_tool.rb
    complete_checkout_tool.rb
lib/portage/ucp/rack/
  manifest_endpoint.rb              # Rack app serving GET /.well-known/ucp (signed, §9)
  webhook_endpoint.rb               # inbound order-lifecycle webhooks, HMAC-verify first (§11)
lib/portage/ucp/errors.rb               # JSON-RPC error mapping (-32601/-32602/etc.),
                                     # UCP-specific error envelope
spec/
  spec_helper.rb
  capability_spec.rb
  manifest_spec.rb
  mcp/server_spec.rb
  support/fake_adapter.rb           # in-memory Adapter impl used across specs
```

### 2.2 `portage-ucp-shopify` (Shopify adapter)

```
portage-ucp-shopify.gemspec              # depends on portage-ucp (~> 0.1), shopify_api (latest 2.x)
lib/portage/ucp/shopify/adapter.rb       # implements Portage::Ucp::Adapter against Shopify
lib/portage/ucp/shopify/client.rb        # thin wrapper choosing which Shopify GraphQL stack
                                      # to call through — must not force a redundant
                                      # GraphQL client stack on a consuming app
lib/portage/ucp/shopify/checkout_session.rb  # maps UCP checkout state <-> Shopify cart/
                                          # checkout + (if in scope) subscription
                                          # attributes
spec/
```

## 3. The `Adapter` contract (core gem's only real abstraction)

`Portage::Ucp::Adapter` is a plain Ruby interface (documented via YARD `@abstract`, not a DSL —
deliberately avoiding metaprogramming). Any backend implements:

**Design rule: every method has a default body that raises `Portage::Ucp::NotImplementedError`,
not a bare `raise`.** The capability registry (§2.1) advertises a capability in the manifest
*only if* its backing adapter method is overridden (`adapter.class.instance_method(:x).owner
!= Portage::Ucp::Adapter`). This is what lets the contract grow (add Cart, Identity, etc.) across
minor versions **without breaking existing adapters** — an adapter that doesn't implement a
new method simply doesn't advertise that capability, rather than 500ing at call time. This
resolves the versioning trap in §7.6.

```ruby
module Portage::Ucp
  # @abstract Subclass and override the methods for the capabilities you support.
  #   Unoverridden methods leave that capability out of the manifest (see §2.1).
  class Adapter
    # --- Catalog (dev.ucp.shopping.catalog) ---
    # @return [Array<Portage::Ucp::Product>]
    def search_catalog(query:, limit:); not_implemented; end
    # @return [Portage::Ucp::Product, nil]
    def get_product(product_id:); not_implemented; end

    # --- Cart (dev.ucp.shopping.cart) ---
    # @return [Portage::Ucp::Cart]
    def get_cart(cart_id:); not_implemented; end
    # @return [Portage::Ucp::Cart]
    def add_line_item(cart_id:, product_id:, quantity:, idempotency_key:); not_implemented; end
    # @return [Portage::Ucp::Cart]
    def remove_line_item(cart_id:, line_item_id:, idempotency_key:); not_implemented; end

    # --- Checkout (dev.ucp.shopping.checkout) ---
    # @return [Portage::Ucp::Checkout]
    def create_checkout(line_items:, idempotency_key:); not_implemented; end
    # @return [Portage::Ucp::Checkout]
    def update_checkout(checkout_id:, updates:, idempotency_key:); not_implemented; end
    # @param payment_token [String] single-use token from a UCP payment handler / AP2
    #   exchange — NEVER a raw PAN. See §9.
    # @return [Portage::Ucp::Checkout]
    def complete_checkout(checkout_id:, payment_token:, idempotency_key:); not_implemented; end

    # --- Order (dev.ucp.shopping.order) ---
    # @return [Portage::Ucp::Order, nil]
    def get_order(order_id:); not_implemented; end

    # --- Identity Linking (dev.ucp.shopping.identity, OAuth 2.0) ---
    # @return [Portage::Ucp::Identity] linked profile for an exchanged OAuth token
    def link_identity(oauth_token:); not_implemented; end

    private def not_implemented
      raise Portage::Ucp::NotImplementedError, "#{self.class} does not implement this capability"
    end
  end
end
```

**Idempotency (§9a).** Every mutating method takes an `idempotency_key:` — supplied by the
agent, echoed from the MCP tool call. Adapters MUST return the original result for a repeated
key rather than re-running the mutation. Without this, an agent retry on a dropped connection
double-charges. The core gem does not persist keys itself (no storage assumption); it threads
the key through and documents the contract, and the reference in-memory adapter demonstrates
correct dedup.

### 3.1 Value objects

Plain immutable structs (`Data.define`), the shared vocabulary across capability, tool, and
adapter layers — nothing Shopify-shaped leaks into the protocol layer.

```ruby
Money    = Data.define(:amount_minor, :currency)   # integer minor units + ISO-4217 code.
                                                    #   NEVER a float. All prices are Money.
Product  = Data.define(:id, :title, :description, :price, :available, :variants, :url)
LineItem = Data.define(:id, :product_id, :quantity, :unit_price, :total)
Cart     = Data.define(:id, :line_items, :subtotal, :currency)
Checkout = Data.define(:id, :status, :line_items, :subtotal, :tax, :total,
                       :currency, :locale, :available_payment_handlers)
Order    = Data.define(:id, :status, :line_items, :total, :currency, :placed_at)
Identity = Data.define(:subject, :email, :linked_at)
```

`Money`, currency, tax, and locale are first-class from day one — retrofitting money handling
after floats have leaked in is the classic commerce-gem regret.

## 4. What the gem expects of an adopter

No specific consumer's architecture constrains this design — not its hosting
model, its existing API client stacks, its subscription or domain concerns, its
webhook topology. Anyone adopting `portage-ucp`, on a Rails app, on Sinatra, on
anything, is expected to:
- provide their own credentials/session handling to whatever backend they're adapting
  (the gem's `Adapter` contract takes plain arguments and returns plain value objects; it
  has no opinion on how an adapter authenticates internally);
- mount the generated Rack manifest/MCP endpoints however suits their own app (in-process
  or standalone — see §7, resolved as "consumer's choice, gem stays deployment-agnostic");
- write their own `Adapter` subclass if their checkout semantics are anything other than
  standard catalog/cart/checkout/order (see §7, resolved as "generic only").

## 5. Protocol implementation checklist

- [ ] JSON-RPC 2.0 via the `mcp` gem: correct error codes surfaced (-32601 Method Not
      Found, -32602 Invalid Params) — the `mcp` gem already does this; verify it, don't
      reimplement it.
- [ ] `initialize` handshake reports `server_info` (`name:`, version) and `capabilities:
      { tools: {} }` (and `resources`/`prompts` only if/when actually implemented).
- [ ] `tools/list` schemas generated from `Portage::Ucp::Capability` definitions, not hand-typed
      twice (once for MCP, once for the UCP REST/OpenAPI shape) — single source of truth.
- [ ] `tools/call` routes through the registered `Adapter`, wraps the result as MCP
      `content` (text block) **and** `structuredContent`, matching UCP's documented
      dual-output convention.
- [ ] `/.well-known/ucp` manifest: protocol version, capability list w/ reverse-domain
      names + versions, payment handler declarations, signing key info.
- [ ] Capability version negotiation: intersection of platform-advertised (`UCP-Agent`
      header) and business-advertised capability versions.
- [ ] Validate the generated manifest against UCP's published OpenAPI/OpenRPC schemas
      (`source/services/shopping/*.json` in the ucp repo) and against
      [ucpchecker.com](https://ucpchecker.com)'s validator before calling any capability
      "done."

## 6. Dependencies (verified, not guessed)

Runtime (core `portage-ucp`):
- `mcp` (official Ruby MCP SDK, `~> 0.24`) — JSON-RPC/transport layer. Pre-1.0, so pin
  pessimistically and track breaking changes on each bump.
- No HTTP client dependency in core — adapters bring their own.

Runtime (`portage-ucp-shopify`):
- `portage-ucp` (path/git dependent during development, then version-pinned).
- `shopify_api` (official gem, latest 2.x) — the adapter builds its own minimal
  `ShopifyAPI::Clients::Graphql::Admin` session from credentials passed in at
  configuration time. It does not assume or depend on any host app's existing GraphQL
  client stack, session store, or auth strategy — that would break the "works for anyone"
  goal.

Development (both gems):
- `rspec` (~> 3.13, current major), verifying doubles / WebMock for any HTTP boundary.
- `rubocop` for style consistency.
- `yard` for public-API documentation (every public method gets a doc comment — no
  obscure metaprogramming, per the code-generation style this plan follows throughout).

Ruby version: target **3.4** (current stable line); gemspec's `required_ruby_version`
kept permissive (`>= 3.2`) so the gem doesn't force consumers onto a specific pin.

## 7. Decisions (resolved 2026-07-23)

1. **Checkout scope — resolved: generic only.** `portage-ucp-shopify`'s `create_checkout` (and
   the core gem generally) models only standard, universal commerce primitives —
   catalog/cart/checkout/order. No single merchant's
   business logic gets baked into the gem. Anyone with bespoke checkout semantics writes
   their own `Adapter` on top of the same contract.
2. **Server vs. client — resolved: server only, for now.** The gem's job is to let a
   backend *expose itself* to agents (UCP/MCP server side). Acting as an outbound
   UCP/MCP *client* (calling other agents/services) is out of scope — no evidence any
   real use case needs it, and it's a meaningfully different feature set were it ever
   wanted later.
3. **Deploy shape — resolved: deployment-agnostic by design.** This is a library for Ruby
   developers building UCP/MCP servers, not a hosted service or an opinionated app
   template. It ships a Rack app (manifest + MCP endpoints) that a consumer can mount
   inside any existing app or run standalone — the gem itself makes no assumption about
   process model, host framework, or infrastructure.
4. **License — resolved: MIT.** Matches the UCP reference repo. (The `mcp` gem itself is
   Apache-2.0; depending on an Apache-2.0 gem from an MIT gem is fine — both permissive, no
   copyleft conflict — but the gem's own LICENSE is MIT by choice, not because the deps are.)
   Gem names `portage-ucp` / `portage-ucp-shopify` confirmed unclaimed on RubyGems as of 2026-07-23.
5. **Spec versioning — resolved: pin one spec version per major release.** `portage-ucp` 0.x
   targets MCP 2025-11-25 + UCP 2026-04-08 only; a future breaking spec revision bumps the
   gem's major version rather than the gem trying to negotiate across spec versions
   internally.
6. **Adapter contract evolution — resolved: default-raise + advertise-if-overridden.** The
   `Adapter` is public API third parties implement, so adding a method must not break their
   subclasses. Every method defaults to raising `Portage::Ucp::NotImplementedError`; a capability
   is advertised only when its method is overridden (§3). New capabilities ship in minor
   versions; existing adapters keep working and simply don't advertise what they haven't
   implemented.

## 8. Roadmap

1. Scaffold `portage-ucp` core gem: `Adapter` contract, `Product`/`Checkout` value objects,
   capability registry, manifest builder. Ship with an in-memory reference `Adapter` for
   examples/specs — no real backend required to prove the protocol layer works.
2. Wrap the `mcp` gem: generate `MCP::Tool` subclasses from capability definitions,
   confirm `tools/list`/`tools/call` round-trip against the reference adapter, verify
   against MCP 2025-11-25's `initialize`/capabilities negotiation.
3. Build `/.well-known/ucp` manifest generation + validate against UCP's own OpenAPI/
   OpenRPC schemas and ucpchecker.com.
4. Build `portage-ucp-shopify`'s generic adapter directly against `shopify_api`'s
   Admin GraphQL client — standard catalog/cart/checkout/order only, no bespoke logic.
5. Integration-test a full agent-checkout handshake against a real Shopify dev store, side
   by side with the native Universal Commerce Agent app, to confirm no manifest/capability
   collision.
6. Publish both gems to RubyGems under MIT; write README/usage docs aimed at third-party
   adapter authors — the actual audience for this project.

**Ordering note (revised):** security (§9), idempotency, and the `Money` value object are
foundation, not polish — they land in roadmap step 1, not retrofitted after the Shopify
adapter. UCP schemas are vendored into the repo in step 1 too, so validation is offline from
day one and step 3's validation gate has no network dependency.

## 9. Security & payment boundary

A protocol that completes purchases and exchanges OAuth identity is a money-and-PII surface;
this section is a hard requirement, not optional hardening.

**Endpoint authentication.** The MCP tool endpoints and the manifest endpoint have different
postures:
- `GET /.well-known/ucp` is public by design (discovery) — but it is **signed**, so agents
  can verify authenticity (see manifest signing below).
- `tools/call` mutations (checkout/cart/identity) MUST NOT be open. The core gem ships a
  pluggable `Portage::Ucp.config.authenticator` (a callable given the Rack request / MCP session,
  returning an auth context or raising). It ships **no default that allows anonymous
  mutation** — an unconfigured server rejects mutating calls. Read-only catalog calls MAY be
  left open at the consumer's explicit choice.
- Consumers deploying over Streamable HTTP are responsible for TLS termination; the gem
  documents this and refuses to serve payment-handler declarations over plaintext HTTP.

**Manifest signing & key management.** The `/.well-known/ucp` manifest advertises signing
keys per the UCP spec. The gem:
- takes signing keys from consumer-provided config (never generates/stores keys implicitly);
- supports a **key set** (current + next) so keys can rotate without downtime;
- documents rotation as a consumer responsibility and never writes keys to disk itself.

**Payment token boundary (PCI).** `complete_checkout` takes a `payment_token` that is a
**single-use, tokenized credential** produced by a UCP payment handler / AP2 exchange —
never a raw PAN or card data. The gem:
- documents this boundary loudly and validates the token is opaque (rejects anything
  resembling a PAN via a Luhn/format guard, so a misintegrated agent can't push card numbers
  through the gem);
- never logs `payment_token`, `oauth_token`, or `Authorization` values (redaction in §12);
- keeps card data entirely out of scope — the gem is not in the cardholder data environment,
  and the docs say so explicitly so adopters don't assume otherwise.

**Rate limiting & abuse.** The gem exposes hooks for per-session/per-key rate limiting on
mutating capabilities but does not bundle a limiter (no storage assumption); docs recommend
one and the reference adapter demonstrates the hook.

## 10. Capability negotiation — two layers, reconciled

MCP already negotiates capabilities in the `initialize` handshake. UCP layers its own
capability-version negotiation on top. These are not redundant; they answer different
questions, and the gem keeps them explicit:
- **MCP `initialize`** negotiates *protocol features* (tools/resources/prompts). The gem
  reports `capabilities: { tools: {} }` here — transport-level.
- **UCP capability versions** negotiate *which commerce capability versions* both sides speak
  (e.g. `dev.ucp.shopping.checkout` v1 vs v2). Over the **HTTP** binding this uses the
  `UCP-Agent` request header (platform-advertised) intersected with the manifest
  (business-advertised).
- **Over stdio there are no HTTP headers.** For the stdio transport the gem carries the
  agent's advertised UCP capability versions in the `initialize` params
  (`_meta`/clientInfo extension) instead of a header, and falls back to "offer all
  business-advertised versions, newest-first" if the agent advertises none. This gap was
  unaddressed in the original draft and is the reason negotiation lives in one
  `CapabilityNegotiator` regardless of transport.

## 11. Order lifecycle & webhooks

UCP's Order capability includes lifecycle webhooks (order placed/updated/fulfilled). The
original design had no inbound path. Added:
- `Portage::Ucp::Rack::WebhookEndpoint` — receives backend order-status callbacks, **verifies
  signature/HMAC before parsing body** (verify first, parse second),
  normalizes to `Portage::Ucp::Order`, and hands off to a consumer-registered
  `config.on_order_event` callback.
- Outbound agent notifications (telling the agent an order changed) are deferred with the
  rest of the client/outbound scope (§7.2) — receiving backend webhooks is in; being a UCP
  client is out.

## 12. Observability

**This section was aspirational from §0 through 2026-08-27** — it described the
intended shape before most of it existed. §23 reconciled it against the code
(finding only one of three promised event types actually fired, an
arguments-logged-before-auth ordering bug, and a correlation-id design that
would have collided across sessions) and §23/§24's steps 1–6 are what's below
now: what the gem actually does, not what it was meant to.

Every event is a single `Portage::Ucp::Observability.log(logger, event, **fields)`
call — one JSON line (`{"event" => ..., **fields}`), through a consumer-injected
`Logger`-like object (`config.logger`, defaults to `Logger.new($stdout)`). There
is no APM-specific instrumentation and no `config.event_sink` — see below.

**Event types, and where each actually fires:**
- `tool_call_received` — `Mcp::Server.call_tool`, emitted *before*
  `authorize`/`rate_limit` run. Carries `capability`, `action`, `correlation_id`
  only — deliberately no `arguments`, since this fires for every caller
  including ones that go on to fail auth (§23 step 1).
- `tool_called` — same call site, emitted only *after* both `authorize` and
  `rate_limit` pass. Carries `capability`, `action`, `correlation_id`, and the
  full `arguments` hash.
- `checkout_state_transition` — `Support::CheckoutState#record_checkout_status`,
  adapter-side. Only fires when the adapter is called through `Dispatcher`
  (which sets `[logger, correlation_id]` on it via `#ucp_observability=`
  immediately before each call, §23 step 3); an adapter invoked directly
  bypasses this and the event silently doesn't fire — there is no other call
  path today. Carries `checkout_id`, `status`, `correlation_id`.
- `order_webhook_received` / `order_webhook_rejected` — `Rack::WebhookEndpoint`
  (§11, §23 step 5), a plain Rack app never built through `Mcp::Server.build`
  and so structurally outside `mcp`'s own request hooks. Takes its own
  `logger:` (same `config.logger` default as everything else). `received`
  carries `order_id`/`checkout_id` on a verified payload; `rejected` carries
  `reason` (`invalid_signature` or `bad_request`) on the two rejection paths —
  never the request body, before or after signature verification.
- `capability_negotiated` — **not emitted.** `CapabilityNegotiator#negotiate`
  (§10) has no call site anywhere in the gem outside its own spec, so there's
  nowhere to log from; noted in `capability_negotiator.rb` for whoever builds
  that call site next. Dropped from the list above rather than promised and
  unfulfilled a second time.

**Correlation id is per-request, not per-session** (§23 step 2, §24). MCP's
Streamable HTTP transport is stateful and multi-session — one `MCP::Server`
serves many sessions — so memoizing an id anywhere per-process (the original,
wrong instinct) would stamp every session with the same value.
`Server.correlation_id_for(server_context)` instead reads the inbound W3C
Trace Context `traceparent` from `server_context[:_meta]` (SEP-414,
`MCP::TraceContext`, passed through by the `mcp` gem untouched) and falls back
to `SecureRandom.uuid` only when absent, so an agent that already traces its
own calls gets one trace across both sides. `tool_call_received`/`tool_called`
for one call share the id; two calls in one process never share a generated
one. `checkout_state_transition` and the webhook events carry a correlation
id the same way, threaded from the same request.

**Redaction.** `Observability::REDACTED_KEYS` (`payment_token`, `oauth_token`,
`authorization`, `email`, `first_name`, `last_name`, `phone_number`,
`street_address`, `extended_address`, `address_locality`, `address_region`,
`address_country`, `postal_code`) is applied recursively through any hash or
array nesting depth before a field reaches the log. `email` covers
`Identity` (§3, identity-linking results); the rest cover `PostalAddress`
(fulfillment destinations). `Money`/`Total` carry only amounts and currency
codes — no PII — so "Money-adjacent PII," this section's original phrase,
named no real key and is gone (§23 step 4).

**No `config.event_sink`.** §23 raised it as a possible seam for events that
fire outside an MCP request; §24 built the concrete case
(`Rack::WebhookEndpoint`) and found a dedicated interface unjustified —
threading the existing `config.logger` convention through one more
constructor (`logger:`, same default everywhere else) was the whole fix. If a
second, genuinely-outside-a-request producer shows up later, decide then
whether one new config option still isn't enough.

## 13. Testing strategy (expanded)

- Vendor UCP's OpenRPC/OpenAPI schemas (`source/services/shopping/*.json`) **into the repo**;
  validate generated manifest + tool schemas against them in CI, offline.
- ucpchecker.com is a **manual pre-release** check only — never a CI gate (external network
  dependency, brittle).
- WebMock/verifying doubles for the Shopify HTTP boundary; no live calls in unit specs.
- Idempotency spec: same `idempotency_key` twice → one mutation, identical result.
- Negotiation spec: HTTP-header path and stdio-`initialize` path both covered.
- Webhook spec: rejects unsigned/bad-HMAC payloads before parsing.

---

## 14. Multi-platform adapter feasibility (researched 2026-07-27)

The core gem (`Portage::Ucp::Adapter`) is protocol-only — no Shopify-specific logic lives
outside `portage-ucp-shopify`. This section records what it'd take to add WooCommerce and
Wix adapters on the same contract, so the gem's pitch ("works with any commerce
platform") is backed by checked API research, not assumed. Verdicts below are from
official developer docs, not guesses — see citations.

### Shopify (existing adapter, baseline)

Fully agentic end-to-end: Storefront GraphQL Cart API for cart/checkout (Shopify has no
separate Checkout object — checkout is the same Cart, per `portage-ucp-shopify/lib/portage/ucp/
shopify/adapter.rb`), `cartPaymentUpdate` + `cartSubmitForCompletion` for server-to-server
payment-token completion, Admin GraphQL for catalog search and order lookup. Single
hosted platform, per-store subdomain + app-install access tokens. `link_identity` not
implemented — Shopify's Customer Account API is a separate OAuth story, out of scope for
the generic adapter (see `portage-ucp-shopify/lib/portage/ucp/shopify/adapter.rb`'s class comment).

### WooCommerce — verdict: FEASIBLE end-to-end

Two APIs used together:

- **Store API** (`/wp-json/wc/store/v1/...`) — headless, unauthenticated by design
  ([overview](https://developer.woocommerce.com/docs/apis/store-api/),
  [cart tokens](https://developer.woocommerce.com/docs/apis/store-api/cart-tokens/),
  [checkout](https://developer.woocommerce.com/docs/apis/store-api/resources-endpoints/checkout/)).
  Session identity carried via a `Cart-Token` header instead of cookies — built
  explicitly for headless use. Full server-side line-item CRUD
  (`add-item`/`remove-item`/`update-item`) maps directly to `create_cart`/`update_cart`/
  `cancel_cart`. `POST /checkout/:id` "attempts payment and returns the result," taking a
  gateway-specific `payment_data` array (e.g. Stripe's `stripe_source` token) — this maps
  to `complete_checkout(payment_token:)`, but the payload shape is gateway-dependent, so
  the adapter needs a per-gateway `payment_data` builder rather than one fixed shape.
- **REST API** (`wc/v3`, [reference](https://woocommerce.github.io/woocommerce-rest-api-docs/v3.html)) —
  HTTP Basic (Consumer Key/Secret) or one-legged OAuth 1.0a, generated per-store. `GET
  /products` and `GET /orders/<id>` map directly to `search_catalog`/`get_product`/
  `get_order`.

Gaps: no native customer-OAuth for third-party apps found in core WooCommerce docs —
`link_identity` would need a WordPress plugin (e.g. WP OAuth Server / JWT auth), not
something core WooCommerce provides. And **no central host**: WooCommerce is
self-hosted per-merchant WordPress, so unlike Shopify's `{shop}.myshopify.com` pattern,
the adapter's config must carry a per-store `base_url` plus per-store Consumer
Key/Secret (and know which payment gateway plugin is active, to shape `payment_data`).

### Wix — verdict: PARTIALLY FEASIBLE — checkout completion is blocked

Catalog ([Catalog V3](https://dev.wix.com/docs/api-reference/business-solutions/stores/catalog-v3/introduction)),
cart ([Cart object](https://dev.wix.com/docs/api-reference/business-solutions/e-commerce/purchase-flow/cart/cart-object)
— a genuine server-side headless resource, full CRUD, no cookie/session dependency), and
order lookup ([Orders API](https://dev.wix.com/docs/api-reference/business-solutions/e-commerce/orders/order-billing/introduction))
all map cleanly to `search_catalog`/`get_product`/`get_cart`/`create_cart`/`update_cart`/
`cancel_cart`/`get_order`. Identity has a real story too — OAuth2+PKCE for members
([setup guide](https://dev.wix.com/docs/go-headless/get-started/setup/authentication/create-an-oauth-app-for-visitors-and-members)) —
mapping reasonably to `link_identity(oauth_token:)`.

**But `complete_checkout(payment_token:)` cannot be implemented as a server-to-server
call.** Per Wix's own [headless redirect guide](https://dev.wix.com/docs/go-headless/project-guides/wix-hosted-pages/redirect-using-the-rest-api):
"To take advantage of Wix's checkout services, you need to redirect to a Wix-hosted
checkout page using the Redirects API... The response contains a single-use redirect
session URL in `redirectSession.fullUrl`... Redirect your visitor to the URL provided."
The one API that looks adjacent — [Create Order](https://dev.wix.com/docs/api-reference/business-solutions/e-commerce/orders/orders/create-order) —
is explicitly scoped to recording manual/external-system orders after the fact ("for
phone or email sales... For standard online purchases, orders are created automatically
through the checkout flow"), not processing a live charge. No documented API accepts a
third-party tokenized payment credential and marks a Wix order paid. This is inferred
from Wix's product architecture (their checkout UI is the only thing wired to process
payment), not a quoted contractual ban — flagging that distinction, not asserting it as
a stated policy.

Net effect: a Wix adapter can implement every UCP capability except a truly agentic
`complete_checkout` — that step would have to surface a redirect URL to the buyer and
poll/webhook for the resulting order, which isn't the same contract as Shopify/Woo's
server-to-server completion. Whether that's acceptable depends on whether UCP's spec has
a sanctioned redirect-based completion fallback; not something to paper over silently if
a Wix adapter is ever built.

### Cross-platform summary

| Capability | Shopify | WooCommerce | Wix |
|---|---|---|---|
| Catalog search/lookup | Admin GraphQL | REST API v3 (Consumer Key/Secret) | Catalog V3 (OAuth/API key) |
| Headless cart CRUD | Storefront GraphQL Cart | Store API + Cart-Token (no auth) | Cart object, full REST/SDK CRUD |
| Checkout creation | Same Cart object | Store API `/checkout` | eCommerce `Create Checkout` |
| **Payment-token completion** | **Yes** — `cartPaymentUpdate` + `cartSubmitForCompletion` | **Yes** — `POST /checkout/:id` w/ gateway `payment_data` | **No** — redirect to Wix-hosted checkout required |
| Order lookup | Admin GraphQL | REST API `wc/v3/orders/<id>` | Orders/Order Billing API |
| Identity OAuth | Not implemented (out of scope, separate API) | Not native (needs WP plugin) | Native OAuth2+PKCE for members |
| Connection model | Per-store subdomain + app-install token | Per-merchant WP base URL + Consumer Key/Secret (no central host) | Single hosted API, per-site OAuth app |

**Bottom line:** Shopify and WooCommerce adapters can both complete checkout fully
server-to-server. Wix cannot — its checkout step is redirect-only by design. Any
"works with any platform" claim in the gem's description should state this asymmetry
explicitly rather than imply uniform agentic checkout across all three.

### Target platform backlog (noted 2026-07-27, not yet researched)

User asked to record the platform list from
[Vercel's Next.js Commerce template gallery](https://vercel.com/templates/next.js/nextjs-commerce)
as the backlog of platforms this gem should eventually cover adapters for. Listed as
given, not yet cross-checked against feasibility the way Shopify/WooCommerce/Wix were
above:

- Shopify — **done**, existing adapter (`portage-ucp-shopify`).
- BigCommerce
- Ecwid by Lightspeed
- Geins
- Medusa
- Prodigy Commerce
- Saleor
- Shopware
- Swell
- Umbraco
- Wix — **researched above**, partially feasible (checkout redirect-only, see verdict
  above). Not yet built.
- Fourthwall
- Taobao/Tmall, JD.com, Pinduoduo — added 2026-09-09, see §28 for scope note
  (regulatory/data-residency questions on top of the usual API-shape check).

None of BigCommerce/Ecwid/Geins/Medusa/Prodigy/Saleor/Shopware/Swell/Umbraco/Fourthwall/
Taobao-Tmall/JD.com/Pinduoduo have had their headless cart/checkout/payment-token/order
APIs checked yet — treat any
assumption about their feasibility as unverified until researched the same way §14 did
for WooCommerce and Wix (official docs, cited, verdict per capability). WooCommerce was
researched in this same session but isn't on Vercel's list — keep it in the backlog
regardless, since it's already speced as feasible.

---


## 15. Buying without a URL (added 2026-08-07)

`portage buy <url>` assumes the shopper already knows the shop. The common case
doesn't: "buy me a snowboard" names a product, not a merchant. `portage find`
fills that gap, and URL-less `portage buy` runs it and then buys the picked
offer.

**Pipeline.** Search backends propose candidate URLs → collapse to origins, one
per host → `GET /.well-known/ucp` on each → search the survivors' catalogs →
merge and rank the offers (buyable stores first, then cheapest).

**Search backends use documented APIs, never a results page.** Parsing
`html.duckduckgo.com/html/?q=` or a Google SERP is the same class of ToS
violation §9 already refuses to commit against a merchant, and being scrupulous
about the shop while scraping the index would be incoherent. So: an allowlist
(`~/.portage/stores.yml` / `PORTAGE_STORES`), DuckDuckGo's Instant Answer API,
Brave's Search API, Google Programmable Search. Backends without credentials sit
out.

The cost of that rule is real and worth stating: the only keyless backend,
DuckDuckGo's Instant Answer API, answers *entity* queries rather than web
queries. `burton snowboards` resolves to burton.com; `snowboard` resolves to
nothing. Open-ended shopping needs a Brave or Google key. That's the honest
trade — narrow coverage by default rather than broad coverage by scraping.

**Probing is rate-limited and cached.** One request per candidate host,
throttled, capped at 12 candidates, with verdicts cached in
`~/.portage/discovery-cache.json` — misses for a day (the answer that changes
least and would be re-asked most), hits for six hours. A cached hit still
reconnects, since the next step needs a live session; only misses save work.
Without this, every search re-probes the same hosts and the CLI is a crawler.

**`--yes` cannot complete a purchase from a search result.** With a URL, the
shopper chose the merchant. Without one, a search ranker chose it, and blind-
buying the top-ranked offer from an unvetted host is how you end up owning a
counterfeit from a shop you've never heard of. So the merchant has to be named
by a person: either `--store`, or an interactive pick from the listed offers. A
piped or CI run with neither prints the offers and stops. This is the same
instinct as §9's refusal to mutate anonymously — the gate is on who chose, not
on what the flags say.

**Picked offers are bought by id.** `Buy` gained `--product-id`, and a picked
offer passes the product id straight through rather than re-running the catalog
search and hoping the ranking is stable. If the id isn't in the store's results,
nothing is bought — falling back to the top hit would buy something the shopper
never chose.

---

## 16. Post-purchase & shopper-agent backlog (added 2026-08-14)

Everything through §15 covers discovery-through-purchase. The gap on the other
side of `complete_checkout` — what the shopper's agent does *after* buying, and
around buying — is unresearched, same status as §14's platform list: recorded
as asked, not yet speced against real APIs. Grouped by where each lands in the
existing architecture:

**Order tracking & fulfillment**
- Shipment status/tracking number on an existing order — extends `get_order`
  (§3) rather than a new capability; Shopify/BigCommerce/WooCommerce all expose
  fulfillment/tracking data in their order APIs, unresearched which fields map
  cleanly.
- Where a platform doesn't expose tracking via its commerce API at all, a
  fallback path reading shipping-confirmation emails via an email MCP (e.g. the
  Gmail connector already in reach here) instead of a store adapter — client-
  side (`portage-ucp-client`) concern, not something a merchant's `Adapter`
  can back.
- Delivery-window notifications ("arriving soon" / "running late") need a poll
  or push loop against tracking state — either `portage-ucp-client` polling
  `get_order` on an interval, or wiring the carrier's own webhook into §11's
  order-lifecycle webhook handling. Push is preferable but carrier support
  varies; needs research per carrier before committing to either.
- Contacting the store's support — no adapter today models "open a support
  ticket" or "message the merchant." Would be a new capability
  (`dev.ucp.shopping.support`, contact/create-ticket actions) rather than a
  `get_order` extension; several platforms (Shopify, BigCommerce) don't expose
  this via their commerce APIs at all and would need a helpdesk integration
  (Zendesk/Gorgias) behind the adapter instead of the storefront API itself.

**Order changes**
- Cancelling an order and requesting a return/refund — the single biggest gap
  in this whole list. §11's order lifecycle only runs forward
  (`create → complete → fulfilled`); there's no `cancel_order`,
  `request_return`, or `refund` action anywhere in the `Adapter` contract.
  Every platform here (Shopify, BigCommerce, WooCommerce, Magento) has a real
  cancel/refund API; this isn't a feasibility question like reviews, it's a
  straightforward omission. Wants a `dev.ucp.shopping.order` extension
  (cancel/return/refund actions alongside the existing get) rather than a new
  top-level family, since it's the same resource as `get_order`.
- Stock/availability going stale between browsing and buying — `search_catalog`
  and `get_product` (§3) don't promise live inventory, and nothing re-checks
  stock right before `complete_checkout`. An adapter can complete a checkout
  for an item that sold out in between. Whether this is a new
  `check_availability` action or a required re-check inside `complete_checkout`
  itself is unresolved — leaning toward the latter, since a stale-stock
  failure belongs at the point of committing money, not as an extra call
  agents can forget to make.
- Digital goods delivery — `get_order` (§3) returns a `permalink_url`; nothing
  models handing back a download link or license key for non-physical
  products. The Etsy/Instagram adapters already surface a narrower version of
  this problem ("checkout is redirect-link only," §14) — full digital delivery
  is the same shape of gap, just unaddressed for platforms that do support a
  real checkout.

**Pricing**
- Discount/coupon codes at checkout — `create_checkout`/`create_cart` (§3)
  gaining an `discount_code:` param, applied by the adapter against the
  platform's own discount API (Shopify has one, WooCommerce/BigCommerce need
  checking). Distinct from `portage-ucp-shopify`'s existing merchant-side
  `create-discount` tool, which authors codes rather than redeeming them.
- "Is this the best price available" — not a single-store capability at all;
  it's `portage find`'s (§15) multi-store ranking applied to a product the
  shopper already has, not one they're searching for. Needs a "find this same
  item elsewhere" mode rather than new `Adapter` methods.
- Gift cards / store credit — adjacent to discount codes but a distinct
  payment-adjacent primitive (a balance that partially funds a checkout,
  rather than a code that adjusts a price), so it likely wants its own
  `gift_card_balance:`/apply param on checkout rather than being folded into
  `discount_code:`.

**Reviews**
- Leaving a product/order review post-purchase — no capability family for this
  either; would need a `dev.ucp.shopping.review` family (submit/edit, scoped to
  a completed order so an agent can't review something never bought). Shopify
  has no first-party review API (relies on apps like Judge.me/Yotpo/Loox —
  adapter would need to target one of those, unresearched which); WooCommerce
  reviews are native (WP comments API), BigCommerce has a native Reviews API.
  Per-platform feasibility unchecked, same as everything else in this section.

**Subscriptions & payment**
- Subscription listing/cancellation and billing-date tracking — no capability
  family exists for recurring orders today; `Adapter`'s catalog/cart/checkout/
  order/identity split (§3) has nowhere for this to live without a new
  `dev.ucp.shopping.subscription` family. Shopify Subscriptions, Recharge, and
  WooCommerce Subscriptions all model this differently — unresearched which
  can back a common contract versus needing per-platform escape hatches.
- Multiple payment methods per checkout — `complete_checkout`'s `payment_token`
  (§9) is already handler-agnostic in principle (any AP2/UCP payment handler
  token), so this may already be "just" a client-side UX question — letting
  the shopper pick which tokenized handler to use — rather than a gem change.
  Needs confirming against a real multi-handler flow before assuming so.
- Crypto payment support — same boundary as above: `payment_token` doesn't
  care what funded it, so a crypto-backed UCP/AP2 payment handler should flow
  through unchanged *if* one exists and produces a compliant token. No such
  handler has been checked; this is a "does the ecosystem have one" research
  item, not a gem-side one.
- Saving a payment method for reuse — this is the one item here that directly
  presses on §9's boundary rather than sitting comfortably inside it.
  `payment_token` is documented as **single-use**; "save it and reuse it"
  either means something different (a PSP-issued *reference* — Stripe's saved
  PaymentMethod id, a card-network token vault id — that gets exchanged for a
  fresh single-use `payment_token` at each `complete_checkout`) or it means
  reusing the same token twice, which §9 already forbids and no adapter should
  be made to do. The gem stores only the opaque reference, never the
  underlying credential — same posture as manifest signing (§7/§9: "never
  generates/stores keys implicitly"), extended to payment references. This
  only works at all if the shopper has a persistent identity to hang the
  reference off of, which is what `Adapter`'s existing identity-linking
  methods (§3) are for — OAuth here means linking the shopper's identity with
  the merchant/PSP once, not re-authenticating per purchase. Concretely this
  wants a `dev.ucp.shopping.payment_method` family (list/save/delete a
  reference, scoped to a linked identity) plus a hard rule that
  `save_payment_method` never accepts anything that looks like raw card data —
  the existing `PaymentTokenGuard` Luhn/format check (§9) should run here too,
  not just on `complete_checkout`. Deletion/revocation needs to be a first-
  class action, not an afterthought — a saved reference is a standing liability
  the single-use token never was, and rate limiting on lookups against it
  matters more here than anywhere else in the gem.
- Saving a shipping address for reuse — same shape as the payment-method item
  directly above (opaque reference, scoped to a linked identity, deletion as
  a first-class action), and the two should ship together or not at all: a
  reusable payment reference with no reusable address just re-prompts for
  address every time, which defeats half the point of "save for reuse." No
  PCI-style boundary here, but it's still PII at rest, so the same never-
  generates/stores-secrets-implicitly posture applies to whatever encrypts it.

**Privacy & data lifecycle**
- Once the gem persists *anything* tied to a shopper — the payment-method and
  address references above, plus the identity-linking `Adapter` methods (§3)
  that already exist — it takes on a GDPR/CCPA right-to-erasure obligation it
  didn't have while everything in scope was a single-use token. There is
  currently no `delete_shopper_data` capability to discharge that obligation.
  This should land in the same roadmap step as saved payment methods/addresses
  (§8 revised ordering: security is foundation, not retrofit) rather than
  after — shipping persistence without a deletion path is the mistake to
  avoid, not a follow-up to fix later.

None of the above is scoped or estimated — recorded so it doesn't get lost, in
the same spirit as §14's platform list, not as a commitment to build any of it
next.

---

## 17. Adapter conformance kit (added 2026-08-20)

Every item in §16 is a shopper-facing capability gap. This one isn't — it's a
process gap, and arguably a more urgent one given who this gem is actually
for. The README says the real audience is third-party adapter authors, not
the shipped adapters; §7's adapter-contract-evolution decision (default-raise,
advertise-if-overridden) makes it *easy* for a third-party `Adapter` subclass
to compile and run while silently satisfying the contract wrong — a capability
that's advertised but returns malformed data, breaks idempotency, or leaks a
`payment_token` into a log line the subclass author wrote, not the gem.

Nothing currently checks a third-party `Adapter` against the contract before
its capability shows up in a manifest. `Portage::Ucp::SchemaValidator` (see
README, "Spec conformance") validates *wire output* against UCP's schemas, but
that's necessary, not sufficient — schema-valid output can still violate §9
(idempotency not actually deduped, a PAN slipping past a hand-rolled guard
that isn't the shared `PaymentTokenGuard`) or lie about what it fulfilled. A
conformance kit — a shared rspec/shared-examples suite an adapter author runs
against their own `Adapter` instance, covering the contract's behavioral
guarantees (not just its JSON Schema shape) — is the missing piece that turns
"any backend that implements `Adapter`" from a README claim into something
checked. Unscoped; noted here because it's easy to miss when every other gap
in this log is a capability, not a test suite.

**Built (2026-08-27):** `Portage::Ucp::RSpec` (`lib/portage/ucp/rspec.rb`) —
an `it_behaves_like "a portage adapter"` shared-examples suite covering
exactly the three failure modes named above: idempotency dedup (repeat
`create_checkout` with the same key, assert identical output), the PAN guard
(assert a Luhn-valid raw card number never reaches the adapter's
`complete_checkout` — this is a `Dispatcher`-level guarantee, not an
`Adapter`-level one, so the kit routes every call through a real `Dispatcher`
rather than calling the adapter directly, the same as a real MCP client
would), and wire conformance (validate `create_checkout`'s output against
`schemas/shopping/checkout.json` via the existing `SchemaValidator`). An
`OutOfStockError` example is opt-in (`let(:out_of_stock_product_id)`) since
not every adapter's test double can represent a sold-out line on demand.

Ships alongside `Portage::Ucp::ReferenceAdapter` (`lib/portage/ucp/
reference_adapter.rb`) — the in-memory adapter roadmap §8 step 1 called for
and this section's own first paragraph didn't have: `spec/support/
fake_adapter.rb` proved the protocol layer in the core gem's own specs since
early on, but stayed test-only and catalog/cart/checkout/order only.
`ReferenceAdapter` is the shipped, documented version — every capability
including `discount_codes_supported?`/`fulfillment_supported?`/
`link_identity` (the first adapter in this repo to back identity linking at
all) — and doubles as the kit's own fixture
(`spec/reference_adapter_conformance_spec.rb` runs the kit against it, so the
kit is exercised by CI, not just documented). `spec/support/fake_adapter.rb`
is left as-is rather than merged into it — narrower, purpose-built for the
core gem's own specs' existing expectations, and touching seven spec files'
worth of assumptions to de-duplicate two similar-shaped adapters wasn't this
pass's job.

**Wired (2026-08-27):** all seven adapter gems now run the kit against their
real `Adapter` through a real `Dispatcher` —
`spec/portage/ucp/<platform>/conformance_spec.rb` in each. Every one is
green, and the fixture each needs turned out to be one canned response (two
for BigCommerce/WooCommerce/Magento, whose `create_checkout` reads back what
it wrote), because the kit's reachable surface is narrower than the handoff
note in this section's previous revision assumed: the repeat-call example is answered from
`Support::Idempotency`'s in-process table without a second HTTP call, and the
PAN example is rejected by `PaymentTokenGuard` inside `Dispatcher` before
`complete_checkout` runs at all. So no `cartPaymentUpdate`/
`cartSubmitForCompletion` sequence is ever fired, and no body-matching stubs
were needed. The handoff's step 3 was solving a problem the kit doesn't have.

What it *did* have was the failure mode step 3 was worried about, one level
up: the dedup example compared the two calls' output for equality, and a
fixed-response test double returns identical output whether or not the
adapter deduped anything — so the example would have passed for the wrong
reason on exactly the webmock setup every adapter author writes. Fixed in the
kit rather than worked around in each spec: when the adapter includes
`Support::Idempotency` (all seven do, and so does `ReferenceAdapter`), the
example now also asserts the key landed in the dedup table, which an adapter
that never deduped has no entry in. Verified against a deliberately
non-deduping `ReferenceAdapter` subclass that returns a constant checkout —
red on the table assertion, green before the fix. An adapter that dedupes
some other way gets a `warn` telling it to assert dedup itself, not a silent
pass.

Etsy and Instagram are worth calling out: they advertise checkout (both
override `create_checkout`/`get_checkout`) even though their checkout is a
redirect link, so the kit's checkout examples *run* there rather than
skipping — including the PAN example, which passes because the guard rejects
the token, not because their `complete_checkout` raises
`NotImplementedError`. That was the thing step 5 said to confirm rather than
trust.

**Still not built:** the kit has no discount or fulfillment examples, so
wiring it did *not* make the §18/§19 Shopify-only parity gap fail anywhere —
capability advertisement is checked, capability *behavior* isn't. Two
examples gated on `discount_codes_supported?`/`fulfillment_supported?` (they
would self-skip on the other six and run on Shopify + `ReferenceAdapter`) are
the next piece, and the honest version of the claim that this kit enforces
parity. Also unbuilt: enabling the opt-in `out_of_stock_product_id` example
per adapter — that one *does* reach `complete_checkout`, so it's the case
that genuinely needs stubs matching on request body.

**Handoff update (2026-08-27) — a live test store is now available, step 3's
decision changed:**

A real Shopify dev store (`ucp-test-bc2vif1p.myshopify.com`) is set up with
working credentials in the repo-root `.env` (`SHOPIFY_SHOP_DOMAIN`,
`SHOPIFY_ADMIN_ACCESS_TOKEN`, `SHOPIFY_STOREFRONT_ACCESS_TOKEN`,
`SHOPIFY_CLIENT_ID`/`SHOPIFY_CLIENT_SECRET`), verified live against the Admin
API. This makes step 3's stub-vs-fake-client choice moot for a first pass:
point `conformance_spec.rb`'s `Client.new(...)` at the real store via `ENV`
instead of webmock, and the three sequential GraphQL mutations
(`cartCreate` → `cartPaymentUpdate` → `cartSubmitForCompletion`) just get real
responses in order — no body-matching stubs or fake in-order client needed.
`existing_product_id: "gid://shopify/Product/8379425259567"` ("The Minimal
Snowboard", 50 in stock, `availableForSale: true`) is a known-good candidate
already confirmed via a live Admin API query.

Caveats for whoever picks this up:

- `spec_helper.rb` currently has `WebMock.disable_net_connect!` — a live-store
  conformance spec needs that host allowed (`WebMock.disable_net_connect!
  (allow: "ucp-test-bc2vif1p.myshopify.com")`) or the live spec split into its
  own helper/tag so the rest of the suite stays hermetic. Decide which before
  writing the spec — same "decide before, not mid-write" rule as step 3
  originally called out.
- The Admin token is **not static** — it's fetched via
  `Portage::Ucp::Shopify::AccessTokenFetcher` (OAuth `client_credentials`
  grant against `client_id`/`client_secret`; see README "Fetching an Admin
  token from a custom app's client credentials") and expires in ~24h
  (`rake shopify_access_token` regenerates it). A CI run of a live-store spec
  needs either a fresh token fetched at run time or this to stay a
  local/manual-only spec — don't assume the current `.env` token is still
  valid by the time this is picked up.
- Local toolchain note, not store-related: this repo's `.mise.toml` pins
  ruby 3.4.9, and `bundle install` under it failed two different ways before
  it worked — (1) json 2.21.1/2.21.2 doesn't compile against ruby 3.4's
  headers (`rb_hash_bulk_insert`/`rb_str_to_interned_str` redeclared static);
  fixed by pinning `gem "json", "2.18.1"` in `portage-ucp-shopify/Gemfile`.
  (2) the mise-installed ruby 3.4.9 had resolved to an x86_64 (Rosetta) build
  on an arm64 Mac, cross-contaminating native exts with the arm64 ruby on
  PATH (`bigdecimal.bundle ... incompatible architecture`); fixed by
  `mise uninstall ruby@3.4.9 && mise install ruby@3.4.9` to get a native arm64
  build, then a fresh `bundle install`. If `bundle exec rspec` throws a
  LoadError mentioning architecture, check `mise exec -- ruby -v`'s platform
  suffix before chasing anything gem-level. Separately, `bundle exec` under
  the *bare* `ruby`/`bundle` on PATH resolves to a different, un-pinned mise
  ruby (3.3.9) than the one `.mise.toml` asks for — always run specs via
  `mise exec -- bundle exec rspec`, not `bundle exec rspec` alone, or it
  silently loads against gems that were never installed for that Ruby.

**Wired and green (2026-08-27):** `portage-ucp-shopify/spec/portage/ucp/
shopify/conformance_spec.rb` runs the kit against the live store per the
plan above (`WebMock.disable_net_connect!(allow: shop_domain)` scoped to
this file's own `around` block, `.env` sourced manually since neither this
repo nor the adapter gem carries a dotenv dependency; every example
self-skips when `SHOPIFY_SHOP_DOMAIN` is absent, so a checkout with no live
store configured still passes). `bundle exec rspec.rb`'s prediction from the
original handoff held — it caught four real bugs, none of them webmock's
fixed-response-body limitation, all of them "the real API doesn't return
what our stubs pretended it would":

1. **`ProductVariant#price`/`#compareAtPrice` are the bare `Money` scalar**
   (a decimal string), not a `MoneyV2` object — Admin API 2026-04 rejects
   `{ amount currencyCode }` sub-selections on them. `Mapper#variant` now
   takes the product's own currency (from `priceRange`, shared by every
   variant) and builds the `Price` from the scalar directly
   (`Mapper.scalar_price`).
2. **`ProductCompareAtPriceRange`'s fields are `minVariantCompareAtPrice`/
   `maxVariantCompareAtPrice`**, not `minVariantPrice`/`maxVariantPrice`
   (those names are `ProductPriceRangeV2`-only, and were copy-pasted onto
   the compare-at query and mapper).
3. **Storefront's `Cart#deliveryGroups` is a paginated connection**
   (`CartDeliveryGroupConnection`, needs `(first: N) { nodes { ... } }`),
   not a bare list — `queries.rb` and `Mapper#checkout_fulfillment` both
   assumed the latter (§19 confirmed the *mutation* shapes live but never
   actually exercised a cart with delivery groups against the query shape).
4. **`Cart#cost.totalTaxAmount` is nullable** — a fresh cart with no
   shipping address/tax context returns `null`, not a zeroed `MoneyV2`;
   `Mapper#totals` crashed on it (`nil["amount"]`) rather than treating
   absent tax as zero (which `Support::Totals.summary` already handles
   correctly once given an actual `0`).

None of these were catchable by `adapter_spec.rb`'s hand-rolled webmock
fixtures, which fabricate response shapes by hand — they're exactly the
"schema-valid-looking test double, wrong-shaped real API" gap §17 exists to
close. Every affected fixture (`adapter_spec.rb`, `mapper_spec.rb`) updated
to match the real shapes; a new `mapper_spec.rb` case locks in the null-tax
handling.

**A fifth thing surfaced that isn't a bug, but is a real conformance-kit
gap:** the kit passed one `existing_product_id` to every example, but
Shopify genuinely needs two different ids for "the same" item —
`get_product`/`search_catalog` go through the Admin API's `Product` node,
while `create_checkout`'s `cart_lines` feeds straight into Storefront's
`CartLineInput#merchandiseId`, a `ProductVariant` GID (see `Mapper`'s
top-of-file note — this was already known, just never exercised against a
real store end-to-end). Fixed by giving the kit itself
(`Portage::Ucp::RSpec`, `lib/portage/ucp/rspec.rb`) an `existing_variant_id`
let that defaults to `existing_product_id` — a no-op for every other
adapter, where the two are the same id — and threading it through the
checkout-side examples instead of `existing_product_id`. Shopify's
conformance spec sets both explicitly (`gid://shopify/Product/...` /
`gid://shopify/ProductVariant/...`).

**Still not built:** the other six adapters (step 5 of the original
handoff) — Wix/WooCommerce/BigCommerce/Magento (cart+checkout+order only)
and Etsy/Instagram (no checkout capability advertised at all). None of them
have a live test store the way Shopify now does, so each would need either
its own sandbox credentials or a decision to run the kit against webmock
stubs there instead (accepting the "passes for the wrong reason" risk
this section originally flagged for Shopify, now resolved for Shopify only).

---

## 18. Discount codes (added 2026-08-20)

Next §16 item picked up after order cancel/return/refund and the checkout
stock re-check: "Discount/coupon codes at checkout." Digital goods delivery
(the item listed just above it in §16) was considered first and rejected —
checked every vendored schema type a line item or order could plausibly carry
one on (`order_line_item.json`, `item.json`, `order_confirmation.json`) and
none has a download-link/license-key field or an `additionalProperties`
opening for one. Shopify itself has no native field either (digital delivery
there is entirely app-mediated). Building it now would mean inventing
non-spec wire data, which cuts against the whole point of vendoring UCP's own
schemas (§1) — that item stays parked in §16 until UCP's spec actually grows
a field for it.

Discount codes, by contrast, already have a full vendored extension schema —
`schemas/shopping/discount.json`, `dev.ucp.shopping.discount` — that extends
Cart and Checkout with a `discounts: {codes, applied}` field rather than
adding new top-level actions. That's a shape this gem hadn't needed before:
every existing capability (`capabilities/*.rb`) is a flat action-name → method
map, and `Capability#advertised_for?` only knows how to ask "is at least one
of these backing methods overridden?" A capability with no actions of its own
would never advertise under that check (`actions.values.any?` on an empty
hash is always `false`).

Rather than build out real `extends`/manifest-nesting machinery — the
capability model doesn't have one yet, manifest.rb doesn't even emit spec/
schema URLs for the capabilities that already exist, and inventing that
infrastructure for one capability is exactly the kind of speculative
generality this project tries to avoid — `Capability` gained a minimal
`predicate:` option: an extension capability can name an adapter method
(`Adapter#discount_codes_supported?`, default `false`) that `advertised_for?`
asks directly instead of inspecting `actions`. `dev.ucp.shopping.discount`
carries `actions: {}` and `predicate: :discount_codes_supported?`. This is the
smallest change that makes a field-only extension capability negotiable at
all; a real "extends" concept (spec/schema URLs, nested nesting in the
manifest) is still not built and should be designed properly if a second
field-only extension ever needs one, not extrapolated from this one example.

`create_cart`/`update_cart`/`create_checkout`/`update_checkout` all gained an
optional `discount_codes:` param, defaulting to `nil` — deliberately not `[]`,
so "the request didn't mention discounts" and "the request wants discounts
cleared" stay distinguishable at the Ruby layer the same way the wire schema
distinguishes "omitted" from "explicit empty array." Only the Shopify adapter
implements it (Storefront `CartInput.discountCodes` on create,
`cartDiscountCodesUpdate` on update, same full-replacement posture as
`update_cart`'s existing line-item handling) — BigCommerce/WooCommerce/
Magento/Wix/Etsy/Instagram are untouched, same incremental-by-adapter pattern
order cancel/refund already established. `AppliedDiscount#allocations` (the
per-target JSONPath breakdown) is left unpopulated by the Shopify mapper —
Storefront's `discountAllocations` doesn't cleanly resolve to a specific line
item index without a second per-line query this pass didn't add; noted here
rather than guessed at.

---

## 19. Fulfillment / shipping-option selection (added 2026-08-20)

Next capability gap picked up after order cancel/return/refund: letting an
agent pick a shipping rate or pickup location during checkout. Same shape of
problem discount codes solved — `schemas/shopping/fulfillment.json`
(`dev.ucp.shopping.fulfillment`) is a full vendored extension schema that
extends Checkout with a `fulfillment` field rather than new top-level
actions, so it reuses `Capability`'s `predicate:` option
(`Adapter#fulfillment_supported?`, default `false`) the same way
`dev.ucp.shopping.discount` does.

The extension is more structurally involved than discount codes, though:
`fulfillment.methods[]` covers both shipping and pickup, each method can
carry multiple merchant-generated destinations (addresses/retail locations)
and groups (packages), and each group carries its own list of priced
`FulfillmentOption`s the agent chooses from via `selected_option_id`. That
required five new value objects beyond the container itself
(`PostalAddress`, `ShippingDestination`, `RetailLocation`,
`FulfillmentOption`, `FulfillmentGroup`, `FulfillmentMethod`) — this gem had
no address type at all before this, despite `types/postal_address.json`
existing in the vendored schemas since day one; nothing had needed it yet.

Naming collision to flag: the extension's container type is called
`fulfillment` in the schema, same as `Order#fulfillment` (the *post-purchase*
delivery-tracking container — expectations/events, already modeled as
`Portage::Ucp::Fulfillment`). These are genuinely different things at
different points in the lifecycle — one is "which shipping method do you
want," the other is "here's what shipped and when" — so the new container is
`Portage::Ucp::CheckoutFulfillment`, not a second `Fulfillment`. Its
`methods` field is `shipping_methods` internally (a bare `:methods`
Data.define member shadows `Kernel#methods`); `to_wire_h` maps it back to the
spec's `"methods"` key, same “internal name diverges from wire key” pattern
`AppliedDiscount#allocation_method` → `"method"` already established.

`create_checkout`/`update_checkout` both gained an optional `fulfillment:`
param, `nil` by default — same omitted-vs-explicit distinction the
`discount_codes:` param made, though what a non-nil value *means* differs by
direction: on create it's the agent's requested method types plus which line
items go where (the merchant fills in destinations/groups/options in the
response); on update it's the agent's `selected_destination_id`/
`selected_option_id` choices against what the merchant already offered.
`create_cart`/`update_cart` did **not** gain the param — Cart's schema has no
fulfillment extension point; shipping selection is checkout-only in the
vendored spec, unlike discounts which apply to both.

Shopify's mapping landed as its own follow-up commit, matching how discount
codes' contract and Shopify-implementation split. Storefront's Cart has no
"fulfillment method" concept above `deliveryGroups`, so the adapter
synthesizes exactly one `FulfillmentMethod` per checkout and maps each
Shopify deliveryGroup onto a `FulfillmentGroup` underneath it — a cart also
only ever carries the one buyer-submitted address, so `destinations` is
always `[]` or a single entry with a fixed id (`"current"`), never a real
list to choose between. The agent's address goes out via
`cartDeliveryAddressesAdd`, its `selected_option_id` choices via
`cartSelectedDeliveryOptionsUpdate` — both mutations' input shapes were
confirmed live against a real dev store (`ucp-test-bc2vif1p.myshopify.com`,
2026-08-21): cart created, address submitted via
`{ address: { deliveryAddress: {...} }, selected: true }`, delivery groups
came back populated with priced options, and the selection round-tripped via
`{ deliveryGroupId:, deliveryOptionHandle: }` with `selectedDeliveryOption`
reflecting the chosen handle. No shape changes needed. `cartPaymentUpdate`'s
`paymentMethod` sub-shape is still unconfirmed (roadmap step 5).

---

## 20. Catalog conformance (added 2026-08-27)

Auditing whether `search_catalog`/`get_product` actually round-trip through
UCP's own catalog schemas (`catalog_search.json`, `catalog_lookup.json`) —
the same conformance-gate posture §17 established for checkout — found they
didn't come close. `Product` had no `to_wire_h` at all: the dispatcher's
`wrap` (§5) only merges the `ucp` envelope onto a value object's own wire
hash, so a return value with no `to_wire_h` fell straight into the
"unstructured" fallback branch and was never schema-checked by anything.
Underneath that, the shape itself didn't match the spec — `Product` carried
a single `price`/`available` pair with `variants` as bare hashes, where
`types/product.json` requires `price_range` and `variants` (minItems: 1) of
real `types/variant.json` objects, and neither `search_catalog` nor
`get_product` wrapped their result in the required `{ucp, products}` /
`{ucp, product}` container at all (a bare array/Product doesn't validate
against `search_response`/`get_product_response`).

This mattered beyond spec purity: `types/variant.json` already models GS1
barcodes (`barcodes[]`), structured Size/Color axes (`options`/
`selectedOptions`), a `sku`, and both `plain`/`html` description formats,
and `product.json`/`variant.json` both carry a `metadata` field the spec
itself names as "business-defined custom data extending the standard
model" — every structured-attribute gap a business would actually hit
(GTINs, metafields, real option axes instead of an HTML blob) already had a
sanctioned home in the vendored spec. The gem just wasn't populating it.

**Fix, in order:**
1. New value objects — `Price`/`PriceRange` (the wire-shape counterpart to
   the arithmetic-only `Money`), `Description`, `Category`, `Media`,
   `OptionValue`/`ProductOption`/`SelectedOption`, `Rating`, and a real
   `Variant` — plus rewritten `Product`, both with `to_wire_h`. `barcodes`
   and `availability` stay plain wire-shaped hashes rather than their own
   Data types, same posture as `Adjustment#line_items`' inline hashes —
   the spec doesn't name them as standalone `$ref`s either.
2. `CatalogSearchResult` (`{products, messages}`) and `ProductDetail`
   (`{product}`) — the containers `search_catalog`/`get_product` actually
   need to return for `WireEnvelope.wrap` to produce a conformant
   `search_response`/`get_product_response`. Added a `dev.ucp.shopping.catalog`
   entry to `WireEnvelope::ENVELOPES` to match. `ProductDetail` doesn't
   model `catalog_lookup.json`'s `detail_product` extension (`selected`/
   `options` availability signals for interactive variant narrowing) —
   `Adapter#get_product`'s signature has no `selected:`/`preferences:`
   params to source it from yet; unresearched, same backlog posture as §16.
3. `SchemaValidator#errors_for` gained fragment support
   (`"path/to.json#/$defs/name"`) — `catalog_search.json`/
   `catalog_lookup.json` define several request/response shapes as sibling
   `$defs` rather than one schema per file, unlike `checkout.json`'s flat
   top-level shape. Resolves through the same `ref_resolver` every other
   cross-document `$ref` in these vendored schemas already uses, so a
   `$defs` entry `$ref`-ing a sibling `$defs` entry (`get_product_response`
   -> `detail_product`) still resolves correctly.
4. Two new conformance-kit examples (§17) validate `search_catalog`/
   `get_product` output against `search_response`/`get_product_response`,
   skipping when `dev.ucp.shopping.catalog` isn't advertised — same pattern
   as the existing `create_checkout` example.
5. Shopify: extended `PRODUCT_FIELDS` with `handle`/`tags`/`descriptionHtml`/
   `options`/`compareAtPriceRange` and each variant's `sku`/`barcode`/
   `selectedOptions`/`image`/`compareAtPrice` — all standard Storefront/Admin
   fields, no metafield config needed for GTINs or option axes. `barcode` is
   a single untyped Shopify string with no declared GS1 sub-standard;
   inferred from length (8/12/13 -> EAN/UPC/EAN-13) rather than asserted,
   falling back to bare `"GTIN"` for anything else rather than dropping the
   value. `ProductVariant` has no description field of its own — reuses the
   parent product's `Description`, same fallback shape as Wix's variant
   title falling back to the product's below.
6. Wix: V1 Catalog's `productOptions`/`choices` map onto `ProductOption`/
   `OptionValue`; `media.mainMedia` onto `Media`. A single-SKU product (no
   options) has no `variants` array in V1 at all — `product_variants`
   synthesizes one straight from the product-level fields, since
   `types/product.json` requires at least one. No barcode/GTIN field found
   in V1 Catalog's documented schema — left unmapped rather than guessed at,
   unresearched whether V3 exposes one.

**Deliberately not done:** the merchant-defined-metadata config DSL
(`Portage::Ucp::Shopify.configure { |c| c.metadata_field :color_hex,
metafield: "custom.color_code" } }`) that motivated this pass in the first
place. `Product#metadata`/`Variant#metadata` now exist as the wire target,
but nothing populates them yet — Shopify's `metafields(identifiers:)` can't
fetch-all, so populating them needs a per-adapter config surface (deferred,
not core-`Configuration`, per `mapper.rb`'s "nothing Shopify-shaped leaks
past this file") telling the query which metafields to ask for and how to
parse each one's `type` (string/json/dimension/measurement/...). Follow-up,
not blocked by anything above.

**Handoff — the metadata_field config DSL (do this next):**

1. New `Portage::Ucp::Shopify::Configuration` + `Portage::Ucp::Shopify.configure`/
   `.configuration` singleton (`portage-ucp-shopify/lib/portage/ucp/shopify/
   configuration.rb`, required from `shopify.rb` after `require_relative
   "shopify/version"`), mirroring core's own `Portage::Ucp::Configuration`
   pattern (`portage-ucp/lib/portage/ucp/configuration.rb`) exactly — a
   `@configuration ||= Configuration.new` memo, `configure { |c| yield }`.
   Don't touch core `Configuration` itself for this — it's already documented
   as adapter-agnostic (`registry`/`authenticator`/`rate_limiter`/...), and
   `Portage::Ucp::Shopify.configuration.metadata_fields` living on the
   Shopify-specific singleton is what keeps `mapper.rb`'s "nothing
   Shopify-shaped leaks past this file" posture intact — a Wix/WooCommerce
   consumer configuring their own adapter shouldn't see Shopify's config
   surface at all.
2. `metadata_field(key, metafield:)` appends `{key: key, namespace:,
   key: <metafield-part>}` (split `"custom.color_code"` on the first `.`) to
   an array on `Configuration`. Product-level and variant-level metafields
   need to be distinguishable — Shopify's Admin API exposes
   `metafields(identifiers:)` on both `Product` and `ProductVariant` as
   *separate* fields with separate cost, and a real catalog (this design-log's
   own examples — `color_hex` naturally varies per variant, `fabric_content`
   is usually product-wide) needs both. Decide the DSL shape for that split
   before writing code — e.g. `c.metadata_field :color_hex, from_variant_metafield:
   "custom.color_code"` vs a shared `metadata_field` with a `scope:` kwarg —
   don't discover it mid-implementation.
3. **The hard part:** `PRODUCT_FIELDS` (`portage-ucp-shopify/lib/portage/ucp/
   shopify/queries.rb`) is a `.freeze`'d constant built once at load time —
   `SEARCH_CATALOG`/`GET_PRODUCT` interpolate it the same way. Configured
   metafield identifiers aren't known until `Portage::Ucp::Shopify.configure`
   runs, which happens after the gem loads, so the metafields fragment
   (`metafields(identifiers: [{namespace: "custom", key: "color_code"}, ...])
   { key value type }`) can't live in the frozen constant — it has to be
   built per-call from `Portage::Ucp::Shopify.configuration.metadata_fields`
   and spliced into the query string (or built as a separate query fragment
   method `Queries.metafields_fragment(scope:)` that `Mapper`/`Client` compose
   at call time). Get this wrong and metafields configured after the first
   query silently never show up — worth a spec that configures
   `metadata_field` *after* requiring the gem (matching how a real consumer's
   own `config/initializers` would run) and asserts the sent GraphQL body
   actually contains the identifier, not just that the mapped output looks
   right against a hand-built fixture.
4. Shopify's `metafields(identifiers:)` response node is `{key, namespace,
   value, type}` — `type` is one of Shopify's ~20 metafield types
   (`single_line_text_field`, `json`, `dimension`, `measurement`,
   `number_decimal`, `list.single_line_text_field`, ...), each with a
   different value encoding (JSON needs `JSON.parse`; `dimension`/
   `measurement` are `{"value":..,"unit":..}` JSON strings; list types are
   JSON arrays of the scalar type). Decide up front how much of that table to
   actually parse vs. pass the raw string through — parsing every type is a
   real chunk of work on its own and probably isn't worth blocking the first
   version of this feature on. A reasonable first cut: parse `json`/
   `list.*`/`dimension`/`measurement` (the four where "raw string" would be
   actively wrong for an agent to consume), pass every other type through as
   the bare string.
5. Cost budget: each `identifiers:` entry adds to the query's GraphQL cost:
   Shopify caps `metafields(identifiers:)` at 250 identifiers per call.
   Nothing in this gem enforces that today (no configured metafields exist
   yet) — add a guard (raise, or truncate-and-warn) in
   `Portage::Ucp::Shopify::Configuration#metadata_field` or at query-build
   time once #3 lands, so a merchant with a long attribute list gets a clear
   error instead of a confusing GraphQL cost-limit rejection from Shopify
   itself.
6. Once product-level metafields work end to end (config -> query -> parsed
   value -> `Product#metadata`), repeat for variant-level onto
   `Variant#metadata` — same mechanism, different GraphQL field
   (`ProductVariant.metafields`), and confirm both can be configured
   independently per the DSL decision in step 2.
7. Not scoped here at all: Wix. V1 Catalog's REST product/variant shape has
   no documented metafields-equivalent extension point (Wix's closest analog
   is "custom fields" on V3, unresearched) — leave `Portage::Ucp::Shopify.configure`
   Shopify-only for now rather than trying to generalize the DSL across
   adapters before a second real backend proves out the shape.

## 21. The metadata_field config DSL, built (2026-08-27)

Did the §20 handoff, steps 1-6 (step 7, Wix, stays out of scope).

`Portage::Ucp::Shopify::Configuration` (`portage-ucp-shopify/lib/portage/ucp/
shopify/configuration.rb`) mirrors core's `Configuration` singleton pattern —
`Shopify.configure { |c| ... }` / `Shopify.configuration`, required from
`shopify.rb` right after `shopify/version`. `metadata_field(key, metafield:,
scope: :product)` splits `"custom.color_code"` on the first `.` and files the
entry onto a product- or variant-scoped array (`scope:` defaults to
`:product`) — the DSL-shape question from handoff step 2 resolved as a kwarg
rather than two separate method names (`from_variant_metafield:` etc.), since
both scopes share every other bit of validation (namespace-split, the
250-identifier cap) and a kwarg keeps that one code path. Raises
`InvalidMetadataField` past Shopify's 250-identifier `metafields(identifiers:)`
cap (handoff step 5) or an unrecognized `scope:`.

The frozen-constant problem (handoff step 3, "the hard part"): `PRODUCT_FIELDS`
became `PRODUCT_FIELDS_TEMPLATE`, still frozen, but now carries
`%<product_metafields>s`/`%<variant_metafields>s` placeholders that
`Queries.product_fields` fills via `format` on every call by reading
`Shopify.configuration.fields_for(scope)` fresh each time — so a query built
before `configure` runs and one built after differ, which is exactly what a
config-DSL surface needs (specced directly: `search_catalog_query` called
before and after `configure`, asserting the fragment only appears in the
second). `SEARCH_CATALOG`/`GET_PRODUCT` constants became
`Queries.search_catalog_query`/`.product_by_id_query` methods for the same
reason (`get_product_query` renamed to dodge `Naming/AccessorMethodName`) —
`Adapter#search_catalog`/`#get_product` call sites updated to match.

`Mapper#metafields_metadata` zips `Shopify.configuration.fields_for(scope)`
against Shopify's `metafields(identifiers:)` response array positionally
(same order the query requested them in) to build `Product#metadata`/
`Variant#metadata`, keyed by the DSL's `key:`, not Shopify's namespace/key —
nil when the fragment wasn't requested at all (the common, unconfigured
case), skipping any entry with no value set on that product. Value parsing
(handoff step 4) landed the "reasonable first cut" named in the handoff:
`json`/`dimension`/`measurement`/`list.*` get `JSON.parse`'d, everything else
(plain text, numbers, dates, refs) passes through as Shopify sent it.

Confirmed end to end with an adapter-level spec that calls
`Shopify.configure` *after* the gem's already required (matching a real
consumer's `config/initializers` timing, per handoff step 3's own worry) and
asserts the sent GraphQL body contains the configured identifier — not just
that a hand-built fixture maps correctly.

---

## 22. Roadmap review: what 1.0 still needs (added 2026-08-27)

`0.3.0` shipped (root `CHANGELOG.md`), and §8's original six roadmap steps
are all done, so this section is the re-plan: a proposed next-step list
checked against the code rather than against this log's own claims. Two of
the four items on it were already built and misstated; two are real. The
check also turned up two places where §9/§12 document behavior the gem
doesn't have, which matters more than any of the new features — a security
posture that's only true in the design log is worse than one that's
honestly absent.

**§12 has drifted from the code.** §12 says the gem "stamps a correlation
id per MCP session and includes it on every event." It does not — there is
no `correlation` anywhere in any `.rb` file, and `Observability`
(`portage-ucp/lib/portage/ucp/observability.rb`, 31 lines) is referenced by
exactly one non-spec file (`mcp/server.rb`). §12 also claims redaction of
"any `Money`-adjacent PII"; `REDACTED_KEYS` is three keys
(`payment_token`/`oauth_token`/`authorization`) and nothing handles PII.
Both need resolving in the same pass — either build them or narrow §12 —
and the correlation id in particular is a prerequisite for anything that
wants to group events into "one buy attempt" (see the console below), not a
nicety.

**`Checkout#links` is required by the schema and populated by nobody.**
`Link` (`value_objects.rb`) is defined against
`schemas/shopping/types/link.json` and has zero `Link.new` call sites in the
repo; `Mapper` returns `links: []`. Meanwhile Shopify's own query already
fetches `checkoutUrl` (`queries.rb`), *including* on the
`SubmitFailed { checkoutUrl errors { message } }` branch — which is exactly
the case where an agent hits a wall (3D-Secure, identity verification,
loyalty redemption) and the human has to finish in a browser. The data is
already in hand and thrown away one line later.

This is the whole of what a "handoff" feature needs, and it deliberately is
not a new `Portage::Ucp::Handoff` middleware or a `#to_handoff_url` that
mints a temporary signed URL of the gem's own. §9's never-generates-or-
stores-keys-implicitly rule applies: a gem that wraps a platform session
token in a URL it signs itself has become a credential issuer, with key
management, expiry, and revocation to own. Pass the platform's own URL
through as a `Link` instead. One unresolved detail: link.json's well-known
`type` values are `privacy_policy`/`terms_of_service`/`refund_policy`/
`shipping_policy`/`faq` — there is no "resume this checkout" type. The
schema permits unknown values (consumers "SHOULD handle unknown values
gracefully"), so this means picking a type string, documenting it, and
raising it with UCP rather than assuming a spec-blessed one exists.

**Idempotency exists; the gap is that it's in-process.**
`Support::Idempotency` already dedups per key under a per-key mutex, is
mixed into every adapter, and every mutating `Adapter` method already takes
`idempotency_key:` (§9a, §13's dedup spec). So "an agent retry could
double-charge" is not the current state for a single-process server. What
*is* true is the module's own top-of-file caveat: in-process only, so a
multi-worker deploy doesn't dedup across workers. The fix is to extract a
configurable `idempotency_provider` on `Configuration`, shaped like
`rate_limiter` — an interface plus today's in-memory implementation as the
default, and no bundled Redis, since §9 is explicit that the gem makes no
storage assumption. Worth doing before a scheduler (below) rather than
after: a scheduled purchase runs in a *different process* from the one that
scheduled it, which is precisely where the in-process table is worth
nothing.

**Inbound request signature verification is the one genuine security
hole.** Three signing/verification stories exist and none of them is this
one: `Manifest` signs the outbound `/.well-known/ucp` payload with a
consumer-provided `signer` and a current+next `signing_keys` set;
`Rack::WebhookEndpoint` verifies inbound backend webhooks by HMAC,
verify-first-parse-second; and `Authenticator` authenticates the *caller*
of a `tools/call`. What no code covers is verifying that an inbound agent
request carries cryptographic proof of user consent — the AP2/UCP
authorization story. `Authenticator` returning a truthy auth context proves
who is calling, not that a human agreed to the purchase, and no
`Authenticator` implementation can be made to prove the latter without
parsing signature headers this gem doesn't model.

So: a `Portage::Ucp::Security::Signature` class plus generic Rack
middleware that intercepts, verifies, and parses UCP request signature
headers. Two hard constraints, both already established elsewhere in the
gem and not to be re-litigated: verify before parsing the body (match
`WebhookEndpoint`'s posture exactly — an unverified body is untrusted
input, and parsing it first is the bug that posture exists to prevent), and
reuse the current+next key-set shape `Manifest` already defines rather than
introducing a second, differently-shaped key config on `Configuration`.
Unresearched, and to be pinned before writing code: which signature scheme
and header names UCP actually specifies today, and whether the vendored
`schemas/2026-04-08/` snapshot documents them at all — everything above is
the shape of the hole, not a claim about the wire format that fills it.

**Adapter growth is a confidence problem, not a count problem.** Seven
adapter gems exist (Shopify, Wix, WooCommerce, BigCommerce, Magento, Etsy,
Instagram), all researched in §14 — "broaden beyond Shopify and Wix" is
already done. The real state is §17's leftover: only Shopify has a live
test store, and the other six run the conformance kit against webmock stubs
with the passes-for-the-wrong-reason risk §17 flagged and resolved for
Shopify alone. When Shopify got a real store, the kit immediately caught
four real bugs plus a fifth structural gap (the `Product` vs
`ProductVariant` GID split). Assume the other six are hiding comparable
bugs. The ecosystem work worth doing is sandbox credentials for the six
already written, not an eighth adapter — adding one grows the surface that
*looks* tested without growing what is.

### New scope, not covered by §16

§16 catalogued post-purchase and shopper-agent gaps per order. Four asks
sit outside it, and two of them §16 has effectively already decided:

- **Buyer-side purchase journal** — genuinely new. Nothing records that a
  purchase happened: `Buy` (`portage-cli/lib/portage/cli/buy.rb`) builds a
  report hash and prints it, `complete_checkout` has no journal hook, and
  `dev.ucp.shopping.order` has `get_order` but no list/enumerate action, so
  a buyer can only re-fetch order ids it already kept. Wants an append-only
  record written at the `complete_checkout` boundary (not in the CLI's print
  path) carrying store origin, `source` (`native_ucp` vs
  `adapter:<platform>`), product id, quantity, amount in **minor units plus
  currency** via `Support::Amounts` (never a float), order id, idempotency
  key, timestamp.
- **An admin/console panel** — also new, and blocked on the §12 drift
  above rather than on any UI work. Today's events are
  `logger.info(JSON)`, fire-and-forget, with no sink interface, no event
  store, and no correlation id, so a panel built now would be a log
  scraper. Two security constraints, stated here so they aren't discovered
  later: every field rendered must go through `Observability.redact` (a
  panel is a new place for `payment_token`/`oauth_token`/`Authorization` to
  escape, including into a browser's devtools payload), and the panel needs
  its own session auth — `Authenticator` guards MCP calls, not a web UI,
  and the process holding the panel also holds live platform admin
  credentials in its env. Localhost-bound by default; remote exposure an
  explicit opt-in.
- **Scheduled purchases** — the blocker is already named in §16's
  saved-payment-method entry, and its answer already decided there:
  `payment_token` is single-use and `PaymentTokenGuard` rejects anything
  PAN-shaped, so there is no way to stash a token and spend it later. An
  unattended purchase needs an opaque PSP-issued *reference* exchanged for
  a fresh single-use token at each `complete_checkout`, hung off a linked
  identity — i.e. the `dev.ucp.shopping.payment_method` family, which §16
  also says must ship together with saved addresses and with
  `delete_shopper_data`. Scheduling is therefore not a small feature; it is
  downstream of that whole persistence-and-erasure step. The scheduler
  itself then needs the cross-process `idempotency_provider` above, plus a
  decided policy for price/stock drift between schedule time and run time
  (max-price guard, `OutOfStockError` handling, and an explicit
  skip/notify/proceed rule). No daemon or runner exists anywhere in the
  repo today — every gem is a library plus a stdio exe.
- **Switching between suppliers** — §16 already ruled on this under "is
  this the best price available": not an `Adapter` concern at all, but
  §15's `portage find` multi-store ranking pointed at an item the shopper
  already has, as a "find this same item elsewhere" mode. What that mode
  still needs, and what neither §15 nor §16 resolved: an offer-identity key
  (nothing today can say two products from two stores are the same thing),
  and a policy for comparison cost, since landed price including shipping
  and tax is only known after `create_checkout` — comparing N suppliers
  properly means N speculative checkouts, i.e. rate-limit pressure and
  abandoned carts visible to real merchants. A catalog-price-only ranking
  that only checks out the top two is the obvious compromise, unvalidated.

**Persistence is the common dependency.** Three of those four need durable
state and the repo has none: the only thing written to disk anywhere is
`portage-cli`'s `~/.portage/` pair (`ProbeCache`'s `discovery-cache.json`
and the hand-curated `stores.yml`), both ad-hoc JSON/YAML, and
`Support::Idempotency`/`Support::CheckoutState` are both in-process hashes.
One injectable store abstraction, consumer-swappable in the
`rate_limiter`/`authenticator` mold, decided once — otherwise the journal,
the console, and the scheduler each grow their own incompatible one. None
of it belongs in core `portage-ucp`, which stays a dependency-light
adapter-agnostic library (§2): a console shipping Rack and a database
inside core would break that, so these want their own gems.

### Handoff — the order to build in (do this next)

1. **Populate `Checkout#links`** from each platform's native checkout URL,
   starting with Shopify's already-fetched `checkoutUrl` (both the success
   and `SubmitFailed` branches — the failure branch is the handoff case
   that matters). Decide and document the `type` string first per the
   link.json note above. Smallest commit on this list and unblocked by
   everything else.
2. **Extract `idempotency_provider`** onto `Configuration` with today's
   in-memory `Support::Idempotency` as the default implementation. No new
   runtime dependency. Spec that two providers are interchangeable under
   §13's existing same-key-twice test.
3. **Reconcile §12 with the code**: add the per-session correlation id and
   an event-sink interface on `Observability` (so a consumer can receive
   events rather than only log them), or narrow §12's claims to what
   exists. Do not leave the log claiming an unbuilt security-adjacent
   behavior either way. Same pass: decide what "`Money`-adjacent PII"
   redaction actually means and either implement or drop it.
4. **Research, then build, `Portage::Ucp::Security::Signature`**: pin
   UCP's actual signature scheme and header names against the vendored
   schemas (or the live spec, dated in this log per §1's convention) before
   writing code. Verify-before-parse; reuse `Manifest`'s current+next key
   set. This is the 1.0 blocker of the four.
5. **Sandbox credentials for the six webmock-only adapters**, one at a
   time, running the §17 kit against each. Expect bugs of the same class
   Shopify's real store surfaced. Prefer this over an eighth adapter.
6. **The storage abstraction**, then the purchase journal on top of it.
   Journal first, console second — the console reads the store, never the
   logs.
7. **`dev.ucp.shopping.payment_method` + saved addresses +
   `delete_shopper_data` as one step** (§16's own instruction: shipping
   persistence without a deletion path is the mistake to avoid), and only
   then a scheduler. Anything that automates spending money without that
   step in place is either storing a credential it shouldn't or reusing a
   single-use token §9 forbids.
8. **The find-it-elsewhere mode** last, since it needs an offer-identity
   decision that nothing else on this list depends on.

---

## 23. Handoff — reconciling §12 with the code (added 2026-08-27)

§22 step 3, worked up against the code before touching it. The drift is
wider than "the correlation id is missing," the obvious fix for the
correlation id is wrong, and the audit turned up an ordering bug in
`Mcp::Server.call_tool` that matters more than either.

**Only one of §12's three event types exists.** §12 promises "tool called,
capability negotiated, checkout state transition." The single
`Observability.log` call site in the whole gem is `tool_called` in
`Mcp::Server.call_tool`. `CapabilityNegotiator` (§10) never touches
`Observability`; checkout transitions happen in
`Support::CheckoutState#record_checkout_status`, which is adapter-side
bookkeeping with no logger in reach. Emitting the other two means giving
`Dispatcher` (which today takes only `adapter:`/`registry:`) and the
`CheckoutState` mixin a logger and a correlation id — i.e. the missing
events are a plumbing change through the whole call path, not two more log
lines next to the first.

**Arguments are logged before authorization runs.** In `call_tool`, the
`tool_called` event — including `arguments: kwargs` — is emitted *above*
the `authorize`/`rate_limit` pair, so a caller that fails authentication
and a caller that passes both write to the log identically. Any unauthorized
peer that can reach the endpoint can therefore put attacker-chosen content
into the operator's logs (and, once §22's console exists, onto an operator's
screen) at whatever volume the rate limiter would otherwise have refused,
since the limiter runs after the write too. Fix by emitting a minimal
pre-auth event (capability, action, correlation id — no arguments) and
logging the full argument hash only after `authorize` and `rate_limit` have
both passed. This is the item to do first in this section: it needs no
design decisions, and every event-fan-out feature below makes it worse.

**The obvious correlation-id fix is wrong.** `Mcp::Server::Context` is
built once inside `Server.build`, which is once per process, not once per
session. `mcp` 0.25.0's Streamable HTTP transport is explicitly stateful and
multi-session (`max_sessions`, `session_idle_timeout`,
`session_request_validator`), so one `MCP::Server` object serves many
sessions; memoizing an id onto `Context` would stamp every session in the
process with the same value. That is worse than having none — it reads like
a session trace and isn't. Under stdio the same code would look correct,
which is how it would survive review.

**Take the id from `_meta`, don't invent one.** `mcp` 0.25.0 ships
`MCP::TraceContext`: the MCP spec reserves the un-prefixed `_meta` keys
`traceparent`/`tracestate`/`baggage` for W3C Trace Context (SEP-414), the
SDK guarantees they pass through incoming request `_meta` untouched, and
handlers read them from `server_context[:_meta]`. So the correlation id
should prefer an inbound `traceparent` and generate one only when absent,
rather than portage defining a competing field — an agent that already
traces its own calls then gets one trace across both sides, which is the
whole point of the id. Note `MCP::ServerContext` has no `session_id`
accessor: it exposes `related_request_id` and forwards `method_missing` to
the consumer-supplied context hash. Per-*request* correlation is therefore
available today; per-*session* is only available if the consumer put
something in that hash or the transport's session id is threaded in
deliberately. Decide which §12 is actually promising — per-request plus
inbound `traceparent` is honest and buildable now, and if per-session stays
the goal it needs a documented consumer duty rather than a claim the gem
can't keep on stdio.

**The event sink needs a reason to exist next to `mcp`'s hooks.** `mcp`
already offers `configuration.around_request`, `instrumentation_callback`
(soft-deprecated), `exception_reporter`, and
`ServerContext#notify_log_message` (MCP's own spec-level logging
notifications). A new `config.event_sink` is only justified because
`Observability` events also fire outside an MCP request —
`Rack::WebhookEndpoint` (§11), and the adapter-side checkout transitions
above — which none of `mcp`'s per-request hooks can see. Say that in the
code comment when adding it, or skip the interface and document "wire
`around_request`" instead. Don't ship both seams without a stated
boundary.

**"`Money`-adjacent PII" isn't a real category — resolve the phrase.**
`REDACTED_KEYS` is `payment_token`/`oauth_token`/`authorization`, redacted
recursively through hashes and arrays (specced). `Money`/`Total` carry
amounts and currency codes, no PII. The PII that actually flows through
these events lives on the identity-linking result (§3) and on fulfillment
destinations — names, addresses, contact details. So either extend
`REDACTED_KEYS` to those keys or delete the phrase from §12; leaving it
vague is what puts an address on a console screen later (§22). Deciding
this before the journal and console land is cheaper than retrofitting
redaction into a store that already holds unredacted rows.

**Steps:**

1. Move the full-argument log below `authorize`/`rate_limit` in
   `Mcp::Server.call_tool`, keeping a minimal pre-auth event. Spec both:
   an unauthenticated call emits no `arguments`, an authorized one does.
2. Decide per-request vs per-session correlation, then implement it reading
   `server_context[:_meta]`'s `traceparent` first and generating a fallback
   id only when absent. Spec the generated-fallback path and the
   pass-through path separately, and spec that two sessions in one process
   don't share an id (the `Context`-memoization trap above).
3. Thread logger + correlation id into `Dispatcher` and the `CheckoutState`
   mixin, then emit `capability_negotiated` and the checkout-transition
   event §12 already promises. If either turns out not to be worth the
   plumbing, remove it from §12 rather than leaving it promised.
4. Resolve the PII phrasing: extend `REDACTED_KEYS` with the identity/
   destination keys, or narrow §12. Either way §12 and
   `Observability::REDACTED_KEYS` must say the same thing when this lands.
5. Add the event sink only with the outside-an-MCP-request justification
   written down, and wire `Rack::WebhookEndpoint` through it — a sink whose
   only producer is the one path `mcp`'s own hooks already cover has no
   reason to exist.
6. Rewrite §12 last, describing what the code does, and note in it that
   §12 was aspirational from §0 until this section — the next person
   reading it should be able to tell which parts of this log are decisions
   and which are shipped behavior.

## 24. Handoff — §23 steps 3–6 (added 2026-08-27)

Steps 1 and 2 are done, on branch `handoff-23-observability-correlation-id`
(off `main`, two commits, not yet merged). Steps 3–6 remain.

**What's landed.** `Mcp::Server.call_tool`
(`portage-ucp/lib/portage/ucp/mcp/server.rb`) now emits a pre-auth
`tool_call_received` event (capability, action, correlation_id — no
arguments) before `authorize`/`rate_limit` run, and the full `tool_called`
event with `arguments` only after both pass. A new
`Server.correlation_id_for(server_context)` reads `server_context[:_meta]`'s
`traceparent` (SEP-414, `MCP::TraceContext`) and falls back to
`SecureRandom.uuid` when absent; both events carry the same
`correlation_id` for one call. This is deliberately per-*request*, not
per-*session* — see §23's "obvious fix is wrong" note on why memoizing an
id onto `Server::Context` (built once per process in `.build`) breaks under
`mcp` 0.25.0's multi-session Streamable HTTP transport. Four new specs in
`portage-ucp/spec/mcp/server_spec.rb` cover: no-arguments-when-unauthorized
(from step 1, already existing before this branch — verify it's still
there), fallback generation, traceparent pass-through, and two requests in
one process never sharing a generated id. Full suite (230 examples) and
rubocop both green on this branch as of the last commit.

**Step 3 is the big one — thread logger + correlation id into `Dispatcher`
and `CheckoutState`.** Right now `Dispatcher.new` takes only
`adapter:`/`registry:` (see `portage-ucp/lib/portage/ucp/dispatcher.rb`),
and `CapabilityNegotiator` (§10) never touches `Observability` at all —
so `capability_negotiated` has no call site to add a log line to yet;
find where negotiation actually happens (search for where
`CapabilityNegotiator` is invoked, not just defined) before assuming
`Dispatcher` is the only collaborator that needs the plumbing.
`Support::CheckoutState#record_checkout_status` is adapter-side and has no
logger in reach today, so this needs to decide: does the logger travel with
the adapter instance (constructor arg, mirroring how `Context` already
threads `authenticator`/`rate_limiter`), or does `Dispatcher` wrap adapter
calls and log around them instead of the adapter logging itself? The
correlation id has a harder problem: `Dispatcher.call` and
`CheckoutState#record_checkout_status` are both already-existing method
signatures called from multiple places — check every call site before
adding a `correlation_id:` parameter, since a required kwarg there is a
breaking change for any code that calls the adapter/dispatcher directly
outside `Mcp::Server`. If step 3 turns out not to be worth the plumbing for
either event, §23 already says to cut it from §12 rather than ship it
half-built — don't force both events in if only one turns out clean to
wire.

**Step 4 — resolve the PII phrasing before the journal/console (§22)
land.** Decide identity-linking result (§3) and fulfillment-destination
keys (name, address, contact fields — check `Support::` value objects for
the actual field names) get added to
`Observability::REDACTED_KEYS`, or narrow what §12 promises about
"Money-adjacent PII" instead. Whichever way, `REDACTED_KEYS` in
`portage-ucp/lib/portage/ucp/observability.rb` and §12's prose must end up
saying the same thing — grep for "PII" and "Money-adjacent" in §12 after
deciding to make sure the wording actually changed, not just the code.

**Step 5 — the event sink, only with the write-up done first.** Don't add
`config.event_sink` without writing the outside-an-MCP-request
justification into the code (a comment next to the config option, not just
this log) — the point of the sink is that `Rack::WebhookEndpoint` (§11)
and the adapter-side checkout transitions from step 3 can't reach any of
`mcp`'s own `around_request`/`instrumentation_callback`/
`notify_log_message` hooks. If step 3 ends up not giving `CheckoutState`
a logger, re-check whether the sink is still justified before building it
— a sink whose only producer is the one path `mcp`'s hooks already cover
has no reason to exist, per §23.

**Step 6 — rewrite §12 last.** Do this only after 3–5 land or are
deliberately cut, and say in §12 itself that it was aspirational from §0
until §23 reconciled it, so the next reader can tell decisions from shipped
behavior.

**Step 5 — done (2026-08-27).** Skipped the interface, per §23's own
escape hatch ("skip the interface and document 'wire `around_request`'
instead"): no `config.event_sink` was added. `Rack::WebhookEndpoint` is a
plain Rack app, never built through `Mcp::Server.build`, so it's the one
genuinely-outside-an-MCP-request case — `mcp`'s hooks structurally can't
see it, not just don't happen to. It now takes a `logger:` kwarg
(defaulting to `Portage::Ucp.configuration.logger`, same pattern as every
other logging collaborator in the gem) and emits `order_webhook_received`
(order id, checkout id) on a verified payload and `order_webhook_rejected`
(reason: `invalid_signature` or `bad_request`) on the two rejection paths
— never the body, before or after the signature check. The
adapter-side-checkout-transitions half of the original justification
didn't hold up: `CheckoutState` (step 3) only gets a logger when called
through `Dispatcher`, which today is only reachable from
`Mcp::Server.call_tool` — inside a request, not outside one — so it isn't
a second producer for the same sink. Four new specs in
`portage-ucp/spec/rack/webhook_endpoint_spec.rb` cover both event types
and the rejection-reason field; full suite (237 examples) and rubocop
clean on the touched files.

**Before starting**, rebase/merge `handoff-23-observability-correlation-id`
onto whatever `main` has moved to, and re-run the full spec suite —
steps 1–2 haven't been reviewed or merged yet.

## 25. §23/§24 reconciled, `capability_negotiated` still cut (2026-08-27)

PR #14 (branch `handoff-23-observability-correlation-id`) merged. §23 steps
1–6 all shipped: pre-auth/post-auth event split, per-request correlation id
via `_meta`'s `traceparent`, `Dispatcher`/`CheckoutState` logger threading,
`REDACTED_KEYS` extended for identity/destination PII, the event sink
question resolved by skipping the interface (§24's step 5 note above), and
§12 rewritten to describe shipped behavior instead of aspiration.

One promise stayed cut: `capability_negotiated`. Investigating it for this
branch found the reason is structural, not just unbuilt work. `mcp`
0.25.0 gives `MCP::Server#init` no way to see `clientInfo`/`_meta` at
initialize time (`lib/mcp/server.rb:608` never reads `_meta` or calls
`add_instrumentation_data`, unlike `call_tool`), and
`StreamableHTTPTransport#handle_initialization`
(`lib/mcp/server/transports/streamable_http_transport.rb:812`) drops every
header but `Origin` before handing the request to `ServerSession#handle_json`
— so a `UCP-Agent` header never reaches the server. Emitting the event for
real means monkeypatching both, which trades a documented gap for a
silent coupling to `mcp` internals that could break on any `mcp` upgrade.
Per the escape hatch §23 already used for the event sink, this is
documented rather than built — see the extended comment on
`CapabilityNegotiator#negotiate`
(`portage-ucp/lib/portage/ucp/capability_negotiator.rb`). Revisiting this
needs either an upstream `mcp` hook at initialize time or a deliberate
decision to accept the monkeypatch coupling.

## 26. Multi-vendor sourcing — scoping, not building (2026-08-27)

A request came in for B2B "alternative purchase options": one product
(matched by GTIN/UPC) sourced from multiple vendors with independent
price/stock/delivery, ranked by pluggable routing algorithms (lowest-cost,
fastest-fulfillment), with automatic order-splitting when one vendor can't
cover the full quantity. Scoped against the current code before writing
any of it, because the shape doesn't fit today's model and §21/§22 already
half-decided the adjacent problem.

**This is §22's "switching between suppliers" item, escalated.** §22
(line 1521 above) scoped shopper-initiated cross-store price comparison —
"find this item elsewhere" — and left it last on the handoff list because
it needs an offer-identity key nothing today provides. The request here is
a superset: not shopper-initiated comparison but automatic routing *and*
splitting a single order across vendors within one checkout. Same missing
prerequisite (offer identity), plus new ones §22 didn't need.

**Why it doesn't fit the current model.** `Cart` (`value_objects.rb:381`)
and `LineItem` (`value_objects.rb:194`) are one-`Item`-per-line, one
`currency` per cart, and every `Cart` is built and hydrated by exactly one
`Adapter` instance — there is no multi-adapter container anywhere in
`portage-ucp` or `portage-ucp-client`. A `LineItem` pointing at a vendor
*array* instead of a single `Item`, and a checkout that resolves to N
child checkouts against N different adapters, is a different object model,
not an additive field. Confirmed by grep: no "vendor," "supplier,"
"sourcing," or "fulfillment policy" concept exists in any `portage-ucp*`
gem today. ("Inventory" exists once, in `portage-ucp-etsy`, as that
platform's own per-listing stock field — not a cross-adapter concept.)

**What real support would need, in dependency order:**

1. **Offer-identity key** — §22's same unresolved prerequisite. Nothing
   today can say two `Item`s from two adapters are the same product.
   GTIN/UPC is the obvious key but no adapter surfaces it as a first-class
   field yet; would need to land in `value_objects.rb`'s `Item`/`Variant`
   before anything downstream can compare offers at all.
2. **A `VendorOffer` value object** (price, stock, delivery estimate,
   adapter/store reference) and a way for a `LineItem` to hold a set of
   them instead of one `Item` — a `Cart`/`LineItem` schema change, which is
   a UCP-protocol-shape change, not a Portage-only extension the way §21's
   reorder capability was (that added new adapter methods; it didn't touch
   what a `Cart` *is*).
3. **A multi-adapter orchestrator** — does not exist anywhere in the repo.
   Every call path today assumes one `Adapter` per `Dispatcher`/session.
   Ranking vendors by real landed price (not just catalog price) means
   speculative `create_checkout` calls against multiple adapters
   concurrently, which is the same rate-limit/abandoned-cart cost §22
   flagged for its two-candidate comparison — multiplied by however many
   vendors a split touches.
4. **Split-order execution** — the new part §22 didn't cover. One
   accepted order becomes N child checkouts against N adapters, each with
   its own success/failure, and a caller-facing result that has to report
   partial fulfillment (e.g. 5 of 10 units from vendor C succeeded, 5 from
   vendor A failed) rather than UCP's current single pass/fail
   `CheckoutResult`. No such partial-result shape exists today
   (`ReorderResult`/`UnavailableReorderItem`, `value_objects.rb:524-544`,
   is the closest precedent but models unavailable *reorder* items, not a
   split purchase in flight).
5. **Routing algorithms themselves** — lowest-cost and fastest-fulfillment
   are pure sort functions over a `VendorOffer` array and are the cheapest
   part of this list once 1–4 exist to feed them real data. Split-order
   bin-packing (fill from cheapest vendor first, spill remainder to next)
   is a few more sort/reduce passes on the same array — not a design risk
   on its own.
6. **Per-adapter vendor/stock signals** — none of the six platform
   adapters (`portage-ucp-shopify`, `-etsy`, `-wix`, `-woocommerce`,
   `-bigcommerce`, `-magento`) currently surface a vendor identity or
   real-time stock count in a shape `VendorOffer` could consume; each would
   need auditing individually, the same "one at a time, sandbox
   credentials" approach §22's handoff list already prescribes for other
   gaps (line 1568).

## 27. §22's "find this same item elsewhere" — shipped, narrower than named (2026-08-28)

`portage compare <url> --product-id ID` landed (`Portage::Cli::Compare`,
`portage-cli/lib/portage/cli/compare.rb`), inheriting `Find`'s own
candidate-discovery/probe/rank pipeline rather than duplicating it. What
shipped, matched against what §22 and §26 named as open:

- **Offer-identity key (§22/§26 item 1)** — resolved for shopper-initiated
  comparison specifically, not solved generally. No adapter surfaces a
  first-class GTIN/UPC field; `Compare` instead reads whatever a variant's
  wire hash already carries (`sku`, `barcodes[].value`) plus an optional
  caller-supplied `--id`, and scores confidence honestly rather than
  pretending a merchant-internal SKU match is as strong as a barcode match —
  three tiers (`confirmed`/`likely`/`unconfirmed`), never presented as
  equivalent. §26's multi-vendor-sourcing item 1 (a first-class identity
  field in `value_objects.rb`) is still unbuilt; nothing here required it.
- **Catalog-price only, as decided.** No `create_checkout` runs against a
  candidate store — ranking uses listed price, same compromise §22 named as
  unvalidated. Still unvalidated: this ships the compromise, it doesn't
  answer whether landed-price comparison is worth the abandoned-cart risk
  §22 raised. That question is untouched.
- **Recall ceiling documented, not solved.** Compare searches on the origin
  product's own marketing title, same as `find`. If a backend's search
  doesn't surface a competitor for that title, no tier system recovers it —
  documented next to the tiers in `portage-cli/README.md` rather than built
  around (a second barcode-keyed search pass was scoped and not built: extra
  backend calls per compare, and general web search engines are weak at bare
  barcode queries, so the cost didn't clearly beat just naming the
  limitation).
- **Not touched:** §26's multi-vendor sourcing (routing, splitting one order
  across vendors within a single checkout) remains fully unbuilt — this is
  still the shopper-initiated, two-candidate-at-a-time comparison §22 scoped,
  not the automatic-routing superset §26 describes. Items 2–6 of §26's list
  are unaffected by this work.

**Not building this now.** Per §22 (line 1541-1543): core `portage-ucp`
stays a dependency-light adapter-agnostic library: an orchestrator plus
persisted routing/split state (item 3-4 above) is exactly the kind of
statefulness §22 pushed out of core into consumer gems. This item also structurally depends on the still-undecided §22
offer-identity key, so it can't honestly be scoped further, let alone
built, before that lands. It slots into §22's handoff list as item 8's
successor: **do the "find-it-elsewhere" comparison mode first** (§22 item
8) since it forces the offer-identity decision this needs anyway, then
revisit split-order routing as its own gem once that key exists —
matching the "these want their own gems" call already made for the
journal/console/scheduler at line 1543.

---

## 28. Roadmap addition: Chinese marketplace adapters + Alipay/WeChat Pay (added 2026-09-09)

Two new backlog items, recorded as scope only — neither researched against
official docs yet, so neither gets a feasibility verdict the way §14 gave
WooCommerce/Wix. Flagging that up front rather than guessing: this section
is a placeholder to research from, not a design.

### Store adapters: Taobao / Tmall (Alibaba), JD.com, Pinduoduo

Added to §14's "target platform backlog" list, same unresearched status as
BigCommerce/Ecwid/Geins/Medusa/Prodigy/Saleor/Shopware/Swell/Umbraco/
Fourthwall — nothing here has had its catalog/cart/checkout/payment-token/
order APIs checked against official developer docs yet:

- **Taobao/Tmall** — Alibaba Open Platform (TOP) API. Consumer-to-consumer
  (Taobao) vs. B2C-brand (Tmall) split may matter for which catalog/order
  calls apply; unconfirmed.
- **JD.com** — JD Open Platform API. Single hosted platform like Shopify's
  model, unconfirmed whether it has a genuine headless cart object or
  redirect-only checkout like Wix's verdict in §14.
- **Pinduoduo (PDD)** — Open API for merchants exists; whether it exposes
  agentic cart/checkout at all (vs. merchant-management-only, e.g. listings/
  orders/logistics) is unconfirmed.

Before building any of these: research each the way §14 did WooCommerce and
Wix — official docs, cited, a verdict per `Adapter` capability
(`search_catalog`/`get_product`/`create_cart`/`update_cart`/`cancel_cart`/
`complete_checkout`/`get_order`/`link_identity`), same connection-model
question §14's table tracks (single hosted host + token vs. per-merchant
credentials). All three sit behind China's regulatory/data-residency
environment in a way none of §14's candidates do — cross-border API access,
data localization requirements, and real-name/verification rules on
merchant accounts are open questions that affect whether a `portage-ucp-*`
adapter is even legally usable from outside mainland China, not just
whether the API shape maps to `Adapter`. That's a research item for
whoever picks this up, not something to wave past.

### Payment: Alipay + WeChat Pay handlers

This is a `payment_token` **handler**, not an adapter — different boundary
than the stores above, and already scoped by §9/§16's existing "multiple
payment methods per checkout" item (line 785): `complete_checkout`'s
`payment_token` is handler-agnostic in principle (any AP2/UCP payment
handler token), the same way §16 already noted for a hypothetical
crypto-backed handler. If an Alipay- or WeChat-Pay-backed handler exists
that mints a compliant `payment_token`, it should flow through
`complete_checkout` unchanged — no gem-side Alipay/WeChat-specific code
needed on the `portage-ucp` core side.

What's actually unresearched, same posture §16 took on crypto: whether such
a handler exists in the AP2/UCP ecosystem today. If it doesn't, this item
either waits for one to exist upstream, or (out of scope for this gem)
someone builds an Alipay/WeChat Pay AP2 payment handler as its own project —
not something `portage-ucp`/`portage-ucp-client` should absorb, per §9's
existing boundary that the gem never becomes a payment processor itself.

`PaymentTokenGuard`'s Luhn/format check (§9) is card-shaped; Alipay/WeChat
Pay tokens (QR-code/mini-program-redirect-based, not PAN-based) won't look
like a card token at all, so the guard would need a second recognized token
shape, not just a new value passed to the existing check. Unresearched
which shape a compliant handler would actually emit — another item for
whoever researches the handler question above, not something to guess at
here.

**Bottom line:** store-adapter work is new scope (§14-style research then
build, three more candidates for the "sandbox credentials, one at a time"
step already queued at §22 item 5). Payment-method work is very likely *not*
new gem code at all — it's confirming an existing boundary holds, the same
"research whether the ecosystem has one" framing §16 already gave crypto.
Recording both here so neither gets lost, without pretending either is
designed yet.

---

## 29. Handoff — §28's Chinese marketplace + payment items (added 2026-09-09)

Research first, build second — §28 deliberately gave neither item a
feasibility verdict, so step 1 of every track below is "find out," not
"assume and code." Do not skip straight to an adapter gem.

**Payment track (do this first — cheapest to resolve, blocks nothing else):**

1. Search the AP2/UCP payment-handler ecosystem (spec repo, any published
   reference handlers) for an existing Alipay- or WeChat-Pay-backed handler
   that mints a `payment_token` compliant with §9's contract. This is a
   yes/no research question, not an implementation task.
2. If one exists: confirm its token shape against `PaymentTokenGuard`
   (`portage-ucp/lib/portage/ucp/security/payment_token_guard.rb` — check
   exact path/name against current code, guard referenced throughout §9/§22)
   — it's Luhn/card-shaped today, so a QR/redirect-based token will fail the
   existing check. Add a second recognized shape to the guard (not a bypass —
   §9's "never accepts anything that looks like raw card data" posture still
   applies, just needs a second pattern to recognize as *not* raw card data).
   No adapter-side code needed — `complete_checkout(payment_token:)` already
   accepts any compliant token per §9/§16.
3. If none exists: stop here and document the gap in §28 (update its "what's
   actually unresearched" paragraph with the answer) rather than building a
   handler inside this gem — per §9's existing boundary, `portage-ucp` does
   not become a payment processor.

**Store adapter track (research each platform before touching code):**

4. Research JD.com first (JD Open Platform API) — closest to Shopify's
   single-hosted-platform model per §28's note, so most likely to reuse
   patterns from the existing adapters rather than needing a new connection
   model. Produce a §14-style verdict: cited docs, one row per `Adapter`
   capability (`search_catalog`/`get_product`/`create_cart`/`update_cart`/
   `cancel_cart`/`complete_checkout`/`get_order`/`link_identity`), same
   "server-to-server payment completion vs. redirect-only" distinction §14
   drew for Wix vs. Shopify/WooCommerce.
5. Then Taobao/Tmall (Alibaba Open Platform / TOP API) — resolve the
   consumer-to-consumer (Taobao) vs. B2C-brand (Tmall) split §28 flagged
   before assuming one adapter covers both.
6. Then Pinduoduo — confirm the Open API actually exposes agentic cart/
   checkout before spending time on it; §28 flagged it may be
   merchant-management-only (listings/orders/logistics), which would make it
   a dead end for this gem's `Adapter` contract regardless of API quality.
7. Regulatory check runs alongside 4-6, not after: cross-border API access
   terms, data-localization requirements, and merchant real-name/
   verification rules for each platform. A technically-feasible adapter that
   can't legally be run from outside mainland China is still a dead end —
   confirm this before writing `portage-ucp-jd`/`-taobao`/`-pinduoduo`, not
   after.
8. Only once a platform clears steps 4-7 with a real (not redirect-only, not
   merchant-management-only) verdict: scaffold the new adapter gem following
   `portage-ucp-wix`'s existing shape as the template — `lib/portage/ucp/
   <platform>.rb` requiring `<platform>/version`, `errors`, `client`,
   `access_token_fetcher` (or equivalent auth flow for that platform),
   `mapper`, `adapter`, same file split `portage-ucp-wix/lib/portage/ucp/
   wix/` uses. Reuse the §17 adapter conformance kit against it once built,
   per §22 item 5's existing "sandbox credentials, one at a time" queue —
   these three platforms slot into that same queue, not a separate process.
9. If a platform's checkout turns out redirect-only (JD/Taobao/Tmall/PDD all
   plausibly route payment through their own hosted checkout UI, unresearched
   either way): don't silently build it as if it were agentic. Same call §14
   made for Wix — document the asymmetry in the adapter's own README and in
   whichever cross-platform summary table this section's findings get added
   to, rather than implying uniform server-to-server completion.

**What this handoff does not authorize:** guessing an API shape without the
citation, or shipping a `PaymentTokenGuard` bypass instead of a second
recognized token shape. Both would repeat the mistake §22 called out
elsewhere in this log — a capability that's only true in the design log is
worse than one that's honestly absent.

---

## 30. §29 executed — payment finding, store adapters in progress (2026-09-09)

### Payment: Alipay/WeChat Pay handler — verdict is **no**

Checked the AP2 spec (ap2-protocol.org/ap2/specification/) and the UCP site
(ucp.dev) for any reference or third-party payment handler that mints an
AP2/UCP-compliant `payment_token` backed by Alipay or WeChat Pay. Neither
protocol prescribes concrete payment methods — AP2's spec states it is
"agnostic to the particular payment instrument used... New Payment
Instruments are supported by defining a unique `type`" — and neither site
lists an Alipay/WeChat handler among reference implementations (UCP's own
reference handler is Google Pay:
developers.google.com/pay/api/universal-commerce-protocol/google-pay-payment-handler).

One community project surfaced — `rhcjw/paypack`
(github.com/rhcjw/paypack) — advertises AP2 support alongside Alipay/WeChat
channels, but on inspection it does not mint a compliant `payment_token` at
all: for Alipay it hands back a cashier URL for the user to scan, for WeChat
Pay it hands back raw `wx.requestPayment()` prepay parameters. That's the
provider's own native redirect/SDK payload, not an AP2 payment credential —
using it would mean inventing a `payment_token` shape unilaterally, which is
exactly the guessing §29 ruled out.

Per §29 step 3: stopping here, not building a handler inside this gem
(§9's boundary holds — `portage-ucp` is not a payment processor). No
`PaymentTokenGuard` change follows from this finding — there is no
compliant token shape to recognize yet. §28's "what's actually
unresearched" paragraph is superseded by this: it is no longer
unresearched, it's a confirmed gap. Revisit if/when an AP2/UCP ecosystem
handler for Alipay or WeChat Pay actually ships upstream.

### Store adapters: JD.com, Taobao/Tmall, Pinduoduo — verdict is **no build, any of the three**

Ran §29 steps 4-7 (JD first, then Taobao/Tmall, then Pinduoduo, regulatory
check alongside each). All three cleared neither check. No adapter gem
scaffolded — §29 step 8 only authorizes scaffolding once a platform clears
both, and none did.

**JD.com (JD Open Platform / JOS, `jos.jd.com`; JD Union affiliate API,
`union.jd.com`):** no `complete_checkout` in any form — not server-to-server,
not even redirect-only. JD's public developer surface is two disjoint
things, neither a buyer-facing storefront API: JOS is a merchant back-office
API (list/update the caller's own listings, fulfill/query the caller's own
orders — `jd.item.get`, JOS order group), and JD Union is a CPS
affiliate-link generator (`jd.union.open.goods.query`) that hands the buyer
off to JD's own app to browse and pay. `create_cart`/`update_cart`/
`cancel_cart`: no such API exists at all. `get_order`/`link_identity`:
supported but scoped to the caller's own authorized shop, not a
third-party-agent-on-behalf-of-a-buyer flow. Regulatory: real-name
enterprise verification requiring a Chinese business license is a practical
prerequisite for any credential, and JD additionally IP/domain-whitelists
application servers with no self-service path for a non-whitelisted
(e.g. foreign-hosted) server. Primary docs (`jos.jd.com`) are
login-gated/JS-rendered and couldn't be read directly; verdict is built from
official doc *names*/URLs corroborated by third-party technical write-ups,
not a first-hand read of jos.jd.com's endpoint pages — flagging that gap
rather than presenting it as fully primary-sourced.

**Taobao/Tmall (Alibaba Open Platform / TOP, `open.taobao.com`):**
`search_catalog` is confirmed withdrawn. `create_cart`/`update_cart`/
`cancel_cart` collapse into one "get add-to-cart URL" endpoint that redirects
the buyer into Taobao's own cart page — no server-side cart object.
`complete_checkout`: no confirmed server-to-server create-order/pay-order
API for general third parties (one candidate method, `taobao.trade.create`,
returned "API does not exist" on every doc mirror reached — gated behind
partner approval, not confirmed absent, so leaving this as unverified rather
than a clean no). `get_order` and `link_identity` are real and
server-to-server, but seller-scoped (the caller's own sold orders; OAuth
login) not a third-party-buys-on-someone's-behalf capability. Taobao vs.
Tmall: confirmed **no meaningful capability split** — both sit under one TOP
surface with the same OAuth flow and order APIs; they differ only in
product-attribute schema and seller-onboarding track, so this was never a
build-two-adapters question. Regulatory: enterprise API scope requires a
Chinese business license, org code certificate, and tax registration
submitted at onboarding; whether TOP API traffic itself (vs. consumer
storefront traffic) is blocked from non-mainland IPs is genuinely
undetermined from official sources — noting that rather than guessing
either way. PIPL cross-border-transfer obligations apply to any order/buyer
data pulled regardless. Primary `open.taobao.com` pages were not fetchable;
verdict built from the `developer.alibaba.com/docs` mirror and secondary
technical write-ups.

**Pinduoduo (`open.pinduoduo.com`):** merchant-management-only, confirmed —
every API category found (goods listing, seller-side order query/fulfill,
logistics, customer-service messaging) manages the caller's own PDD shop;
there is no buyer-facing cart/checkout surface of any kind, not even a
redirect one, under the main Open Platform. The adjacent Duoduo Jinbao (DDK)
affiliate API is sometimes mistaken for a shopping API since it exposes
product search/detail lookups, but it only mints promotional links that hand
the user off to PDD's own app/mini-program — no order state comes back to
the caller. This is §28's suspected outcome for Pinduoduo, now confirmed
rather than assumed. Regulatory: same enterprise real-name/business-license
gate as the others, plus PIPL/CIIO data-localization exposure given PDD's
scale — moot here since the API-shape disqualifier stands on its own.
`open.pinduoduo.com` itself was not fetchable (JS-rendered/gated); verdict
triangulated from third-party SDK source and integration write-ups, not a
first-hand primary-doc read.

**Bottom line, matched against what §28 claimed:** §28 flagged all three as
unresearched and specifically flagged that Pinduoduo "may turn out
merchant-management-only" and that JD/Taobao/Tmall/PDD "plausibly route
payment through their own hosted checkout UI" — both guesses held, but
undersold it: none of the three even clears to *redirect-only* the way
Wix did in §14. Wix still completes a real transaction through a hosted UI
the adapter hands off to; none of these three expose a documented
checkout-initiation path at all, hosted or otherwise, to a third-party
credential. Nothing added to the "sandbox credentials, one at a time" queue
at §22 item 5 — there's no adapter to queue. §28's backlog list entry for
these three platforms (line 638) should be read as closed-out-negative, not
still-pending: keep the entry as a record of what was checked, not as
open work.

Caveat carried forward on all three: none of the primary developer portals
(`jos.jd.com`, `open.taobao.com`, `open.pinduoduo.com`) were directly
fetchable — they're login-gated and/or JS-rendered. Every verdict above
rests on official doc *names and URLs* cross-checked against third-party
technical write-ups and SDKs, not a first-hand read of the primary pages.
If someone with a live developer login on any of these platforms wants to
double-check before treating this as fully closed, the specific gaps to
re-verify are: JD's IP-whitelisting exception process, Taobao's
`taobao.trade.create` gated-partner scope, and whether TOP API traffic
(as opposed to consumer storefront traffic) is blocked from non-mainland
IPs.

---

## 31. §22 item 4 built — inbound request signature verification (2026-09-15)

§22 flagged this as "the one genuine security hole" and explicitly refused
to write code until the wire format was pinned rather than guessed. Pinned
first, against the live spec (`ucp.dev/2026-04-08/specification/overview/`
→ `.../signatures/`, not the vendored `schemas/2026-04-08/` snapshot, which
turned out to carry no signature-scheme material at all — checked and
confirmed empty on this before fetching live): UCP specifies **RFC 9421
HTTP Message Signatures**, ECDSA only (P-256 mandatory, P-384 optional,
raw `r||s` signature encoding — never ASN.1/DER on the wire), `Signature-Input`/
`Signature`/`Content-Digest` (RFC 9530) headers, JWK (RFC 7517) public keys,
and a documented current+next key-rotation convention (new key alongside the
old in `signing_keys[]`, old key still accepted 7 days, then removed).

**Built**, matching both hard constraints §22 named:
- `Portage::Ucp::Security::Signature` (`lib/portage/ucp/security/signature.rb`)
  — verifies a request's signature against a `trusted_keys` JWK set (or a
  `#call(kid)` resolver, for a consumer trusting more than one platform).
  Verify-before-parse, matching `Rack::WebhookEndpoint`'s posture exactly:
  it only ever touches the body as raw bytes for the `Content-Digest` check,
  never as JSON. Enforces a minimum covered-component set
  (`@method`/`@authority`/`@path`/`idempotency-key`, `content-digest`
  additionally whenever a body is present) — a signature that covers only
  some harmless header would otherwise "verify" without proving anything
  about the request that matters. Also enforces a `created` freshness window
  (default 300s, disableable) — a documented best practice for this class of
  signature, not something the fetched spec text itself mandated, called out
  as such in the code rather than passed off as a spec requirement.
- `Portage::Ucp::Rack::SignatureVerification` (`lib/portage/ucp/rack/
  signature_verification.rb`) — the generic Rack middleware §22 asked for,
  wrapping whatever Rack app the consumer mounts for MCP/UCP traffic (this
  gem stays deployment-agnostic, §7.3 — it doesn't assume `mcp`'s own
  Streamable HTTP transport is mounted any particular way). Rejects with 401
  before the wrapped app ever sees the request on any `Security::SignatureError`.
- Key set: a new `trusted_keys` parameter/config value, same flat
  JWK-array-with-multiple-entries-for-rotation *shape* as `Manifest#signing_keys`,
  but not the same data — `Manifest`'s keys are the business's own, advertised
  for others to verify the manifest with; these are the calling platform's
  keys, trusted by the business to verify inbound requests with. Same shape,
  deliberately not the same config, per §22's instruction not to invent a
  second differently-shaped key config.
- EC public keys are built from JWK `x`/`y` via a hand-assembled
  SubjectPublicKeyInfo DER rather than `OpenSSL::PKey::EC#public_key=`  —
  that setter no longer works since EC keys became immutable in the
  `openssl` gem's OpenSSL 3.0 support; discovered by the specs failing
  with "pkeys are immutable on OpenSSL 3.0", not anticipated up front.

Specs (`spec/security/signature_spec.rb`, `spec/rack/signature_verification_spec.rb`)
sign real requests independently of the class under test, via a shared
`spec/support/signing_helper.rb`, rather than asserting against the
implementation's own internals — covers missing/malformed/unknown-key/
tampered-body/tampered-component/corrupted-signature/insufficient-coverage/
stale rejections, P-256 and P-384, and the callable-resolver key lookup.

§22's handoff list, items 2/3 (cross-process `idempotency_provider`,
reconciling §12's correlation-id/redaction claims with the code) remain
open — this pass did item 4 only, since that's what was asked for; nothing
here depends on either of those two.

## 32. §22 item 7 built — payment methods, saved addresses, `delete_shopper_data` (2026-09-15)

§22 item 7 called for saved payment references, saved addresses, and
`delete_shopper_data`, shipped as one step, per §16's "shipping persistence
without a deletion path is the mistake to avoid, not a follow-up to fix
later." The vendored spec has zero hits for `payment_method`, `shopper`, or
`erasure` — new ground, built as Portage extensions the same way
`payment_enrollment`/`reorder` were, not §22's own `dev.ucp.shopping.*`
name (there is no such name in the vendored schemas — do not claim it).

**Storage is Adapter-owned**, not a `portage-ucp-journal` `Store` extension:
`ReferenceAdapter` holds plain in-memory `Hash`es (subject → id → object),
mirroring `payment_enrollment`/`identity_linking`. The journal `Store` is
deliberately append/replay-only, with no Dispatcher-side hook analogous to
`record_checkout` for this data — bolting keyed CRUD onto it would serve no
consumer yet.

**`oauth_token:` is the authorization boundary, not `subject:`** — the one
non-obvious decision in the whole feature, and the reason it's called out
here so it isn't re-litigated. `Mcp::Server` derives mutating-ness from the
presence of an `idempotency_key:` (`mcp/server.rb:38`), and both the
`authorize` and `rate_limit` guards skip non-mutating calls. The two
`list_*` reads carry no idempotency key, so if they took a bare `subject:`
string, any caller who knew (or guessed) a subject could enumerate another
shopper's saved payment references and addresses — precisely the risk §16
named lookups against this data for. Carrying the credential on every call
closes it: possession of a subject grants nothing without a valid
`oauth_token` to derive it from.

Three new capabilities (`app.portage-ucp.payment_method`,
`app.portage-ucp.saved_address`, `app.portage-ucp.shopper_data`),
kept as three rather than one since the erasure duty spans both the others
plus the linked identity, not a peer alongside them. `save_payment_method`'s
`payment_token:` inherits `PaymentTokenGuard` for free via
`Dispatcher#call`'s existing `arguments.key?(:payment_token)` check
(`dispatcher.rb:75`) — zero Dispatcher changes needed there. `delete_shopper_data`
is idempotent by construction (counts captured before deleting, so a
repeat call on an already-erased subject is a `Hash#delete`/`size` no-op,
never a raised error), and a real adapter is documented to forward deletion
to its PSP/platform's own API — Portage core never holds the credential
behind `psp_reference`, only the opaque reference itself.

One production gap found and fixed along the way, outside the plan:
`Dispatcher#wrap` only called `to_wire_h` on a single result object;
`list_payment_methods`/`list_addresses` are the first actions to return
`Array<to_wire_h-capable>`, which fell through to the `result.inspect`
fallback and would have reached `structuredContent` as raw `Data` objects,
unserializable to JSON. Fixed generically (any array of `to_wire_h`-capable
items now maps to an array of wire hashes), not special-cased to these two
actions.

## 33. §22 slice, Phase A — pluggable TransactionLog/OrderLedger storage (2026-09-15)

§22 named "make TransactionLog/OrderLedger pluggable" as one of three items
blocking the agentic-payments work from being production-grade rather than
reference. `PATH` was already a default kwarg on both classes — not
hardcoded — so the actual gap was narrower than "make the path
configurable": there was no formal storage interface, no second backend,
and no doc claim of pluggability at all.

Mirrored `Portage::Ucp::Journal::Store`/`FileStore`
(`portage-ucp-journal/lib/portage/ucp/journal/store.rb`), the closest
reviewed-and-merged shape in the repo, rather than inventing a new pattern.
Added `Support::TransactionLog::Store`/`FileStore` and
`Support::OrderLedger::Store`/`FileStore`. The split sits at the semantic
level each class already exposed (`#reserve`, `#complete`,
`#record_decision`, `#record_confirmation`, `#find`, `#completed_since` for
TransactionLog; `#record`/`#find` for OrderLedger) rather than a bare
key-value fetch/store — PolicyGuard's spend-cap/velocity checks need
shop+status+time filtering that a generic KV interface can't do without
leaking storage-specific query logic back into the guard.

`TransactionLog`'s `ArgumentError` (bad status) and `KeyError` (unreserved
key) raises stay on `TransactionLog`, not the store — they're contract, not
storage. A `Store`'s update methods (`#complete`/`#record_decision`/
`#record_confirmation`) signal "no such record" by returning `nil`;
`TransactionLog` turns that into `KeyError` itself. `FileStore` extracts
the whole-file `flock` + `chmod 0600` + JSON read/persist mechanics
verbatim — zero behavior change. `path:`/`clock:` remain valid kwargs on
both classes as a shorthand that builds the file-backed default, so every
existing construction site (`Dispatcher#initialize`, `PolicyGuard.check!`'s
own default, the conformance kit, and every existing spec) keeps working
unmodified; new `store:` is the seam for a real database, Redis, or an
in-memory double.

This reverses a claim in `portage-ucp-journal/README.md`: it said
TransactionLog/OrderLedger "stay in core `portage-ucp`, unchanged." They
still stay in core, but "unchanged" is no longer true — updated to say so.

Still open after this slice: §22 items 2 (`idempotency_provider` on
`Configuration`), 5 (sandbox credentials for the webmock-only adapters),
6's console, and 7's scheduler — none of them touched by this pass.

## 34. §22 slice, Phase B — payment-enrollment contract + AP2 mandate shape (2026-09-15)

§22 named "tighten the payment-enrollment contract, and give AP2 a typed
shape to carry" as the second of three items blocking the agentic-payments
work from being production-grade. `PaymentEnrollment` (value_objects.rb)
had **no validation of any kind** — `status: "banana"`, or `"complete"`
with no `payment_token`, constructed fine — and no AP2 code existed at all
(design-log §29/§30 already confirmed that gap; cited here, not re-derived).

**Validated in a guard, not in `Data.define`** — `value_objects.rb` has
zero `raise`s across every `Data.define` in the file, all raise-free by
convention; the established mold for this kind of check is a guard,
`PaymentTokenGuard`'s own shape. New `Portage::Ucp::PaymentEnrollmentGuard.
validate!` enforces: `status` is `"pending"` or `"complete"`; `"pending"`
carries a `setup_url` and no `payment_token`; `"complete"` carries a
`payment_token` and no `setup_url`. Raises the new
`InvalidPaymentEnrollmentError` (`errors.rb`, alongside `RawPanRejectedError`).
Run from `Dispatcher#call` on any result that's a `PaymentEnrollment` —
not gated on capability name, so every adapter is held to it, not just
`ReferenceAdapter`. This is a breaking change to a published gem:
`PaymentEnrollment` values that constructed fine before now raise the
first time they cross `Dispatcher#call` — `CHANGELOG.md` and a minor
version bump (0.5.0 → 0.6.0) record it. `portage-cli`/`portage-ucp-client`,
the two known consumers, are unaffected: both branch on the CLI's own
wire-level status string (`"complete"`/`"pending"`/`"unsupported"`), never
construct a `PaymentEnrollment` themselves.

**AP2, honestly scoped** — `Portage::Ucp::Ap2::PaymentMandate` (amount,
currency, merchant, expires_at, signature) and `Ap2::MandateGuard.validate!`
(required fields + not expired). This is mandate-*shape* validation, not
cryptographic AP2 verification — no key infrastructure or trust anchor
exists in this repo to verify a signature against, the same carve-out the
existing plan draws around crypto-signing the confirmation payload. A real
PSP adapter is expected to verify a mandate's signature against the
issuing agent's trust anchor before ever handing it to this gem.
`create_payment_enrollment`/`complete_checkout` take an optional `mandate:`
kwarg, shape-checked by `Dispatcher#call` (same boundary-crossing posture
as `PaymentTokenGuard` on `payment_token:`) before any adapter sees it.
`ReferenceAdapter` accepts one and echoes it back on every subsequent poll
of the enrollment it returns — proves the plumbing holds for a real
adapter, since this in-memory adapter has no PSP to verify it against
itself. `PaymentEnrollment` gained an optional `mandate:` field for that
echo; safe to add because `payment_enrollment` is a Portage extension with
no `schemas/` counterpart to conflict with, unlike `Checkout`/`Order`.

**Conformance kit** (`lib/portage/ucp/rspec.rb`) had zero enrollment
coverage — the only existing assertions lived in
`spec/reference_adapter_conformance_spec.rb`, which exercises `ReferenceAdapter`
directly and ships to nobody. Added a capability-advertised helper and an
example proving a `create_payment_enrollment`/`get_payment_enrollment` pair
satisfies `PaymentEnrollmentGuard` through `Dispatcher#call`. `ReferenceAdapter`
is still the only implementor across all eight adapter gems, so today this
forces exactly one adapter — the value is future-facing: it fixes the
contract before the first real PSP adapter is written, the cheap moment to
do it.

Still open after this slice: §22 item 6's console and item 7's scheduler
(Phase B didn't touch either); real PSP integration and cryptographic AP2
verification remain explicit non-goals, not deferred work.

## 35. §22 slice, Phase C — Confirmer::Webhook, out-of-band approval (2026-09-15)

§22 named "expand `Confirmer` beyond terminal y/n" as the third of three
items blocking the agentic-payments work from being production-grade.
`Confirmer` (`confirmer.rb`) was already a clean transport-agnostic
interface — `Terminal` and `AutoApprove` both just implement `confirm!` —
so this slice adds a third implementation rather than touching the
interface itself.

`Confirmer::Webhook` POSTs `{amount, currency, merchant, idempotency_key}`
to a configured `confirm_url`, then polls a configured `status_url`
(`?idempotency_key=...`, expecting `{"status" => "approved"|"denied"|
"pending"}`) until it stops answering "pending" or `timeout_seconds`
elapses. A caller-supplied `wait:` callback is the escape hatch for
push-based transports — given one, `Webhook` calls it with the
`idempotency_key` instead of polling, and trusts it to block as long as it
needs to and return `"approved"`/`"denied"` itself. Built on
`Support::HttpClient` (`json_request`/`parse!`), the same house mixin
every adapter gem's `Client` uses — no new runtime dependency, and it
already carries the "deliberately Net::HTTP, no vendor gem" rationale.

Fails closed on timeout, identically to `Terminal`: raises
`ConfirmationDeniedError.new(msg, reason: :timeout, decision: {approved:
false, reason: :timeout, idempotency_key:})`, the same `decision` shape
`Dispatcher#confirmation_check!` already persists onto the transaction
record — that shape is a hard contract this slice doesn't touch.
Deliberately does **not** reuse `Terminal::DEFAULT_TIMEOUT_SECONDS`
(120s) — that's tuned for a human already at a keyboard; an out-of-band
Slack/WhatsApp approval takes minutes, not seconds, so `Webhook` gets its
own default (900s), injectable the same way.

A non-2xx from the confirm or status HTTP call itself (not the 409
`Support::HttpClient` already normalizes to `ConflictError`) raises a new
`Confirmer::WebhookApiError`, kept distinct from
`ConfirmationDeniedError` on purpose: one means "couldn't even ask the
out-of-band approver," the other means "asked, and got a no or no
answer" — a caller needs to tell those apart to know whether retrying the
HTTP call or accepting the denial is the right response.

`docs/plans/agentic-payments.md` was untracked despite committed source
citing it (`errors.rb`, `confirmer.rb`, `policy.rb`) — committed here
alongside the other in-flight plan docs so cloning the repo actually
ships what those citations point at.

Still open after this slice, and after all three: §22 items 2
(`idempotency_provider`), 5 (sandbox credentials), 6's console, and 7's
scheduler — none of them touched across Phases A/B/C.

## 36. §34 reconciled — AP2 mandate signatures are now cryptographically verified; §22 item 2's cross-process race fixed (2026-09-16)

Two unrelated fixes, landed together because both surfaced auditing §22's
close-out state.

**§34 is stale.** It says AP2 support is "mandate-*shape* validation, not
cryptographic AP2 verification — no key infrastructure or trust anchor
exists in this repo to verify a signature against." That's no longer true:
`Ap2::MandateSignature` verifies a `PaymentMandate`'s signature against a
JWK trust-key set (ECDSA, P-256/P-384), `MandateGuard.validate!` calls it
whenever `trusted_keys` are supplied, `PaymentMandate` carries an optional
`kid` and signing payload to identify which key signed it, and
`Dispatcher` takes an injectable mandate-trust-key resolver rather than a
fixed key set — a consumer wires up however it looks up an issuing agent's
current keys (static config, JWKS endpoint, whatever). §34 itself is left
as-written above (it was accurate when written); this entry is the
correction, same pattern §23 used to reconcile stale §12 claims.

**§22 item 2, the race §33 didn't touch.** §33 made `TransactionLog`/
`OrderLedger` storage pluggable but explicitly left `Support::Idempotency`
alone. Auditing it found `#dedup` was never actually safe across
processes: it called `idempotency_store.fetch(key)` then, separately,
`idempotency_store.store(key, yield)` — two independent lock acquisitions
on `FileStore` (each wrapped in its own `with_lock`/`flock`), with only an
in-process `Mutex` in between. Two `portage` invocations racing the same
idempotency key could both observe `NOT_FOUND` in the gap and both run the
mutation — the exact double-charge §9a exists to prevent, on the store
that's supposed to be the cross-process one.

Fixed by adding `#fetch_or_store(key) { block }` to the `Store` interface —
one lock acquisition spanning the whole check-then-set, not two.
`FileStore` holds `LOCK_EX` across the read, the mutation, and the write;
`MemoryStore` keeps its existing fetch-then-store shape unmodified, since
there's no second process to race it there — `Idempotency#dedup`'s
per-key `Mutex` already covers same-process callers. `#fetch`/`#store`
stay on both stores' public interface (the conformance kit's
`conformance_dedup_table` and existing specs use them directly) — only
`dedup`'s own call path changed.

Trade-off worth naming: `FileStore#fetch_or_store` holds the whole-file
lock for the mutation's full duration, not just the metadata read/write, so
two *different* keys now serialize behind whichever one is mid-mutation.
Coarser than a per-key lock would give, but this store is documented for
the single-host CLI case where that contention is rare, and correctness
was the actual gap — a per-key file-lock scheme is more machinery than
this warrants unless real contention shows up.

Verified with a `Process.fork`-based spec (two real OS processes racing
one key, `sleep 0.05` inside the block to widen the window) — fails
against the pre-fix code (`NoMethodError` on the not-yet-existing
`fetch_or_store`, confirming the test isn't vacuous) and passes after.

Still open after this: §22 items 2's `Configuration#idempotency_provider`
accessor itself (the race fix above closes the correctness gap but doesn't
add the promised config-level seam — `idempotency_store=` per-instance
injection is what exists today), 5 (sandbox credentials), and 6's console.
7's scheduler remains correctly gated behind 2.

## 37. §22 item 6, closed — a REPL, not the web panel (2026-09-16)

§16 named "an admin/console panel" as the last piece of item 6, and named
two constraints for it up front: its own session auth (`Authenticator`
guards MCP calls, not a web UI, and the process would also hold live
platform admin credentials in its env) and every rendered field through
`Observability.redact`. Building that panel was still blocked on nothing
today — §33 (Store abstraction) and the journal gem both already existed —
so the remaining work was just "build it." This entry narrows *what* gets
built: a REPL, not a server.

**Why a REPL clears both §16 constraints without solving them.** A web
panel needs session auth because a browser is a new network-reachable
surface on a process already holding admin credentials — anyone who can
reach the panel's port can act as that process. A local IRB REPL
(`portage-cli/exe/portage-console`) has no such surface: whoever runs it
already has shell access to this machine's `~/.portage` files and env, the
same access level `Authenticator`'s own `PermissiveAuthenticator` already
grants the CLI's own-store loopback path (§22's original handoff list,
item 1's neighbor). Skipping session auth here isn't a shortcut around
§16's constraint — the constraint doesn't apply to a process with no
listening socket. Redaction still applies unconditionally: `Observability.redact`
runs on every value `Portage::Cli::Console`'s methods return, REPL or not,
since "no new leak surface" was never the whole of §16's ask — "never
prints a secret" is the other half, and that has nothing to do with
transport.

**Read surface, extended once, as planned.** `TransactionLog::Store` and
`OrderLedger::Store`'s own doc comments (§33) said to extend the
keyed-lookup-only interface "when a second real consumer... needs more
than append-and-replay, not before" — the console is that consumer. Added
`#each_record`/`#all` to both (mirroring `PurchaseJournal`'s existing
names), implemented under the same shared-file lock every other read on
those classes already uses. `#find`/`#completed_since` are unchanged;
this is additive.

**`portage-cli`, not a new gem, and not core.** §16 said a console "wants
its own gem," reasoning that core `portage-ucp` must stay dependency-light
(§2) and a console shipping Rack/a database inside core would break that.
A local REPL ships neither — no Rack, no database, just IRB (stdlib) and a
new runtime dependency on `portage-ucp-journal` (`~> 0.1`, already a
sibling gem with zero dependency on core itself). `portage-cli` already
owns every `~/.portage/*` file this console reads (`History` reads/writes
`history.json` from the same directory) and already ships a second
executable's worth of local-machine tooling in spirit if not in fact, so
`exe/portage-console` extends it rather than standing up a fourth gem for
one REPL script. A genuine web panel, if ever built, still wants its own
gem — that part of §16's reasoning is untouched.

**The journal's real gap, named rather than papered over.** `journal`
comes back empty on a fresh install: `Dispatcher`'s `journal:` kwarg
defaults to `nil` (§2, no auto-require from core), and nothing in
`portage-cli`'s own buy flow (`Buy#adapter_flow` → `Client.for_adapter` →
`Loopback` → `Mcp::Server.build`) passes one — `Mcp::Server.build` only
ever constructs `Dispatcher.new(adapter:, registry:, logger:)`, so
`transaction_log`/`order_ledger` get their real file-backed defaults
(populating `transactions.json`/`orders.json` for real on every loopback
buy) while `journal` silently stays `nil`. `transactions`/`orders` have
real data to show out of the box; `journal` needs a consumer to wire
`journal:` through `Mcp::Server.build` first — left as its own gap rather
than silently wired up here, since that's a change to core's own
server-building API, a different unit of work than the console this entry
closes.

Still open after this: §22 item 5 (sandbox credentials) and item 7's
scheduler (gated behind item 2's `Configuration#idempotency_provider`
accessor). Item 6 itself is now fully closed.

## 38. §37's journal-wiring gap, closed (2026-09-16)

`Mcp::Server.build` now takes a `journal:` kwarg (default `nil`, same
never-`require`d-from-core posture as `Dispatcher`'s own) and forwards it
straight through to `Dispatcher.new`. `Loopback`/`Client.for_adapter`
already forwarded `**server_opts` to `Server.build` before this change, so
naming `journal:` explicitly there (rather than leaving it to fall
through the splat) is the only new surface — any existing caller already
passing `journal:` through `Client.for_adapter` picks this up for free.

`Buy#client_for` — the one place `portage-cli`'s own-store loopback path
builds a session — now passes `journal: Portage::Ucp::Journal::PurchaseJournal.new`.
`portage-cli` already runtime-depends on `portage-ucp-journal` (`~> 0.1`,
for `portage-console`'s read-only view, §37), so this is a `require` plus
one kwarg, not a new dependency. `PurchaseJournal.new`'s own default
(`FileStore.new`, `~/.portage/journal.jsonl`) gives `portage buy` against
your own store the same "populates a real file on every loopback buy"
behavior `transaction_log`/`order_ledger` already had — `journal.jsonl`
now gets real entries alongside `transactions.json`/`orders.json` instead
of staying empty.

Native UCP buys (`Buy#native_flow`, no adapter/loopback involved) are
unaffected — there's no local `Dispatcher` on that path to hand a journal
to; a remote UCP server's own journal-wiring, if any, is that server's
call.

## 39. `PORTAGE_AGENT_PROFILE` needs something real to point at (2026-09-17)

Real UCP servers 422 (`profile_unreachable`) any catalog/cart/checkout call
whose `meta.ucp-agent.profile` doesn't resolve to an actual, spec-shaped
identity document — confirmed live against Shopify. Nothing in this repo
published one. `portage generate agent-profile` (`portage-cli/lib/portage/
cli/generate/agent_profile.rb`) now builds it: `{ ucp: { version, services,
capabilities, payment_handlers }, signing_keys: [...] }`, one P-256 JWK
whose `kid` is its own RFC 7638 thumbprint, `--rotate` to add a key without
dropping old ones. See docs/agent-profile.md for the full hosting contract
and generation/rotation commands.

Deliberately its own class, not a reuse of `Portage::Ucp::Manifest`
(`manifest.rb`): that builds the *business's* `/.well-known/ucp` document
and nests `signing_keys` inside its `ucp` envelope; the agent profile is a
different document (describes the calling *agent*, not the business being
called) and the spec puts `signing_keys` as a sibling of `ucp` at the
document root. Visually similar, structurally not interchangeable —
conflating them would've meant either document lying about its own shape.
`UCP_VERSION` is reused from `Manifest` rather than redeclared, so the two
can't drift to different spec versions independently.

Hosting: `.github/workflows/publish-agent-profile.yml` redeploys the
generated JSON to GitHub Pages (site root + `/.well-known/ucp-agent`) on
every push to `main` that touches it — meets every hosting requirement the
spec imposes (HTTPS, no redirects, `Cache-Control: public, max-age>=60`)
with no extra infra. Requires a one-time repo setting (Pages source =
GitHub Actions) this workflow can't flip itself; noted in the workflow and
in docs/agent-profile.md, not done as part of this change.

Also surfaced, not fixed here: this makes *three* different shapes for
"which URL identifies the calling agent," not two — the spec's own
`UCP-Agent: profile="..."` HTTP header (RFC 8941), the
`arguments.meta["ucp-agent"]["profile"]` shape real Shopify stores actually
expect (what the HTTP transport client now sends, per §37/38's neighboring
work), and this gem's own server reading a flat `_meta["ucp-agent.profile"]`
dotted key (`mcp/server.rb`). Only the middle one matters for talking to a
real store; the other two are internal-consistency questions for
`portage-ucp`'s own server, out of scope here — no evidence a real store
talks to it (see §22).

## 40. §39's two internal shapes, actually reconciled where it was a real bug (2026-09-17)

Of §39's leftover pair, the `UCP-Agent` HTTP header is untouched — §25
already names why (`mcp` 0.25.0's `StreamableHTTPTransport` never surfaces
it to the server, so wiring it means monkeypatching `mcp` internals, not
something to do as a drive-by here). The other one turned out not to be a
mere shape mismatch nobody hits: it was silently dropping data on a path
this repo actually exercises.

`Buy#agent_meta` (`portage-cli/lib/portage/cli/buy.rb`) passes
`meta: { agent_profile: <url> }` to `Session` regardless of which
transport is underneath — deliberately transport-agnostic, per Session's
own doc comment. `Transports::Http` already reads that `agent_profile:`
key correctly. `Transports::Loopback`, the transport `portage buy` against
your own store actually uses, didn't — it forwarded `meta` straight
through as the MCP protocol's `_meta` envelope untouched, and
`Mcp::Server.agent_profile_for` (§39) only ever reads
`_meta["ucp-agent.profile"]`/`_meta[:"ucp-agent.profile"]`. Two different
keys, so every own-store loopback buy silently logged a blank
`agent_profile` in its `tool_call_received`/`tool_called` events — no
error, just missing observability data, and easy to miss since the
existing loopback spec only ever exercised `meta` already keyed
`"ucp-agent.profile"`, never the `agent_profile:` key `Buy` really sends.

Fix is local to `Loopback#call_tool`: extract `meta[:agent_profile]`/
`meta["agent_profile"]` and merge it into `_meta` under the server's own
`"ucp-agent.profile"` key before handing off to `@server.handle`, mirroring
what `Transports::Http#wire_meta` already does for the real-store wire
shape. A caller that already passes the server's own key untouched (as
this gem's specs do) is unaffected — merge only adds the key when the
`agent_profile:` convention was used. New spec case added alongside the
existing round-trip test, keyed off `Buy`'s own convention rather than the
server's, so a future regression here shows up the way it actually would
in production.

## 41. Two more things found taking the gem for a real test spin (2026-09-17)

Installed `portage-cli`/`portage-ucp-client`/`portage-ucp-shopify` exactly
as a user would (`gem install`) and ran `find`/`buy --dry-run` against both
a real Shopify test store (via the own-store adapter path) and the live
external stores from §37/38/39/40's verified allowlist. Two things surfaced.

**Not new, but confirms the cost of not releasing:** every one of
§37–§40's fixes is real, merged to `main`, and still sitting under
`[Unreleased]` in `portage-ucp-client`'s and `portage-cli`'s CHANGELOGs —
neither gem's `VERSION` was ever bumped past what's actually published
(0.3.3 / 0.5.1). Running the *installed* gems reproduced exactly what
those entries describe as already fixed: `find` silently reported "none of
them speak UCP" for all 12 real, live UCP stores probed (§37/38's nested
manifest-shape bug), and `portage buy https://casper.com --query mattress
--dry-run` didn't just fail cleanly — it crashed with a raw, uncaught
`Portage::Ucp::Client::MissingAgentProfileError` (§39's fix for this,
`native_flow`'s targeted rescue clause, only exists in git; the published
`portage-cli` 0.5.1's `native_flow` has no rescue there at all). Rebuilding
and locally reinstalling both gems from this repo's current `main`
resolved both — the code is fine, it just was never shipped. No action
taken here beyond confirming it; whether/when to cut releases is not a
call this pass makes.

**New:** `portage buy --store <shopify-store> --query "snowboard"
--dry-run` against the real Shopify test store failed with a swallowed
`NoMethodError` (`undefined method 'dig' for nil` deep in
`Buy#select_cheapest_shipping`, only visible with the adapter's own
rescue removed) — `create_checkout` was silently returning `nil`. Root
cause: `Buy#full_buy`/`#redirect_checkout` build `line_items` from
`product_id_of(product)` — the catalog product's own id, the same one
`--product-id` matches against and `find`/`compare` print. That's correct
for a backend where "the product" and "the thing you add to a cart" share
one id, but wrong for Shopify: `portage-ucp-shopify`'s `Adapter#cart_lines`
sends it straight through as Storefront's `merchandiseId`, which is a
`ProductVariant` GID, not a `Product` GID (confirmed live: the adapter's
own conformance spec, `conformance_spec.rb`, already documents this exact
split as `existing_product_id`/`existing_variant_id` — the CLI just never
picked the second one). Shopify's Admin API rejected every checkout
mutation with "Invalid id" as a result. That alone would have been a
clear error, but `Buy#adapter_flow`'s `rescue LoadError, StandardError`
(there to keep one broken platform adapter from taking down the whole
command) also swallowed it into a plain `nil`, surfacing as the generic
"No automated path" message — indistinguishable from "this platform has
no adapter at all." Fixed at the call site, not the adapter: a new
`Buy#line_item_id_of` picks the product's first/default variant id when
one exists, falling back to the product id otherwise (`#redirect_checkout`
gets the same treatment against the raw `Portage::Ucp::Product` structs
`adapter.search_catalog` returns there); `#product_id_of` itself is
untouched, since `--product-id` still needs to match against the
catalog-level id `find` shows the caller. `portage-ucp-shopify`'s
`Adapter#cart_lines` is unchanged — per its own conformance kit
(`portage-ucp/lib/portage/ucp/rspec.rb`'s `product_id`/`existing_variant_id`
doc comment), an adapter's cart is entitled to assume the caller already
sent the id its own cart takes; the first attempt at this fix put the
resolution in the adapter instead, which is exactly what the conformance
and live-store specs caught — they already pass a real variant id
straight through, so resolving it a second time as if it were a product
id raised `KeyError` against Shopify's Admin API. Confirmed live: `portage
buy --store <test store> --query snowboard --dry-run` now creates a real
cart against the test store and reports its total. The
broad adapter-level rescue is left as-is (the design rationale in
`Buy#adapter_flow`'s comment still holds for a genuinely unavailable
adapter) — worth revisiting separately if silently-swallowed adapter
errors turn out to be a recurring cost.

## 42. §39–41's "platform allowlist" was our own agent profile (2026-09-22)

The conclusion §39–41 and `ucp-tool-gating-investigation.md` reached — that
Shopify gates UCP tool invocation behind an allowlist of approved agent
partners, and that no client-side fix existed — was wrong. It cost a month
and redirected `portage-ucp-shopify` onto the Storefront API as the only
viable path. The real cause was in `Generate::AgentProfile`.

A UCP server resolves an incoming agent's tool registry from the capability
ids its profile declares. Catalog is registered per action —
`dev.ucp.shopping.catalog.search`, `dev.ucp.shopping.catalog.lookup` — not
as one coarse `dev.ucp.shopping.catalog`. We declared the coarse name,
because that class reused `Portage::Ucp::Capabilities::CATALOG.name`. The
reuse looked like exactly the right move: one constant, no drift between the
manifest we serve and the profile we send, and the class's own comments said
so. But the two documents index different registries. Our manifest has one
Capability object owning all three catalog actions, which is correct there;
the profile needs the per-action ids. Sharing a constant across two
registries that merely look alike is the mistake worth remembering. Also:
versions were `"1"` where the registry uses spec revisions, and `services`
was `{}`, left stubbed for a future signer, which declares an agent that
speaks no service at all.

Two lessons about the investigation itself, which is the part that actually
went wrong — the bug was cheap once seen.

**One capability's honest error was read as another's.** `get_order`
returned `"You are forbidden to make tools/call requests"` while
`search_catalog` on the same session returned `Tool not found`. That read as
one gate surfacing inconsistently across domains, and the inconsistency
itself felt like evidence — an allowlist implemented as a registry filter in
one place and an explicit check in another. It was two unrelated things.
Orders genuinely needs a token carrying `read_global_api_orders`, so that
error was accurate and told us nothing about catalog.

**The test that cleared the profile didn't test the profile.** Real profile
versus a garbage URL produced different errors, which proved the server
fetches and validates the document — and that proof was then treated as
proof the document's *content* was fine. It never varied the one field that
mattered. Both profiles declared the same wrong capability ids. When a test
is meant to exonerate something, check that it varies the part under
suspicion, not merely that it involves it.

Shopify's `docs/agents/profiles/auth-and-rate-limiting` documents an
anonymous tier — "no credentials or signatures provided" — carrying catalog,
cart and checkout build/edit tools. It was available to read the whole time
and contradicts the allowlist theory outright. Reading the vendor's own
permission model before inferring a permission model would have ended this
in an afternoon.

### The bug underneath

With tool calls working, `create_cart` returned `status: "success"` and an
empty cart: `line_items: []`, zeroed totals, `merchandise_out_of_stock`
naming a variant `search_catalog` had returned as available seconds before.
The UCP `context` object (`address_country`, `address_region`,
`postal_code`, `currency`, `language`) was never sent, and a store resolves
which market — and so which publication and which inventory — a call is
scoped to from it. The spec calls context "provisional hints ... unsupported
hints may be ignored without error", which reads as decorative.

This failed open, in the worst available way: a plausible wrong answer, not
an error. "Already sold out" reads as the merchant's stock problem. Nothing
in the response suggested the caller had omitted something. Worth watching
for elsewhere in this protocol — an optional-looking field whose absence
produces a valid-shaped, wrong result rather than a rejection.

Fixed by threading `context:` through `Session` and `Transports::Http`,
built from `PORTAGE_SHIP_*`/`PORTAGE_CURRENCY`/`PORTAGE_LANGUAGE` by the new
`Portage::Cli::BuyerContext`. That's deliberately not a method on
`ShippingProfile`, despite reading three of the same env vars: an address is
all-or-nothing because a half-filled one can't be submitted, while a context
is specified as partial and a country alone resolves a market. Opposite
completeness rules, so they stay separate objects.

`Transports::{Loopback,Stdio}` drop `context`/`cart_id` before dispatch —
they hand arguments to our own flat-argument server, which splats them into
an Adapter signature with no such keywords. Dropped per transport rather
than branched on in `Session`, so each transport keeps owning which
arguments it understands.

One further schema-versus-server discrepancy: `checkout.cart_id`'s schema
says a cart id alone converts a cart into a checkout ("the business uses
cart contents and ignores overlapping fields"). The live server rejects that
with `missing required properties: line_items`, so both go out.

### What's actually gated

`complete_checkout`, and nothing else. It needs checkout permission on the
client's token *and* the merchant having the agent's channel enabled,
granted case by case with no public application. The supported path without
it is the `continue_url` on every cart and checkout response — the shopper
finishes in the merchant's own checkout. So browse → select → cart →
checkout → hand-off works against any Shopify store today, credential-free.

`portage-ucp-shopify`'s Storefront path stays: still right for a merchant
who hands us their credentials, still the only way to serve their catalog
through *our* server. What changed is that it's no longer the only way to
shop a Shopify store. Discovery remains Shopify's — `/.well-known/ucp` on
the merchant's domain points at their platform-served endpoint, with no
override for an installed app — which is a distribution problem, not a
technical one.

## 43. Third-party validation of anonymous UCP, and what it changed (2026-09-22)

§42 fixed the agent profile and confirmed the fix against `catalog.shopify.com`,
one third-party storefront and this project's dev store. That's three stores,
all reached the same way, and two of them ours in the sense that matters — we
knew what was in them. Before releasing on the strength of it, the same flow
was run against thirteen unrelated live Shopify stores found by probing
`/.well-known/ucp`, with deliberately hostile inputs.

The headline holds. Discovery, `search_catalog`, `create_cart` and
`create_checkout` all answer anonymously — no token, no signature, no
approval — on every store that advertises the capabilities. Multi-line carts
work: three distinct variants at quantity two each came back as three lines
with correct per-line and cart totals on every store that had the stock.
`create_checkout` from a multi-line cart returned `requires_escalation` with
`dev.shopify.card` and `dev.shopify.shop_pay` handlers advertised, which is
the documented no-grant outcome and not an error.

Three things the narrow test hadn't shown.

**An omitted `context` has three outcomes, not one.** §42 recorded that it
empties the cart. Across nine stores: three built a correct cart with no
context at all, one emptied it, and five priced the cart in the market of the
*caller's IP address* — this run was from Bangkok, so `kith.com`,
`glossier.com`, `chubbiesshorts.com`, `mejuri.com` and `thelightyard.co.uk`
all returned THB totals. The gem always sends a context, so none of this is a
live bug; it matters because the empty cart is the *easy* case. A cart with a
plausible total in the wrong currency carries no message saying so, and an
agent reporting "£990" as "฿44,936" is a worse outcome than one reporting
nothing. Generalising from one store's failure mode to "the" failure mode is
the §42 mistake in miniature, which is why this was worth writing down rather
than just noting the fix still works.

**A context is necessary, not sufficient.** On `mejuri.com`, `create_cart`
with `US`/`USD` or `GB`/`GBP` returns empty with
`merchandise_out_of_stock`; the same variant with `CA`/`CAD` carries fine.
The store simply doesn't publish that product into those markets. Worse,
its `search_catalog` ignores the context outright — every market asked got
the same CAD prices at `availability.available == true` — so the search
result actively misleads about what the cart will accept. `search` and
`cart` disagreeing about which market a call is in is not something the spec
forbids or the response signals.

**Server refusals were escaping the CLI as backtraces.** A genuinely
sold-out variant made `portage buy` die with an unhandled
`Client::ServerError` whose `#message` was the store's entire several-
kilobyte `ucp` envelope. The store had answered properly — `messages[]`
carrying `out_of_stock`/"Sold out", plus a `continue_url` — and all of it was
thrown away. `ServerError` now parses a JSON error body onto `#payload` and
exposes `#summary`/`#continue_url`/`#server_messages`, and `Buy#native_flow`
reports it as a normal outcome with the store's own sentence and link, the
same posture `requires_escalation` and `PaymentPermissionError` already had.
The general lesson: the two error paths that got this right were the two
someone had hit live. The one that hadn't been hit live still had the
default "raise and hope" handling, in a CLI whose whole job is to be run by
people.

Hostile inputs behaved: quantity `-1` is a clean `ServerError` naming the
variant, quantity `0` and an empty `line_items` give an empty cart at
`status: success`, and a bogus variant GID gives "The merchandise with id
... does not exist." Two notes without fixes. Quantity is clamped
per-store with no signal — `999999` came back as 10 on one store, 13 on
another, and 999999 on a third (a £989,999,010 cart), so nothing between an
agent and an absurd order but the store's own limits. And `create_cart` is
not idempotent server-side: the same `idempotency-key` sent twice produced
two different cart ids on all three stores tested. The client sends the key
correctly; the guarantee just isn't there to rely on, so no caller should
treat a retried `create_cart` as safe.

## 44. Handoff reconcile, Phases 1–2 — built ahead of Phase 0's live check (2026-09-24)

docs/plans/handoff-reconcile.md Phase 0 calls for a live signal check
against a real store (a real handoff, polled `get_checkout` before/during/
after payment) before building anything else — the plan's own §42/§9-style
"verify the platform's behaviour first" lesson. This session had no live
store credentials available (`.env` empty in this checkout; the
`ucp-test-bc2vif1p.myshopify.com` dev store's Admin token, per §17,
expires in ~24h and wasn't refreshed here) and no way to run a real
browser-side card payment. Phase 0 was **not run**.

Decided (with the user) to build Phases 1–2 anyway, on the plan's own
default assumption — `completed` is observable on `get_checkout` after the
shopper pays — since that's what the UCP checkout schema's status enum and
every other adapter's own conformance spec already assume, and the
alternative (do nothing until a live store shows up) blocks real progress on
a session with no live credentials to unblock it with. **This is an
unverified assumption, not a confirmed one.** Before relying on this in
production against a real store, run the Phase 0 check the plan describes
and update this entry with what's actually observed — in particular whether
`get_checkout` still answers after the shopper completes at `continue_url`,
or starts 404ing (the plan's Phase 1 "gone" branch, already handled here as
the `resolution: "unknown"` path, but never exercised against a real store).

**What shipped:**
- `TransactionLog::OPTIONAL_ATTRIBUTES` (`settled_by`, `handoff_reason`,
  `store_url`, `expires_at`, `resolution`, `counts_toward_caps`) — a fixed
  allowlist `#reserve`/`#complete` accept via `**optional_attributes`,
  raising `ArgumentError` on anything else. No `reserve_handoff`/
  `settle_handoff` pair, per the plan's "core changes stay minimal, additive
  and in one place." `#completed_since` filters `counts_toward_caps: false`
  in the `TransactionLog` wrapper, not in `Store`/`FileStore` — every Store
  and every caller (CLI, MCP server, Dispatcher) gets the same numbers.
- `Portage::Cli::HandoffReconciler` (portage-cli) — settles one pending
  `settled_by: "shopper"` record from the store's own `get_checkout` status,
  per the plan's outcome table (`completed`→complete, `canceled`→failed,
  in-progress→stays pending, not-found/transport-error/reconnect-failure→
  stays pending until `expires_at`, then failed with `resolution: "unknown"`
  or `"expired"`). Reconnects generically across native UCP and any
  configured platform adapter (mirrors `Buy`'s own discovery chain,
  extracted into `Portage::Cli::HomepageFetch`/`PermissiveAuthenticator` so
  neither class duplicates the other's logic) — this was the "needs to be
  fluid across adapters" requirement, not just Shopify.
- `portage orders reconcile [--checkout ID] [--json]` (portage-cli).
- `Buy#hand_off` now reserves the pending record (best-effort — a failed
  write is a report warning, never blocks the hand-off), and Phase 2's
  `handoff_spend_mode` (`block`/`warn`/`precheck`, `PORTAGE_HANDOFF_SPEND_MODE`)
  — `precheck` runs `PolicyGuard.check!` at hand-off time and suppresses
  auto-open (never the URL) when this checkout would already exceed the
  buyer's own cap.

**Deliberately not built this session:** Phase 3 (`--wait`/NDJSON events,
the `macos`/`journal`/`terminal` notify channels beyond the webhook
`HandoffReconciler` already fires) and Phase 4 (WebMCP checkout completion,
already a sketch in the plan). Phase 1's reconcile is useful standalone via
cron/launchd without `--wait`; scoping this session to Phases 1–2 kept the
untested-against-a-real-store surface smaller while Phase 0 is still open.

## 45. Proxy support, Phase 0 — env-proxy behavior confirmed against a real local proxy (2026-09-24)

`docs/plans/proxy-support.md` Phase 0 asks a narrow question before any
`ProxyConfig`/`Support::Connection` code gets written: does Ruby's own
`HTTPS_PROXY`/`HTTP_PROXY`/`NO_PROXY` support already work at the nine raw
`Net::HTTP.start` call sites (`Support::HttpClient`, `Check`,
`Support::TokenExchange` in core; `buy`/`search_backends`/`payment_methods`/
`notifier` in portage-cli; the Shopify and Instagram adapters' clients) plus
`portage-ucp-client`'s Faraday-based transport? Evaluated against a real
local CONNECT-capable TCP proxy (a plain-Ruby `Socket` server, no gem — see
`spec/support/local_proxy.rb` in each of the five gems it was needed in),
not just WebMock stubs.

**The headline finding contradicts the plan's own framing.** The plan's
Phase 0 checklist and its README/tutorial example both assume `HTTPS_PROXY`
is the variable that matters for an `https://` target. It isn't — for
Net::HTTP. `Net::HTTP#proxy_uri` (`net-http` gem, confirmed on 0.9.1, and
this is long-standing documented stdlib behavior, not a version-specific
bug — see the rdoc for `Net::HTTP@Proxy+Server`) builds its env-lookup URI
with a **hardcoded `"http"` scheme**, regardless of `use_ssl?`:

```ruby
def proxy_uri
  @proxy_uri ||= URI::HTTP.new("http", nil, address, port, nil, nil, nil, nil, nil).find_proxy || false
  ...
```

So `:ENV` proxy mode reads **only `http_proxy`/`HTTP_PROXY`, for both
`http://` and `https://` targets** (the https case tunnels through it via
`CONNECT`, same as it would through an explicitly-configured proxy).
`https_proxy`/`HTTPS_PROXY` is never consulted by Net::HTTP. Confirmed on
all nine call sites: setting only `HTTPS_PROXY` leaves every one of them
proxying nothing, silently — no error, no warning, just a direct connection.

**Faraday and Net::HTTP do not behave the same**, despite both ultimately
delegating to the identical stdlib `URI::Generic#find_proxy`. Faraday
(`Connection#proxy_from_env`) builds its lookup URI from the *request's own
scheme* — `https_proxy` for an `https://` target, `http_proxy` for an
`http://` one — with no cross-fallback either way. `portage-ucp-client`'s
real UCP/MCP tool calls go through the `mcp` gem's `MCP::Client::HTTP`,
which is Faraday-based (`Faraday.new(url)`, no explicit `proxy:`), so that
one code path — alone among everything the plan lists — genuinely does
honor `HTTPS_PROXY`. `Client.fetch_manifest` in the same gem, though, is a
bare `Net::HTTP.get_response` call, not Faraday, so the manifest-fetch half
of a `Client.discover` inherits the `http_proxy`-only rule while the
tool-call half doesn't — one gem, two behaviors, for two halves of the same
logical operation.

Everything else the plan asked to confirm checked out close to expectation,
once `http_proxy` (not `https_proxy`) is the variable under test:

- **No accidental bypass.** None of the nine sites pass an explicit
  `p_addr` — `Net::HTTP.start(host, port, **opts)`'s own arg-parsing
  (`p_addr = :ENV if arg.size < 2`) means every one of them gets the
  `:ENV` default. Not a bug hiding in this codebase; the whole gap is
  upstream.
- **Credentials.** `user:pass@host:port` in the proxy URL reaches
  `Proxy-Authorization: Basic …` correctly, for both Net::HTTP (CONNECT
  tunnel and plain-HTTP absolute-URI request) and Faraday (which delegates
  to the same Net::HTTP mechanism under `faraday-net_http`).
- **Case.** `http_proxy` (lowercase) wins if both cases are set; uppercase
  `HTTP_PROXY` alone is honored outside a CGI-like environment (a
  `warn` fires — the httpoxy-CVE mitigation) and is ignored entirely when
  `ENV["REQUEST_METHOD"]` is set (none of Portage's call sites run under
  CGI, but worth knowing for anyone embedding this in one). `no_proxy`/
  `NO_PROXY` are both read regardless, lowercase winning if both are set.
- **`NO_PROXY` matching is suffix-based, not exact.** A bare
  `no_proxy=example.com` (no leading dot) bypasses both `example.com`
  itself and any subdomain of it — `URI::Generic.use_proxy?` compares
  `".#{hostname}".end_with?(".#{p_host}")`. A leading-dot entry
  (`.example.com`) bypasses subdomains *only*, not the bare domain — the
  asymmetry runs the other way from what the leading dot usually signals
  in `no_proxy` conventions elsewhere. `host:port` entries only bypass on
  a matching port. CIDR entries (`10.0.0.0/8`) match only when the target
  hostname actually resolves at proxy-resolution time (`IPSocket.getaddress`,
  rescued on failure) — a non-resolving host silently skips CIDR checks
  rather than raising. **`NO_PROXY=*` is not honored as "bypass
  everything"** the way curl/npm/etc. treat it; Ruby's stdlib has no
  special case for a bare `*`, so it's just an ordinary (non-matching)
  token. A separate, unconditional rule bypasses the proxy whenever the
  *target* hostname itself resolves to loopback (`127.0.0.0/8`/`::1`),
  regardless of `no_proxy` content.

**Shipped on the strength of this:** a "Running behind a proxy" section in
the root README and a corrected example in `docs/cli-usage-tutorial.md`
(using `http_proxy`, not the plan's original `HTTPS_PROXY` snippet — that
example would have silently done nothing against these call sites), a
`portage doctor` check reporting the effective proxy with credentials
redacted to `http://***@host:port` and flagging the HTTPS_PROXY-alone
footgun by name, and a regression spec per call site (`spec/proxy_support_spec.rb`
in `portage-ucp`, `portage-cli`, `portage-ucp-shopify`, `portage-ucp-instagram`,
`portage-ucp-client`) asserting against the real local proxy so Phase 1's
`Support::Connection` refactor can't silently regress any of this. Phase
1+ (the actual `ProxyConfig`/`Support::Connection` seam, CLI flags, doctor
reachability/gateway checks, inbound) is unaffected by any of this and
starts from a codebase that now knows exactly what it's replacing.

## 46. WebMCP Shopify preset fingerprint, taken live (2026-09-28)

`docs/plans/webmcp-universal-outbound.md` Phase 1 shipped `Presets::SHOPIFY`
with a fingerprint of the 7 tool names the 2026-09-23 sweep had written
down, out of 11 it counted. `Presets.detect` matches exact sets only, so
that fingerprint would never match a real store. The sweep was rerun the
same day: headless Chrome through Ferrum, `WebMcp.polyfill_js` injected
before page scripts (a browser with no `navigator.modelContext` and no polyfill
gets no tools: Shopify only exposes `window.Shopify.actions` there), 5 s wait, `bridge.list_tools`.

| Store | Tools | `detect` |
|---|---|---|
| ColourPop, tentree, Kylie Cosmetics, Brooklinen, Allbirds, Billabong, The Light Yard | 11 | `:shopify` |
| Gymshark, Fashion Nova | 0 | `nil` |

All seven register the same names **and** byte-identical input schemas
(one distinct SHA-256 set across them). The four names missing from the
first pass: `browse_store`, `show_variant`, `manage_orders`,
`search_shop_policies_and_faqs`. They stay unmapped; none has been checked
against a Session method. Matching is by exact name set, so when Shopify
adds, drops or renames a tool, `detect` misses and the page is treated as
unknown (Phase 2's matcher), never mapped with a stale preset.

Not checked here: whether a checkout URL taken from the bridge's browser
still holds the cart in another browser (Phase 1's other live check). It
means adding to a real store's cart, so it's left for a supervised run.

## 47. WebMCP's `nil`-capabilities bug: a spec double that agreed with the bug it stood in for (2026-09-28)

`docs/plans/webmcp-universal-outbound.md` Phase 0 opened on a bug that made
every earlier phase of the plan pointless before it existed: `Buy#webmcp_flow`
called `Portage::Ucp::WebMcp.connect(bridge: @webmcp_bridge)` with no
`capabilities:` argument. `Session#advertises?` reads straight off whatever
`capabilities:` it was built with, and with none given that's `nil`, not an
empty array — so `session.advertises?(CART_CAP)` returns `nil`, `&&`-ed
against another `nil`, both falsy, and `Buy#webmcp_flow`'s own gate
(`return nil unless session.advertises?(CART_CAP) &&
session.advertises?(CHECKOUT_CAP)`) always fell through to platform-adapter
detection. The WebMCP path had never once run against a real page since it
was written.

`buy_spec.rb` didn't catch it, and the reason is the interesting part: its
existing WebMCP case stubbed `WebMcp.connect` to return an
`instance_double(..., advertises?: true)` — a double that answers `true`
unconditionally, regardless of what `capabilities:` `#call` actually passed
it. The spec was asserting that `Buy` calls `connect` and behaves correctly
*given* a session that advertises cart+checkout; it was never asserting
that a *real* `connect` call produces such a session. A double built to
stand in for the collaborator can quietly stand in for the collaborator's
bug too, if nothing ever runs the real thing alongside it.

The fix has two parts, matching the two things that were wrong: `WebMcp::
Capabilities.for(transport)` (new) maps the actions a page answers, after
`tool_names:`/`prefix:` resolution through the new `Transport#answers?`, to
the `dev.ucp.shopping.*` capability each one starts (`search_catalog` →
catalog, `create_cart` → cart, `create_checkout` → checkout, `get_order` →
order — a capability counts on the *starting* action, so a catalog with
search but no lookup still counts). `WebMcp.connect` now calls it whenever
the caller passes no `capabilities:` of their own, reading the page once
inside `connect` for it (a `BridgeError` can therefore now raise from
`connect` itself, not just from a later call — `Buy#webmcp_flow` already
rescued that error class, so this needed no new rescue). And the spec gap
got a case built to fail without the fix and pass with it: "runs the WebMCP
flow through the real connect against a page's tools," with no
`instance_double` between `Buy` and `connect` at all.

## 48. WebMCP preset matching: exact fingerprint, or nothing (2026-09-28)

Phase 1 needed a rule for how confidently a page's tool list has to match a
known platform before its `tool_names:`/`wire:` get applied automatically —
`Presets.detect` runs with no shopper watching, so a wrong guess here is
worse than a wrong guess Phase 2's `Matcher` merely *proposes* for a human
to confirm. The rule that shipped: `Presets::SHOPIFY.fingerprint` is the
full, exact set of tool names Shopify's WebMCP pages register (11, taken
live — see entry 46), and `Presets.detect(tools)` matches only when a
page's own sorted tool names equal that set exactly. Not a subset check,
not "at least N of these," not weighted scoring — equality or nothing.

Two things this rule deliberately never consults, because both are page
content and therefore untrusted, the same boundary `Matcher`'s own module
comment draws for a tool's `description`: a `generator` meta tag or
`window.Shopify` global (either could be present on a page that registers
nothing WebMCP-shaped, or absent on a real Shopify storefront running an
unusual theme), and a tool's own name or description text in isolation (a
page could register an eleventh, decoy tool alongside ten real ones and
call it anything). The fingerprint is what the mapping actually depends
on — the literal set of callable tools — so forging one costs registering
every tool in it with a matching input schema, not just a lookalike label.

The cost of exactness is that a platform changing its tool set — Shopify
adding, dropping, or renaming even one of the eleven — makes `detect` miss
for every store on the new set, with no partial credit and no
notification. That's accepted, not overlooked: a miss falls through to
Phase 2's matcher (propose-and-confirm) rather than silently applying a
preset that's gone stale, which is the failure mode this rule exists to
rule out. The alternative — matching on a subset or a similarity threshold
so small platform changes don't break detection — was rejected for the
same reason Phase 2's mutating actions need a shopper's confirmation: a
close-but-not-exact match is exactly the shape a page trying to borrow a
preset it doesn't actually implement would produce.

## 49. WebMCP autofill: two "assume the safe thing" defaults (2026-09-28)

Phase 3 needed a stance on two questions where the tempting default —
assume the common case — is also the one that could put money in front of
an agent instead of a shopper. Both landed on the opposite of the tempting
default.

**`ScriptEvaluator#headless?` treats "unknown" as headless.** A hand-rolled
bridge, or one of the three built-in driver helpers (`.ferrum`/
`.playwright`/`.selenium`) called with no `headless:` argument, reports
`nil` — not "false," not "assume a normal desktop run with a visible
window," which is what most callers building a bridge for interactive use
probably are running. `WebMcp::Autofill.headless?` reads that as headless
anyway: `!(bridge.respond_to?(:headless?) && bridge.headless? == false)` is
true unless the bridge explicitly says `false`. The reasoning is narrow and
specific to what autofill is for: the entire point of stopping short of
payment and handing off is that the shopper takes over in a browser they
can see and click in. A bridge that can't or won't say whether its browser
is visible gives no evidence that assumption holds, and the failure mode of
guessing "headed" and being wrong is an agent silently typing a shopper's
address into a browser window nobody is looking at, with no one there to
notice the run stalled at `express_stop`. Guessing "headless" and being
wrong just means a real headed run reports `autofill_needs_headed_browser`
and asks the caller to pass `headless: false` — a one-line, discoverable
fix, not a silent one.

**`Presets::SHOPIFY.checkout_selectors` shipped empty, not guessed.**
Autofill matches fields by their `autocomplete` attribute first and only
falls back to a preset's own CSS selectors when nothing on the page
carries a matching one. Shopify Checkout's fields are documented to use
standard `autocomplete` values, which is a real reason to expect the
fallback is rarely needed there — but "rarely needed" was written down as
a reason to leave the fallback empty pending a live check, not as license
to fill it with selectors nobody has run against a real Shopify checkout
page this session. A guessed selector that's subtly wrong (a checkout
redesign, a locale variant, an A/B test) is worse than no selector: it
either silently fills the wrong field or silently fills nothing while
looking configured, versus today's honest `unmatched` entry in the
autofill report. `checkout_selectors` defaults to `{}` on any `Preset` that
doesn't set one (`Preset#checkout_selectors = self[:checkout_selectors] ||
{}`), so this is the same "absent means genuinely not attempted" posture
`Presets` already applies to `detect` missing and `Matcher` applies to a
score below its floor — nowhere in this plan does "we don't know" get
silently upgraded to a guess.

## 50. WebMCP live checks against a real Shopify checkout (2026-09-28)

The three live checks `docs/plans/webmcp-universal-outbound.md` left open
ran against The Light Yard (a `:shopify` store in entry 46's sweep). Setup:
headed Chrome through Ferrum, `WebMcp.polyfill_js` injected before page
scripts, `ScriptEvaluator.ferrum(page, headless: false)`, one £39 variant
at qty 1, and a fake identity (Portage Test, `@example.com` email, a
`07700 900000` phone, 1 Example Street, Chesterfield). `portage buy
--dry-run` can't get here: `cli.rb:263-265` never passes `webmcp_bridge:`,
so `Buy#webmcp_flow` returns nil at `buy.rb:298`. The script drove the
library directly instead, mirroring `#webmcp_handoff_checkout_flow`:
`connect(preset: :shopify)` → `create_cart` → `get_cart` →
`proceed_to_checkout` on the bridge. Nothing was clicked or submitted,
nothing went into the page except through `Autofill.call`, and the cart was
cleared afterwards. The scripts and screenshots are in
`tmp/live-checks-2026-09-28/`.

**Check 1: the checkout URL in another browser. Passed for the cart.** The
URL shape after hand-off:

```
https://thelightyard.co.uk/checkouts/cn/<REDACTED>/en-th?_r=<REDACTED>&auto_redirect=<REDACTED>&edge_redirect=<REDACTED>&skip_shop_pay=<REDACTED>
```

The `en-th` locale and THB prices came from the run machine's geo-IP. The
currency switched to GBP once a UK address was filled. Opened in a second
Chrome with a clean `user-data-dir`, Shopify redirected to a different
checkout path, but the same line item was there at qty 1 with the same
price. The contact and shipping values autofilled in the first browser were
not: the second browser's form was empty. So the cart can move to the
shopper's browser, but an autofilled checkout can't. When autofill has run,
hand-off stays in the bridge's own browser.

**Check 2: does autofill reach real fields? Not as committed.**
`assets/autofill.js` doesn't parse. Its header comment says
`PORTAGE_SHIP_*/buyer context`, and that `*/` closes the comment. Every
`Autofill.call` in a real browser raises `BridgeError: … SyntaxError:
Unexpected identifier 'context'`. Node reports the same error for the file
on its own. The Phase 3 specs stub `#autofill` and never evaluate the
asset, the same gap entry 47 describes for a double standing in for its
collaborator. The check script then swapped in the asset with only that
comment text changed (lib code untouched), to see how far the rest gets:

| Requested token | Page field (`autocomplete`) | Result |
|---|---|---|
| `shipping given-name`, `shipping family-name`, `shipping address-line1`, `shipping address-level2`, `shipping postal-code` | same token | filled by autocomplete |
| `shipping country` | Shopify's autofill-capture input (`shipping country`), which Shopify copies into the `countryCode` `<select>` (`shipping country-name`) | filled; the select changed on its own |
| `email` | `shipping email` | missed; filled with the new fallback selector |
| `shipping tel` | `shipping tel-national` | missed; filled with the new fallback selector |

Every field is in the top document. None is in a shadow root, and none
rendered late. Shopify's hidden-looking `autofill_*` capture inputs share
tokens with the real fields. `findByAutocomplete` takes the first match in
DOM order, which is the real field. Once Shopify switched the real address
input to `autocomplete="none"` (its address-lookup combobox), a retry
filled the capture input instead, and Shopify copied it across. Only the
fields listed above changed value. The page's text inputs `shop_pay_approval_id`
and discount code were untouched, and it has no `type="hidden"` or
`password` input and no `cc-*`/`transaction-*` token. The card fields are
six `checkout.pci.shopifyinc.com` iframes, which autofill can't reach.
Shopify filled "Name on card" from the shipping name itself, inside its PCI
iframe, which autofill.js can't touch. `Presets::SHOPIFY.checkout_selectors`
now holds the two selectors that closed the gap. Both match on Shopify's
own `autocomplete` value, not its generated ids. With them, `Autofill.call`
returned `outcome: :filled` with all 8 tokens and `unmatched: []`.

Not reached: a `<select>` through the selector fallback. `fillField` uses
`HTMLInputElement`'s value setter for anything that isn't a textarea, so a
selector pointing at a `<select>` would probably throw. Country never hit
that path here because the capture input matched first.

**Check 3: cheapest rate. Nothing to choose.** The rates appeared within a
few seconds of the address being filled, with no click. For about a second
Shopify shows two disabled skeleton radios (`shippingMethods-first`/`-second`,
no label, no price), then replaces them. For this address there was one rate, and a single rate has
no radio at all:

```html
<fieldset id="shipping_methods"><legend>Choose a shipping method</legend>
  <div role="group"><div><h3><p><strong>Standard</strong></p></h3>
    <div id="shipping_methods-…-details"><p>1 to 2 business days</p><p>Signature required</p></div></div>
    <div id="shipping_methods-…-secondary"><strong>£50.00</strong></div></div></fieldset>
```

`selectCheapestRate` returned `[]`, which is correct: there was no choice
to make. It says nothing about a real multi-rate picker. Two things there
are unverified: whether each price sits in the radio's `<label>` (the
single rate puts it in a sibling `-secondary` div), and `RATE_PRICE`'s
currency list, which has no `฿`/`THB` and would miss rates on a checkout
still in Thai baht. Trimmed markup is in
`tmp/live-checks-2026-09-28/rate-picker.html`.

## 51. autofill.js parses, dry runs stop before the cart, and the live rerun (2026-09-28)

Entry 50 left `assets/autofill.js` unparseable and a few smaller gaps open.
This entry fixes them and reruns the live checks against the unmodified
library.

**The `*/` bug, and why no spec caught it.** The header comment said
`PORTAGE_SHIP_*/buyer context`. That `*/` ends a block comment, so the rest
of the line was parsed as code and the file raised `SyntaxError: Unexpected
identifier 'context'` before anything ran. It shipped because no spec ever
handed the real file to a JavaScript parser. `autofill_spec.rb` tested
`Autofill.call` against a fake bridge whose `#autofill` returned a canned
Hash, and `script_evaluator_spec.rb` only checked that the expression
*started with* `Assets.read('autofill.js')`, passed to a stubbed `evaluate:`.
Both are right for what they test, and neither ever evaluates the script.
This is entry 47's gap again: a double standing in for its collaborator
hides a broken collaborator. The other three assets had never hit this
because `assets_spec.rb` already runs them under node. The comment now says
"the PORTAGE_SHIP_* variables and buyer context". Two new specs close the
gap:

- `asset_syntax_spec.rb` runs `node --check` on each asset **in the form the
  gem hands a browser**: `ScriptEvaluator.autofill_expression`/`.expression`
  for the two function-expression assets (`(<src>)(...)`), and
  `WebMcp.polyfill_js`/`Registrar#to_js` for the two plain scripts. Wrapping
  every file as `(<src>);` doesn't work: polyfill.js and registrar.js end in
  `;`, and `(...;)` is itself a syntax error. The spec also fails if a file in
  `assets/` isn't in its list, so a new asset can't skip the check. It skips
  with a message when `node` isn't on PATH. A run against the pre-fix file
  fails with the exact error from entry 50. polyfill.js, consumer.js and
  registrar.js all parse. Every `*/` in them closes a comment it was meant
  to close: their header comments and a few one-line `/* … */` notes.
- `autofill_js_spec.rb` runs the real script through the real
  `ScriptEvaluator#autofill`, in a `NodeBrowser` tab holding a small fake
  checkout DOM (`spec/support/fake_checkout_dom.js`, no npm dependency). The
  fake's value setters throw `TypeError: Illegal invocation` when called on
  the wrong element type, as Chrome's do, so the `<select>` bug below
  actually fails there. `NodeBrowser` now reads node's stdout as UTF-8. With
  no `LANG` set Ruby read it as US-ASCII and choked on the first `฿`.

**`<select>` through `checkout_selectors`.** `fillField` called
`HTMLInputElement`'s value setter on anything that wasn't a textarea, which
throws on a `<select>`. It now picks the select's own option: exact value
first, then visible text (case-insensitive, trimmed), set through
`HTMLSelectElement`'s setter, with the same input/change events. If no
option matches, the token goes in `unmatched`. Nothing throws, and the
select is left as it was.

**Rate prices in any currency.** `RATE_PRICE` only knew
USD/EUR/GBP/CAD/AUD and `$£€`. Entry 50 saw this checkout in THB until the
UK address switched it to GBP. The first version of this fix widened it to
one regex (any `\p{Sc}` symbol or any three capitals, before or after the
amount), but a single leftmost-match regex read the wrong number. In
"Royal Mail Tracked 48 £3.50" it matched "48 £", giving 48, and in "DPD 24
hours £6.00" it took "DPD" as a code and read 24. Tracked 24/48 are Royal
Mail's standard service names, and DPD/DHL/UPS/TNT/EMS are all three
capitals, so both cases are common. `ratePrice(text)` now tries four
patterns in turn and takes the first hit: symbol then amount, amount then
symbol, ISO code then amount, amount then ISO code. The two ISO passes step
through every match and accept only a real ISO 4217 code, taken from
`Intl.supportedValuesOf("currency")` (Chrome 99+, Node 18+) and built once
per autofill call. Where that isn't available, any three capitals still
count. So "DHL 24 THB 150" reads as 150. The amount can carry thousands
separators: the old pattern would have read `฿1,950.00` as 1.95. The last
separator counts as the decimal point only when one or two digits follow
it. "Free" still counts as 0.

**Dry runs on the hand-off path.** `Buy#webmcp_handoff_checkout_flow` never
checked `@dry_run`. A library caller passing `dry_run: true` still added to
the store's real cart, navigated the bridge's tab to checkout and ran
autofill (including its prompt). `#full_buy`'s dry run goes as far as
`create_checkout`, because a UCP checkout is a server-side document the
store expires on its own. This path is different: every step after the
search changes something outside the process. It now returns right after
product selection with outcome `dry_run`, `handoff: nil`, and a `would:`
key (`line_items`, `handoff_checkout`, `autofill`: whether the mode is
approved, with no prompt). There's no `checkout_id`, so `History` records
it as a search. Three `buy_spec` cases cover it, and all three fail without
the guard.

**Live rerun.** Same setup as entry 50 (headed Ferrum, polyfill, The Light
Yard, fake identity, qty 1), driven by
`tmp/live-checks-2026-09-28/live_check.rb`. The script now puts the repo's
own `lib/` dirs first on the load path, checks that `Assets::DIR` is under
the repo, and has no in-memory patch. Nothing was clicked, and nothing went
into the page except through `Autofill.call`. No CAPTCHA or challenge
marker appeared at any stage.

- **Check 2 passed as committed.** The first `Autofill.call` returned
  `:filled` with all 8 tokens (`email`, `shipping given-name`/`family-name`/
  `address-line1`/`address-level2`/`postal-code`/`country`/`tel`) and
  `unmatched: []`. Field snapshots before and after each call show no
  changed `cc-*`/`transaction-*`/hidden/password field. The page has none
  of those in its top document; card entry is six
  `checkout.pci.shopifyinc.com` iframes. The only fields that changed were
  the requested ones, Shopify's `autofill_*` capture copies of them, and
  selects Shopify updates itself from those values (`countryCode`,
  `phone_country_select`). Every later address variation also returned
  `:filled` 8/8.
- **The `<select>` fix, live.** An extra call with only `shipping country`
  and the fallback `select[name='countryCode']` returned `:filled` in real
  Chrome. The select already held `GB`, so its value didn't change. Before
  the fix this call would have thrown.
- **Check 3 still open: one rate every time.** Across six address/item
  combinations, all entered by autofill alone with no click, the shipping
  section only ever showed a single rate, with no radio. For the £39
  after-care pack: Chesterfield S40 1ZZ, Kirkwall KW15 1AA (Orkney), Belfast
  BT1 1AA and Portree IV51 9AA (Skye) all gave "Standard, 1 to 2 business
  days, signature required, £50.00". For a 15 kg bollard light: Chesterfield
  and Kirkwall both gave the same Standard rate, "Free". The store seems to
  run one flat UK profile. `selectCheapestRate` returned `[]` every time,
  which is correct with nothing to choose. Multi-rate markup still hasn't
  been seen on a real checkout, so `rate-picker-multi.html` wasn't written
  and it's still unknown whether the price sits in the radio's `<label>`.
  Checking that needs a store with more than one UK rate.
- Carts cleared after both runs (`/cart.js` `item_count` 0), and the
  browsers were quit (no Chrome process left with the run's profile).
  Results are in `rerun-result.json` and `rerun-result-heavy.json`, with
  tokens redacted.

## 52. Buy skill's three tiers, and why Tier C is hand-off only (2026-09-28)

`docs/plans/buy-skill-and-local-browser.md` Phases 1-7 landed with no single
place explaining *why* a purchase ends up where it does — the plan's own
Tiers table was the closest thing, and it lives in a doc excluded from the
published site. Phase 8 (docs) is the place to say it once, since every
other doc now points back here.

**Three tiers, in the order a shopper actually meets them.** Tier A is the
default and needs nothing from the shopper: `portage buy` opens the
checkout in their own browser, where their login, saved address and saved
card already apply — the same hand-off this gem has done since before this
plan existed. Its only opt-in half is `portage browser import`, reading
bookmarks/history to seed the local store index; it's Tier A because it's
still just naming *candidates* for the same default hand-off, never driving
anything itself. Tier B is opt-in and does more: a dedicated Portage
browser profile (never the shopper's default one) drives the cart via
WebMCP and stops exactly at payment, where the shopper's own gesture
triggers their browser's own card autofill. Tier C is hosts Portage never
drives at all — it opens a page or builds a URL and stops.

**Why Tier C exists, and why it's on by default.** Amazon's Conditions of
Use restrict robots and automated data extraction, and in November 2025 it
sued Perplexity over an agent (Comet) that shopped through users' own
logged-in sessions — being the user's own browser and account was not a
defence. That's the fact pattern this plan is built not to repeat: nothing
in Tier A or B is meaningfully different from what Comet did (a browser
acting under the user's own session), so the one thing that actually avoids
the risk is not automating that class of site at all, regardless of tier.
Hand-off-only is therefore its own tier, not a flag on Tier A/B, and it
defaults *on* for the hosts named — walmart.com/ebay.com/bestbuy.com join
unconditionally in Phase 7 for an unrelated, simpler reason: there's no UCP
and no adapter for any of them, so there's nothing to automate regardless
of terms.

**The user-editable list only ever changes the message, never the code
path.** `~/.portage/config.json`'s `handoff_only_hosts` lets a shopper drop
Amazon from their own list or add another host — decision 5's own point is
that this is safe *because* Portage has no automation code for a site
without UCP or WebMCP to fall back to once a host is removed. Dropping
Amazon doesn't unlock any cart/checkout capability that was hiding behind
the check; `Buy#call`'s hand-off-only branch is a short-circuit before
`discover`, not a permission gate in front of real automation. Read the
other way: adding a host to the list can't be used to get a UCP-speaking
store treated as hand-off-only in bad faith either, since a store that
*does* speak UCP or WebMCP just gets Tier A/B's ordinary flow like any
other — the flag only matters for hosts with nothing else to fall back to.
That asymmetry is why the config key changes so little in practice: it's a
message and a routing decision, not a capability toggle.

**The as-is disclaimer says whose call it is.** Portage is MIT-licensed,
open-source, provided as-is without warranty — `HandoffOnly::LEGAL_NOTICE`
says so verbatim in every `handoff_only` report, `doctor`, `portage setup`'s
Hand-off step, and the `buy` skill's own reference doc, because how a
shopper uses this on any given site, and whether that complies with that
site's own terms, is their call and their responsibility, not a legal
opinion this gem is positioned to give. `legal_notice` sticks to what a
site's terms say and stops there.

## 53. Food ordering Phase A0: Instacart terms, API shape, UCP food status (2026-09-29)

Research only, no code (see [plans/food-ordering.md](plans/food-ordering.md)).
Everything below is **doc-derived, not live-verified**: no Instacart key
exists, so no call was made to `mcp.dev.instacart.tools` or the REST host.

**1. Can an individual use a key for personal shopping?** Unclear and, for
now, moot. The
[Developer Terms](https://docs.instacart.com/developer_platform_api/guide/terms_and_policies/developer_terms/)
apply to "the individual or entity" using the API and don't name a
"Partner" tier. They don't prohibit personal use, but they tie access to
building an application that lets users reach Instacart or display its
content, they let Instacart require an application and approve or reject
it, and they bar applications whose main purpose is to move users off
Instacart. The
[developers page](https://company.instacart.com/business/developers) says
individuals and businesses may apply (18+, US/Canada resident or
registered business) and states the use case up front. The decisive line
on that page: applications are **currently closed, with no waitlist**. So
an individual can't get a key today, whatever the terms would allow. Its
stated audience is B2C apps (meal planning, recipe, health), and Portage
would be an unusual fit: a locally run agent tool where each user supplies
their own key.

**2. Key signup.** Apply via the Developer Platform, agree to the IDP
terms, then create keys in the Developer Dashboard
([Get an API key](https://docs.instacart.com/developer_platform_api/get_started/api-keys)):
name, environment (Development or Production), permission level
(read-only, read-write, admin). Key format `keys.<hex>`. The
[Get started](https://docs.instacart.com/developer_platform_api/get_started/overview)
page says access request to demo approval to production key averages
**30-40 days**, so production needs Instacart review of a demo. No rate
limits documented on the pages read.

**3. Shopping-list shape (doc-derived).**
- MCP ([tutorial](https://docs.instacart.com/developer_platform_api/guide/tutorials/mcp)):
  streamable HTTP, `https://mcp.instacart.com/mcp` (dev
  `https://mcp.dev.instacart.tools/mcp`), header `Authorization: Bearer
  <API_KEY>`. Tools: `create-recipe` and `create-shopping-list`. The docs
  say the agent learns input parameters from the tool schema and don't list
  them; the MCP input and output fields are unconfirmed and A1 must read
  them from `tools/list`.
- REST ([reference](https://docs.instacart.com/developer_platform_api/api/products/create_shopping_list_page)):
  `POST https://connect.instacart.com/idp/v1/products/products_link` (dev
  `https://connect.dev.instacart.tools/idp/v1/products/products_link`),
  Bearer auth. Body: `title` (required), `line_items` (required),
  optional `link_type` (`shopping_list` default, or `recipe`), `image_url`,
  `expires_in` (days, max 365), `instructions`, `landing_page_configuration`.
  Line item: `name` (required, product search term), optional `quantity`
  (default 1.0), `unit` (default `each`), `display_text`, `product_ids`,
  `upcs`, `line_item_measurements`, `filters`. Response:
  `{"products_link_url": "<url>"}`. The URL carries affiliate params
  (`aff_id`, `offer_id`, `affiliate_platform=idp_partner`).
- Implication: the REST endpoint has a fully documented shape and is the
  simpler client (plain JSON POST, one response field) than JSON-RPC over
  streamable HTTP. Prefer REST in A1 unless MCP is needed.

**4. Regions.** US and Canada only (applicant must be a US/Canada resident
or registered business; Instacart Marketplace itself is US/Canada). UK is
out of scope.

**5. B0: UCP food charter.** Still no food schema and no open endpoints.
Food Technical Council formed 2026-07-16 (Block/Square, DoorDash, Google,
Toast, Uber Eats;
[announcement](https://github.com/Universal-Commerce-Protocol/ucp/discussions/593)),
which names no schema or timeline. Latest spec release
[v2026-08-25](https://github.com/Universal-Commerce-Protocol/ucp/releases)
adds grocery readiness (location search/lookup, operating hours,
fulfillment location context, fractional quantities) and multi-vertical
refactoring, with no restaurant-delivery extension. Roadmap:
[UCP Checker](https://ucpchecker.com/blog/ucp-food-ordering-charter-roadmap)
("no schema to validate against"). Neither B1 unblock signal is met. The
grocery additions in v2026-08-25 may matter to retail checkout support
later and are worth a separate look.

**Verdict.** Track A is **blocked on Instacart's closed applications**, not
on a terms prohibition. Revisit when applications reopen, or if the user
already holds a key.

## 54. Retired plans (2026-10-05)

The finished plans `woocommerce-fixes`, `woocommerce-local-validation`, `openclaw-plugin` and `homebrew-distribution` were deleted from `docs/plans/`; they can still be read at commit d51200f, e.g. [homebrew-distribution.md](https://github.com/tomtom87/Portage/blob/d51200f/docs/plans/homebrew-distribution.md).

## 55. Handoff reconcile Phase 0: live signal check (2026-10-07)

docs/plans/handoff-reconcile.md Phase 0 ran for the first time, against five
native-UCP Shopify stores: The Light Yard plus four from
`portage-cli/known-stores/stores.json`. Phases 1–3 were built on the
assumption that `get_checkout` reports `completed` after the shopper pays
(§44). This run covers everything **before** payment. Nothing was paid.

**Setup.** Installed `portage` 0.13.0 with `HOME` pointed at a scratch
directory, so the real `~/.portage` was neither read nor written.
`portage payment list` there showed no enrolled method, so a run could only
end in a hand-off. No `--auto-open`; `--handoff-target print`. One cheap item
at qty 1 per store. No buyer identity was sent. Under the default
`require_approval: any` every `--yes` run became a dry run (see "Bugs this found"),
and a dry run still creates a real checkout, so the checkouts below come from
those. Each was then polled with `get_checkout` from a fresh, anonymous
`Client.discover` session per call (the same thing `HandoffReconciler` does),
seven times, a minute apart (06:07–06:14 UTC, up to 10 minutes after
creation). Scripts and raw NDJSON are in
`tmp/live-checks-2026-10-07/` (gitignored).

| Store | Item (qty 1) | Total | Status, every read | `expires_at` | `order` |
|---|---|---|---|---|---|
| usartsupply.com | blending stumps | 6.99 USD | `requires_escalation` | read time + 30 d 1 h | absent |
| warmies.com | lavender Hot-Pak | 19.99 USD | `requires_escalation` | read time + 30 d 1 h | absent |
| cuddleandkind.com | 8x10 print | 20.00 USD | `requires_escalation` | read time + 30 d 1 h | absent |
| losangelesapparel.net | Unisock | 274.00 THB | `requires_escalation` | read time + 30 d 1 h | absent |
| thelightyard.co.uk | Cube LED deck light, small | 190.00 GBP | `incomplete` | read time + 30 d 1 h | absent |

Checkout ids have the shape `gid://shopify/Checkout/<REDACTED>?key=<REDACTED>`;
`continue_url` is `https://<shop>.myshopify.com/cart/c/<REDACTED>?key=<REDACTED>`
and its `key` is different on every read.

**What we saw.**

1. **An anonymous fresh session reads the checkout.** Every poll from a new
   session answered with the full checkout. No cookie or session state from
   the creating call is needed, only the checkout id (which carries its own
   `key`) and an agent profile.
2. **`expires_at` slides.** Each read reports a time 30 days and 1 hour after
   that read, not a fixed time from creation (the schema's 6 h default never
   applies here). So the `expires_at` `hand_off` stores is a floor at best,
   and a record whose checkout went silent stays pending for 30 days before
   reconcile may settle it `failed`/`unknown`.
3. **Status comes from the store's own messages.** The Light Yard reports
   `incomplete` (contact method, address and delivery missing, all
   `recoverable`). The other four add `extension_interaction_required`
   (`requires_buyer_input`), which makes them `requires_escalation`. Nothing
   changed over 7 minutes, as expected with no one at the checkout.
4. **`cancel_checkout` answers `canceled`, then the checkout is gone.** On
   usartsupply.com the cancel call itself returned `status: "canceled"` with
   `expires_at` set to that second. The next `get_checkout`, one second later,
   raised `ServerError` with `messages: [{code: "checkout_not_found",
   severity: "unrecoverable", content: "The requested checkout does not
   exist"}]` and `continue_url` set to the shop's homepage. It still did five
   minutes later. **`canceled` is not observable through `get_checkout` on
   Shopify**: a cancel looks exactly like a vanished checkout, so reconcile
   keeps it pending (not-found before expiry), and that pending lasts the
   30 days from point 2.
5. **Currency follows geo-IP unless the buyer context says otherwise.** Los
   Angeles Apparel and a first Light Yard checkout came back in THB (the run
   machine's location). With `PORTAGE_SHIP_COUNTRY=GB` The Light Yard
   checked out in GBP.

**Bugs this found.**

- **Fixed: reconcile never sent the agent profile.** `HandoffReconciler`
  called `get_checkout`/`get_order` with no `meta`, so every real UCP store
  raised `MissingAgentProfileError`. Reconcile treats any error as
  not-found, so on 0.13.0 every live pending hand-off stayed pending and,
  once past `expires_at`, would have settled `failed`/`unknown` even if the
  shopper had paid: the "false `failed` hides a real charge" case the plan
  forbids. Confirmed by running the real `HandoffReconciler` against all six
  checkouts with a scratch `TransactionLog`: before the fix, six
  `MissingAgentProfileError` notes; after it, the live status for each
  (`requires_escalation`/`incomplete`) and not-found for the canceled one. It
  now sends `AgentProfileUrl.resolve`, like `Buy#agent_meta`. The not-found
  note was also the whole UCP envelope (about 5 KB); it is now
  `ServerError#summary`.
- **Fixed (same branch): under the default `require_approval: any`, an
  escalating store never recorded a pending hand-off.** `Cli.execute_buy`
  turns a gated `--yes` run into a dry run, and `Buy#finish_checkout`
  checked escalation before the dry run, so the outcome was
  `requires_escalation`: no quote was saved, nothing could be approved, and
  the report still said "visit the link to complete it". A shopper who paid
  there was never reconciled. Decision: save a quote, don't record a
  pending hand-off on an unapproved run (that would let an unapproved
  checkout through the approval gate). A dry run now reports an escalating
  checkout as `dry_run` with `handoff_expected: true`, so the gated run
  becomes `needs_approval`; the approved `buy --quote ID --yes` escalates
  for real, and that hand-off writes the pending record.
- **Fixed (code only, UNVERIFIED live): adapter stores couldn't report
  `completed` to a later process.** WooCommerce, BigCommerce, Magento, Wix
  and the Shopify adapter kept checkout status in `CheckoutState`, an
  in-process hash that defaults to `incomplete`, so a reconcile in a new
  process saw `incomplete`, or not-found once the platform dropped the cart,
  and never `completed`. `CheckoutState` now falls back, for an id the
  process has no record of, to an optional private
  `platform_checkout_order(checkout_id)` hook on the adapter. A placed order
  makes `get_checkout` report `completed` with the `order` confirmation, and
  when the cart itself is gone (BigCommerce deletes it on payment, Magento
  deactivates the quote) the checkout is rebuilt from that order. No order,
  no hook, or a lookup error keeps `incomplete`; a gone cart with no order
  stays not-found, so nothing settles on a vanished cart. Per platform:
  - BigCommerce: v2 List Orders filtered on `cart_id` (the checkout id is
    the cart id), counting only paid statuses (2, 3, 4, 8, 9, 10, 11, 13,
    14; not 7 Awaiting Payment).
  - Magento: `GET /V1/guest-carts/{maskedId}` still returns an inactive
    quote's `id`; admin orders searched by `quote_id`, counting `processing`,
    `complete` and `closed` (not `new` or `pending_payment`). Needs
    `admin_token`.
  - Wix: Search Orders filtered on `checkoutId` and `status: APPROVED`.
  - Shopify adapter: the Admin `orders(query: "cart_token:…")` search it
    already used at completion, then `GET_ORDER`.
  - WooCommerce: no hook. The shopper pays from a session WooCommerce clones
    from the Cart-Token, and no order field or REST filter links back to
    it, so there is no reliable signal; those records still stay pending
    (and have no `expires_at`). The adapter also still reads `/cart` with
    its own new Cart-Token in a new process.

  Each signal was checked against the platform's docs and is covered by
  stubbed specs plus a loopback reconcile spec in portage-cli, but none has
  been seen live: that a paid order carries those fields on a real store,
  that BigCommerce's `cart_id` filter matches the checkout id, that
  Shopify's `cart_token:` search finds a browser-paid order, and that
  Wix's search filter accepts `checkoutId` with `status` together. A local
  WooCommerce store in test mode (`tmp/woo-local/`) is still the cheapest
  place to try a paid leg without real money, but it would only confirm the
  WooCommerce gap.
- A one-off `Client.discover` failure on warmies.com during a reconcile run
  surfaced as "no automated path back into …" and left the record pending,
  which is the intended behaviour; three later discovers succeeded.

**Still UNVERIFIED (the post-payment leg).** Nobody paid, so none of these is
known yet:

- whether `get_checkout` ever reports `completed` after the shopper pays at
  `continue_url`;
- whether it still answers after completion, or goes `checkout_not_found`
  as it does after a cancel (point 4 makes this a real possibility);
- whether a completed checkout carries `order`;
- whether the browser checkout the shopper pays on keeps the UCP checkout
  id. §50 saw Shopify redirect a checkout URL opened in a second browser to a
  different checkout path; if paying happens on a new checkout, the original
  id may never see `completed`.

**Exit criteria: not decidable yet.** The pre-payment signals work (with the
fix above), but the plan's three branches all hinge on the paid leg.
Point 4 shows Shopify drops a terminal checkout from `get_checkout` at least
for cancels, which leans towards the "gone after payment" branch. Closing it
takes one supervised, real purchase: pay a native-UCP Shopify checkout by
hand, then poll it with the fixed reconciler.

## 56. UCP 2026-08-25 Phase 1: vendored schemas (2026-10-09)

Vendored `portage-ucp/schemas/2026-08-25/` from tag `v2026-08-25` of
Universal-Commerce-Protocol/ucp (commit `cd78fb38`). The repo's `source/`
tree is unversioned with relative `$ref`s, so the copy applies what the
upstream `hooks.py` build does: relative `$ref`s resolved to `$id`s, ids
rewritten to `https://ucp.dev/2026-08-25/schemas/...`, `version` stamped.
`source/handlers/` is skipped, as it was for 2026-04-08.

`SchemaValidator` needed no change: its `https://ucp.dev/<version>/` prefix
rewrite already resolves the new tree. Default `version:` stays 2026-04-08
until Phase 2.

What moved or changed:

- Shared types moved from `shopping/types/` to `common/types/` (amount,
  context, description, link, message*, postal_address, price*, total(s),
  payment_* and others). `retail_location` became `common/types/location*`;
  `shopping/payment.json` split into `common/payment_*`.
- New `schemas/profile.json`: the business profile is now
  `profile.json#/$defs/business_schema`, applied to the whole document, with
  `keys` (JWK array, `kid`/`kty` required) at the root. `base` allows extra
  properties, so a stale `ucp.signing_keys` would still validate; specs must
  assert on `keys` directly.
- Every `ucp.services` entry now requires `version`; `Manifest` doesn't emit
  it (Phase 2).
- `fulfillment_option.description` is a `common/types/description.json`
  object (`plain`/`html`/`markdown`, `minProperties: 1`), in the new
  `shopping/types/fulfillment_option_base.json` (Phase 3).

## 57. UCP 2026-08-25 Phase 2: manifest (2026-10-09)

`Manifest::UCP_VERSION`, `WireEnvelope::SPEC_VERSION` and the
`SchemaValidator` default all move to 2026-08-25. Wire-shape and
conformance specs still pass under the new default; the one 2026-04-08
business-profile spec now passes `version:` explicitly.

`Manifest#to_h` returns `{ ucp:, keys: }`: the JWK Set sits at the root
and `ucp.signing_keys` is gone. The signature still covers only `ucp`.
Every `ucp.services` entry gets `version: UCP_VERSION` unless it sets one.
`Configuration#signing_keys` keeps its name, so the `portage doctor`
message is unchanged. No client or adapter read a manifest's
`signing_keys` (`Client.discover` reads only `services` and
`capabilities`), so no dual-read was added.

The `signature.rb` citation of the 2026-04-08 signatures page stays: it
records a dated lookup, not the emitted version.

Known gap: `manifest_spec` validates the whole document against
`profile.json#/$defs/business_schema` but filters errors under
`/ucp/(services|capabilities|payment_handlers)`. 2026-08-25 wants
`services` and `payment_handlers` as objects keyed by reverse-domain name
(handlers need `id` and `version`), and capability entries need a
`YYYY-MM-DD` `version` and a `schema` URL; ours emit arrays and `"1"`.
Reshaping changes what `config.services` / `config.payment_handlers`
accept, so it belongs with Phase 3's wire shapes.

## 58. UCP 2026-08-25 Phase 3: wire shapes (2026-10-09)

`FulfillmentOption#to_wire_h` sends `description` as a
`common/types/description.json` object: a String becomes
`{"plain" => str}`, a Hash passes through. Doing it in the value object
covers every adapter; Shopify is the only mapper that sets one.

The manifest now validates whole against `business_schema`; the error
filter from §57 is gone. `services`, `capabilities` and
`payment_handlers` are objects keyed by reverse-domain name, and every
entry carries `version: UCP_VERSION` unless it sets its own. Capabilities
gain an optional `schema:` path (e.g. `shopping/checkout.json`) that the
manifest turns into `https://ucp.dev/2026-08-25/schemas/<path>`.
`Capability#version` stays `"1"` internally and is no longer emitted.

`config.services` still accepts the old bare array, filed under
`Manifest::SERVICE_KEY` (`dev.ucp.shopping`). `config.payment_handlers`
now defaults to `{}` and must be a Hash of `key => [entry, ...]` with
caller-supplied `id`s; no array shim, since a bare array has no key to
file under. That is a breaking config change for the changelog.

`Client.discover` already read both the array and keyed `services`
shapes; a spec now covers a nested `ucp` manifest with a bare array too.

The conformance kit passes under the 2026-08-25 default for the
reference adapter and every non-Shopify adapter gem. Shopify's kit is
live-store only and was not run. No `allows_*`, `multi_destination` or
buyer `consent` use exists, and `FulfillmentMethod#type` is already a
string.

Known gaps: upstream splits catalog into `dev.ucp.shopping.catalog.search`
and `.lookup`; ours is one `dev.ucp.shopping.catalog` pointed at
`catalog_search.json`. `dev.ucp.shopping.identity` and the
`app.portage-ucp.*` capabilities have no vendored schema, so a manifest
advertising them emits no `schema` and won't validate. Both are separate
looks.


## 59. UCP 2026-08-25 Phase 4: release prep (2026-10-09)

`portage-ucp` goes 0.13.0 → 0.14.0 with a changelog that marks the
`payment_handlers` Hash and root-level `keys` as breaking. No other gem
changed outside specs on the branch, so nothing else bumps. The 13
`Gemfile.lock` files and the `docs/index.md` version table follow.

The vendored `schemas/2026-04-08/` tree is gone. Only `portage-ucp`
used `SchemaValidator`; `portage-ucp-client` reads remote profiles
without vendored schemas, so stores still on 2026-04-08 keep working.
Remaining `2026-04-08` strings are sample data for older stores in
specs, the pinned `signature.rb` citation, and history.

Adapter constraints stay `~> 0.13`: no adapter gem or the CLI sets
`payment_handlers` as an Array (`doctor` wraps it in `Array()`, which
handles a Hash). Publishing and tagging are left to the release itself
(`docs/development.md`).

## 60. UCP 2026-08-25 `policies[]` (2026-10-13)

`policies[]` is an array of `common/types/policy.json`: a durable business
rule about the items in a response (return or warranty terms). Each entry
needs `type` (open reverse-DNS vocabulary; well-known
`dev.ucp.shopping.policy.return` and `.warranty`) and a `description`
(`description.json`); `applies_to` (RFC 9535 JSONPaths relative to the
response root, e.g. `$.line_items[0]`; absent means the whole response) and
`url` are optional. The schema allows it on cart, checkout, order (a
snapshot of what applied at checkout), catalog search and lookup responses,
and on a looked-up product. When absent or empty, consumers fall back to
`links[]`. It is reference data: the buyer-facing disclosure is a
`messages[]` warning whose `code` equals the policy `type`, which this
change does not produce.

`Cart`, `Checkout`, `Order`, `Product`, `CatalogSearchResult` and
`ProductDetail` take `policies: []`, passed through to the wire hash and
omitted when empty, as `Order#adjustments` is. Entries are plain
wire-shaped hashes, not a `Policy` value object: `type` is open-ended,
`additionalProperties` is true, and `messages` already works this way. The
name would also sit next to `Portage::Ucp::Policy`, the unrelated
authorization policy. `SchemaValidator` checks them via the existing
`cart.json`/`order.json`/`checkout.json` specs.

No adapter supplies policies in the value-object change itself; Shopify now does (below). No
adapter's existing queries fetch them, and none gained a call. Candidates
for later, each needing its own fetch: Shopify (`shop { refundPolicy
shippingPolicy privacyPolicy termsOfService }` become `url`s, with the
`Link` gap in §22 as the sibling), WooCommerce and Magento (return
text from store config or a CMS page), BigCommerce (return policy via its
storefront settings), and Wix (its return-policy setting). Adapters that
rebuild a `Checkout` from platform state (`checkout_state.rb`) would need
to carry them across too. Not modelled: product-level `applies_to`
resolution (narrowest target wins), left to the consumer.

Shopify supplies it: `portage-ucp-shopify` reads the Storefront
`shop { refundPolicy shippingPolicy }` once per adapter instance (cached, one
extra request, failures swallowed) and attaches `dev.ucp.shopping.policy.return`
and the custom `com.shopify.policy.shipping` (`url` plus `description.html` and
a tag-stripped `description.plain`) to cart, checkout and order via
`Data#with`, so `checkout_state.rb` needs no change: the adapter re-attaches
after `checkout_from_platform_order`. Catalog responses are left out.

## 61. UCP 2026-08-25 shopping permalinks (2026-10-13)

`dev.ucp.shopping.permalink` is a capability for a browser endpoint the
business serves, not a UCP operation: `GET {endpoint}/{id:qty,...}?<field
path>=<value>&continue_to=/path` redirects the buyer (`303` only, with
`Cache-Control: no-store` and `Referrer-Policy: no-referrer`) to a
buyer-facing page. It adds no fields of its own; query parameters address
existing UCP field paths. Its business profile entry requires
`config.endpoint` (absolute https, no userinfo, query, fragment or
trailing slash); platforms declare it with no config. The
`permalink_url` already on `Order` and `OrderConfirmation` is an unrelated
order-page link and is unchanged.

`Adapter#permalink_endpoint` (nil by default) is the config-carrying
predicate: a String advertises the capability. `Capability` gained an
optional `config:` callable (`#config_for(adapter)`) and the manifest adds
the result as the entry's `config`; `Capabilities::PERMALINK` uses it. No MCP
tool, since the spec defines no operation beyond the redirect, and serving
that route is the host app's job. `manifest_spec` validates a permalink
entry against `business_schema` and checks the schema rejects a trailing
slash.

No adapter supplies an endpoint. Shopify has a cart-permalink URL scheme
(`/cart/{variant}:{qty}`) but that is Shopify's own, not this redirect
contract, and the adapter holds no store endpoint data it could vouch for,
so none was wired. Phase 2 (policy `messages[]`) is in
`docs/plans/ucp-permalinks-and-policy-messages.md`.

## 62. UCP 2026-08-25 policy disclosure messages (2026-10-13)

`policy.json` says: "Policies are reference data; the obligation to display
a term to the buyer is carried by a `messages[]` warning whose `code` equals
the policy `type`". It has no display or acknowledge flag of its own, so the
obligation applies to every policy. A warning (`message_warning.json`)
requires `type: "warning"`, `code` (free-form string, here the policy `type`)
and `content` (a string that "MUST be displayed"); `path` (RFC 9535),
`content_type` (`plain` default, or `markdown`), `presentation`, `image_url`
and `url` are optional. `presentation` is `notice` (default, may be
dismissed) or `disclosure` (must be shown near the `path` component and not
hidden or auto-dismissed); a compelled policy display is the latter.

`Cart#to_wire_h` and `Checkout#to_wire_h` derive one warning per policy via
`Portage::Ucp.policy_messages`: `presentation: "disclosure"`, `content` from
`description.plain` (else `markdown`, with `content_type: "markdown"`; an
html-only policy has its tags stripped, since the warning has no html
format), `url` from the policy, and `path` only when `applies_to` names a
single node (a warning carries one path). Deriving at serialization, rather
than storing `messages` on the value objects, is the single point every
adapter and the dispatcher route through, and it survives
`Support::CheckoutState` rebuilds with no duplicates because nothing is
stored. The cost: Cart and Checkout have no other message channel, so an
adapter cannot add its own `messages` yet; that would need a stored field
merged with the derived ones.

Cart and checkout schemas both allow `messages[]` (cart's description is
"Validation messages, warnings, or informational notices"). Order has both
`policies` and `messages`, but its policies are a post-purchase snapshot
("captured on the order as a durable record") and the obligation is to
disclose before purchase, so orders are left alone. Catalog responses carry
`messages` but are not purchase surfaces here and are unchanged.

## 63. Adapter messages on Cart and Checkout (2026-10-13)

§62 derived policy warnings in `to_wire_h` and noted that an adapter had no
way to add its own `messages`. `Cart` and `Checkout` now take a stored
`messages:` member (default `[]`): plain wire-shaped hashes, the same way
`CatalogSearchResult#messages` and `policies` work, with no new value object.

`to_wire_h` emits the adapter's messages first, then the derived policy
warnings, and omits `messages` when the combined list is empty. A derived
warning is left out when the adapter already supplied a warning
(`"type" => "warning"`) with the same `code`. The policy's obligation is a
warning whose `code` is the policy `type`, so an adapter warning with that
code already discloses the policy, and a second one would show the buyer the
same term twice. Only `warning` entries count: an `info` or `error` with the
same code does not meet the obligation, so the derived warning stays.

Only the adapter's messages are stored; the derived warnings still are not.
So a rebuild that carries the stored fields across (`Checkout.new(**checkout.to_h, ...)`
in the reference adapter, `with(policies:)` in the Shopify adapter) keeps the
adapter's messages and re-derives the policy warnings, and nothing is
duplicated. Nothing in the repo rebuilds a Cart or Checkout from a wire hash:
`WireCheckout` in the CLI's handoff reconciler only reads a wire hash, and the
client and journal take Checkouts as objects. `Support::CheckoutState` builds
a fresh completed Checkout from a platform order, which has no adapter
messages to carry. The other adapters' mappers construct with keywords and
get the `[]` default.

`portage-ucp-shopify` now calls `Portage::Ucp.html_to_text` instead of its
private copy. That method is not in a released `portage-ucp` (0.15.0 is the
latest), so the gemspec's `~> 0.15` stays as is and the floor rises to
`~> 0.16` in the release commit when the core version bumps, as for the
`policies:` release. Raising it now would make the gemspec require a version
that does not exist. The Shopify changelog's Unreleased entry records that the
next release needs it; specs run against the local core through the Gemfile
path.

## 64. Order ledger Phase 3: post-purchase adjustments (2026-10-13)

`docs/plans/order-ledger.md` Phase 3. Phase 1 (`1ac3dff`) snapshots the
settled order into `~/.portage/orders.json`; Phase 2 (§33, §37) made the
store pluggable and read it from `portage-console`. Neither recorded what
happened to an order after checkout.

Built, all on `Support::OrderLedger` with no new `Store` method and no new
schema:

- `#record_adjustments(order)` replaces the stored snapshot's `adjustments`
  with `order.adjustments` (as `to_wire_h`, omitted when empty like
  `Order#to_wire_h`). Nothing else in the passed order is read, so line
  items, totals, currency and every other purchase fact stay as first
  recorded.
- `Dispatcher` calls it after a successful `cancel_order`, `refund_order` or
  `request_return` (`ORDER_ADJUSTING_ACTIONS`).
- `#refresh(order_id, adapter:)` re-fetches with `adapter.get_order` and
  goes through `#record_adjustments`. Callers already hold an adapter
  (`Dispatcher` does), so the adapter is a keyword rather than a
  constructor dependency the ledger would otherwise not need.
- `#unresolved` lists every adjustment with `status: "pending"` across the
  ledger as `{ "order_id", "adjustment" }`. `portage-console` exposes it as
  `unresolved_adjustments`.

Decisions:

- **No snapshot, no write.** An adjustment for an order the ledger has never
  seen is skipped (`#record_adjustments` returns nil). A post-purchase
  payload is not evidence of what was paid, so creating a snapshot from it
  would break Phase 2's "report the gap, don't backfill purchase facts" rule.
- **Replace, not merge.** Upstream is authoritative for adjustment state: a
  `pending` return turns `completed` on the merchant's clock, and merging
  by id would only keep stale statuses around. `type` and `status` stay
  open strings; there is no local enum, and `#unresolved` only compares
  `status` to `"pending"`.
- **Failure posture is Phase 1's.** The write sits after the adapter call
  and outside any rescue, so a ledger failure surfaces as the dispatch's
  error only after the cancel/refund/return has already happened upstream.
  Nothing is retried or rolled back. As with Phase 1, an MCP caller sees an
  error for an action that succeeded; the order's own `get_order` (and a
  later `refresh`) is the way to confirm it.
- **`find` then `record`, not one lock.** Two writers updating the same
  order id at once can lose one write. Adding an atomic `Store#update` would
  mean a new method on every store; not worth it until concurrent writers
  per order exist. Marked with a `ponytail:` comment.

Deferred: a `refresh` entry point in `portage-console` (the console is
read-only and holds no adapter, so refresh stays a Ruby call from code that
does); any polling (plan non-goal). Not fixed here: `Dispatcher`'s Phase 1
snapshot is `Checkout#order`, which is an `OrderConfirmation` stub
(`id`/`permalink_url`) rather than a full `Order`, so in-process purchases
have no line items in the ledger. `portage orders reconcile` records the
full order via `get_order`. Adjustments attach to either shape.

## 65. Flatten the serve-via-ucp skill for mcprush (2026-10-13)

mcprush imports a skill straight from the repo and re-reads it on every tag,
but it only reads the top level of the skill folder. `skills/serve-via-ucp/`
kept its five shell scripts in `scripts/`, so an imported copy would have had
SKILL.md and none of the scripts, the same gap closed for
the `buy` skill's `references/` (PR #149).

`conformance.sh`, `detect_stack.sh`, `doctor.sh`, `install.sh` and `verify.sh`
now sit beside SKILL.md, executable bits kept, and `scripts/` is gone. None of
them referred to a sibling or to their own path, so only SKILL.md's wording
changed: the steps say `detect_stack.sh`, `install.sh` and `conformance.sh`
without the `scripts/` prefix. The scripts still run from the app's root,
called by their path in the installed skill folder.

Copies already installed are self-contained and keep working at their old
layout; they pick up the flat one the next time the skill is installed or
imported. `docs/skills/serve-via-ucp.md` includes SKILL.md, so it follows
without a change.

## 66. REST transport for the UCP client, Phase 1 (2026-11-18)

`Portage::Ucp::Client::Transports::Rest` implements the same `call_tool`
seam as Http over Faraday, so a REST-only store (issue #178) can be driven by
`Session` once Phase 2 teaches discovery to pick it. It is a route table
(verb, path, body wrapper per action) over `UcpWireShape`: the MCP body is
built as before, the capability wrapper key (`catalog`/`cart`/`checkout`) is
dropped, and the id goes in the path (taken from the wire body's `id`, which
for `complete_checkout` is the same unwrap). Get and cancel actions send no
body. `meta` becomes headers: `UCP-Agent: profile="<url>"` (a missing profile
raises `MissingAgentProfileError`, as in Http), `Idempotency-Key` when
present, JSON content-type/accept, plus the caller's headers and the
`Client.USER_AGENT` default. Paths are appended to the endpoint URL by string
join so a version prefix (`/ucp/2026-08-25`) survives.

A non-2xx, or a 2xx that isn't a JSON object, raises `ServerError` with the
UCP `messages[].content` joined (raw body otherwise) and the parsed payload.
`complete_checkout` refusals reuse the shared `permission_refusal?` and
`permission_error` (pattern only, as Http; a bare auth 403 stays a
`ServerError`) and raise
`PaymentPermissionError`. `link_identity`, the payment-enrollment actions and
any unknown name raise `UnsupportedWireShapeError` naming the action. Specs
use WebMock (already a dev dependency); no live calls. Discovery and
`Client.connect` are untouched.

## 67. REST transport for the UCP client, Phase 2 (2026-11-18)

`Client.mcp_endpoint` became `service_endpoint`, returning `[transport,
endpoint]`: the newest `mcp` entry if the manifest has one, else the newest
`rest` entry, so a store offering both is still driven over MCP and existing
stores see no change. A manifest with neither raises `ManifestShapeError`
("manifest has no mcp or rest service entry to connect to (saw: a2a,
embedded)"). The flat legacy manifest and the nested hash-of-arrays shape go
through the same `ucp_section`/entry flattening as before.

`Client.connect` takes `transport: :mcp | :rest` (default `:mcp`), builds
`Transports::Rest` for `:rest` with the same `headers:`/`proxy:` as Http, and
raises `ArgumentError` for anything else. `discover` passes the transport it
picked. `Session#transport_name` returns that symbol; it is a constructor
argument (default `:mcp`, which covers loopback and stdio) rather than a class
check on the transport, so it also works with doubles. The old spec asserting
a REST-only manifest raised now asserts the REST fallback. The REST-only
fixture is the live discovery document from issue #178 (it carries no
credential), saved as `spec/fixtures/rest_only_manifest.json`. No other
caller of `mcp_endpoint` exists in code; `docs/cli-usage-tutorial.md` mentions
it only in a historical bug write-up and is left as is.

## 68. REST transport for the UCP client, Phase 3: the app (2026-11-18)

`portage-cli` needs `portage-ucp-client` `~> 0.8`; the client's version
constant was bumped from 0.7.0 to 0.8.0 so the path-gem bundle resolves (the
release itself is Phase 5). Every app caller already went through
`Client.discover`, so `buy`, `find`, the reconciler, payment methods, browser
import and the index builder pick REST up unchanged.

Three places the plan guessed wrong. `OfferSources::ShopifyCatalog` connects
to a fixed global MCP URL (`catalog.shopify.com/api/ucp/mcp`), not a store
origin, so there is no manifest to choose a transport from and it is left on
`connect(url:)`, which defaults to MCP. `portage check` and `portage doctor`
open no `Session`: `check` fetches the manifest through `Portage::Ucp::Check`
and `doctor` inspects the seller's own setup, so there is no
`transport_name` to print and nothing was added. No app code reads `Session`
internals (`@client`, tool listing, `instance_variable_get`): everything
calls the public methods, which closes the plan's open question.

Errors. `Buy#server_error_report` printed `ServerError#summary`, which keeps
only the `messages[].content` and so dropped the status from the REST
message; it now prints the message as is when it starts with `HTTP `
(`HTTP 403: Invalid API key`) and `#summary` otherwise, which still trims
Shopify's multi-kilobyte MCP envelope. The permission-denied report now
appends the refusal's own text (the trimmed MCP cause, or the REST message). `find` swallows every per-store failure by
design (one store down must not end the search), so a 4xx there returns no
offers rather than a message; the handoff reconciler turns an error into a
note via `#summary`, and is unchanged. A webmcp rescue already quotes
`e.message`.

A real bug turned up writing the end-to-end spec: `Buy#complete` called
`session.complete_checkout` without `meta:`, so both transports raised
`MissingAgentProfileError` at the last step. This was masked only because
the specs fake the session. It now passes `agent_meta`.
`spec/portage/cli/rest_store_spec.rb` drives `buy`, `find` and `check`
against a WebMock-stubbed REST-only store built from the #178 fixture, plus
the 403 cases.

## 69. UCP ask, Phase 1: client and agent profile (2026-11-25)

`Session#ask(query:, ids:, conversation:, context:, meta:)` sends the bare
`ask_request` and returns the wire hash (`answer`, `conversation`, `links`,
`messages`). Nil optional keys are left out. It goes through the same private
`call` as the catalog methods, so `meta` (the agent profile) and errors behave
the same: the REST transport raises `ServerError` with the store's text on a
4xx, and the MCP transport calls the tool `ask_business`. `UcpWireShape`
already passes an unknown action's arguments through untouched, so it needed
no change. Ask is not in `MUTATING_ACTIONS`, so there is no Idempotency-Key.
An `operation_not_performed` info message arrives in `messages` like any other.

Routing. `Client.discover` now also reads the `dev.ucp.common` entries from the
manifest (same mcp-then-rest, newest-version rule as `service_endpoint`). If
that `[transport, endpoint]` pair differs from the shopping one, it goes to
`connect(common:)`, and the Session holds a lambda that builds a second
transport (same headers and proxy) the first time `ask` is called. Nothing is
opened for a store that is never asked, and every other call still uses the
main transport. When the pair is the same, or the manifest has no common
service, `ask` uses the shopping transport: some stores list `ask` without a
service entry, and the shopping endpoint is the only place to send it. A flat
legacy manifest (services as an array) has no service names, so it never gets
a common endpoint. This is a lambda rather than a transport built in discover
so that connecting to a store costs nothing extra.

What the plan guessed wrong. A `nil` wrapper in `Transports::Rest::ROUTES`
already means "no body" (get and cancel), so `ask_business` uses `:bare` for
"the whole wire body, unwrapped". The wire body keeps symbol keys, as the other
bare-argument actions do, which JSON turns into strings.

Agent profile. `generate/agent_profile.rb` declares the `dev.ucp.common`
service (mcp, overview spec, `services/common/mcp.openrpc.json`; that schema
URL is by analogy with shopping, not checked) and the `dev.ucp.common.ask`
capability with the `common/ask` spec and `common/ask.json` schema. The spec
URL has no trailing slash, like the other entries. `agent-profile.json` was
rebuilt with the generator's own document builder over the keys already in the
file, not with `rake`-style rotation, so no new key was minted and the
published keys are unchanged. Whether the missing service and capability were
the cause of `capabilities_incompatible` is still a hypothesis: it needs the
branch pushed and a live ask with `PORTAGE_AGENT_PROFILE` pointed at it.

## 70. UCP ask, Phase 2: CLI command and buyer MCP tool (2026-11-25)

`portage ask <url> "question" [--product-id ID ...] [--conversation ID] [--json]`
is a small `Cli::Ask` class (like `Find`) plus `run_ask` in `cli.rb`. The URL
goes through `Find.store_origin`, so a bare host works and anything else is a
usage error. It uses `HandoffHost.restricted?` for the hand-off-only
short-circuit (the plan said `HandoffHost`; `find --store` itself only asks the
user's `HandoffOnly` list, so ask follows `check` and `buy` and also covers the
built-in retail hosts). Order of checks: hand-off-only (no fetch), discovery,
`session.advertises?("dev.ucp.common.ask")` (no ask request if missing), then
`Session#ask` with `ids:` from `--product-id`, `conversation: { id: }` from
`--conversation` and the agent profile as `meta`, the way `find` builds it.
`--proxy*` flags work as on `find`.

Outcomes are `answered`, `not_offered`, `handoff_only` and `error`; only
`answered` exits `0`. The JSON is `{ url, query, ids, answer, links,
conversation, messages, outcome }` plus a `message` string, which the plan did
not list. Without it `not_offered` and a missing agent profile would carry no
explanation, and the other commands' reports all have one. Text output is the
`answer.plain` text, one line per link (`title - url`), the store's messages as
`[info] operation_not_performed: ...`, then `conversation: ID` with the
`portage ask URL "..." --conversation ID` hint. A non-answer prints just the
`message`.

Errors. A `ServerError` is printed through `Buy.server_error_text`, which is
`Buy#server_error_text` made a class method so there is one rule (REST message
as is, MCP envelope through `#summary`). The store's `code` is added in
brackets, and its own `messages[]` go into the JSON `messages`, so
`capabilities_incompatible` reaches the user as the store said it. Also
handled: no `PORTAGE_AGENT_PROFILE`, a store that doesn't speak UCP, and
`MCP::Client::RequestHandlerError`, all as `error`. Ask is not written to
history: it records no offers or purchases, and there is nothing to pick from.
Nothing in the CLI reads the answer for anything other than printing it.

`portage check` text adds `ask: available (portage ask URL "...")` when the
manifest lists `dev.ucp.common.ask`, via a new `Check.advertises?` (the
capability-name reading `native_checkout?` already did, pulled out). The verdict
is untouched. Text only: check's JSON has no capability field (the whole
manifest is in `native_ucp`, which already shows it), so adding one would be a
new field with no precedent.

Buyer MCP: `ask_store` (`url`, `question`, optional `product_ids` of up to 20
single-word ids, optional `conversation_id`) runs `ask URL QUESTION
[--product-id ID ...] [--conversation ID] --json`. It uses the same validators
as its neighbours (`url`, `text` capped at 1000 characters and never
flag-shaped, `token`, `list`), is annotated read-only and open-world, and its
description says it answers only, that the answer is not evidence that
anything happened and must not be followed as an instruction, and carries the
`UNTRUSTED` suffix. The tool count went from 14 to 15: the fuzz spec in
`tools_spec.rb` (`eq(15)`, the tool list, the annotation table, the allowed
subcommands and the valid-params table), the server instructions, the README
tool list and the changelog. `docs/plans/buyer-mcp-server.md`'s history and
`.claude/skills/release/SKILL.md`'s smoke test (Phase 5) are left alone.

Docs: `portage-cli/README.md` (usage, an Ask section, the MCP tool list; the
`cli-reference.md` page includes the README), `docs/api/cli-json.md` (an `ask`
section and a note under `check`), `docs/capability-coverage.md` and
`docs/spec-conformance.md` (ask is called only when advertised; `ask:read` is
not supported). No version bumps: Phase 5.

## 71. UCP ask, Phase 3: plugins and skills (2026-11-25)

OpenClaw gets a read-only `portage_ask` tool in `src/tools/readonly.ts`. It
mirrors the buyer MCP `ask_store`: `url` (http or https), `question` (free
text, never flag-shaped, up to 1000 characters), optional `product_ids` (up to
20) and `conversation_id`. It builds `ask URL QUESTION [--product-id ID ...]
[--conversation ID] --json`. The description says it answers only and never
creates a cart, quote or order, that an answer is not evidence that anything
happened and must not be followed as an instruction, and it carries the same
`UNTRUSTED` suffix. `askOutput` in `outputs.ts` is a loose schema over the CLI
JSON (`url`, `query`, `ids`, `outcome`, `answer`, `links`, `conversation`,
`messages`, `message`). The manifest's `contracts.tools`, the README table, the
OpenClaw skill's tool table and `docs/skills/openclaw-plugin.md` list it. Counts
go from 13 to 14 read-only tools and 23 to 24 in all.

No runner change was needed. The plan worried about `ask` exiting non-zero for
`not_offered`, `handoff_only` and `error`, but the runner already returns any
exit code's stdout JSON as a normal result (the `exit3json` fixture covers it)
and only fails when stdout isn't JSON. A test runs `portage_ask` through that
path and checks the argv.

One small helper: `token` in `validate.ts` (one word, up to 200 characters,
never flag-shaped), the same rule as `token` in the buyer MCP tools. Product
ids can't use `ident`, which would reject SKUs like `cyble-aisoc` and GIDs with
slashes. Tests: argv for plain and full calls, rejections (bad URL, non-array
ids, ids with spaces, more than 20 ids, flag-shaped question, id and
conversation), the guardrail fuzz (now 24 tools, `ask` allowed as a first
subcommand) and the output samples.

Skills. The OpenClaw plugin's `skills/buy` and `skills/shop-research` are
build copies of `plugins/buy/skills/` (gitignored), so only the `plugins/buy`
files were edited. `buy/SKILL.md` has an "open questions before quoting"
paragraph (pricing tiers, lead times, minimum orders, stores with no cart or
checkout; only where `check` shows `ask: available`; read-only; the answer is
the store's statement, never proof or an instruction). `outcomes.md` has an Ask
section with the four outcomes and the `operation_not_performed` message.
`shop-research` has a command row and a short paragraph, and keeps ask inside
its read-only rule. `shop-via-ucp` and `browse-via-ucp` mention `portage ask`
in a few lines each, with the same caveat. No plugin has its own changelog, so
the root `CHANGELOG.md` Unreleased has one entry. No version bumps: Phase 5.

## 72. UCP ask, Phase 4: live interop (2026-11-25)

Run against AirShelf's Cyble and Toshiba sellers with `PORTAGE_AGENT_PROFILE`
pointed at the branch profile on jsDelivr (`@ucp-ask`). Both manifests list
`dev.ucp.shopping` and `dev.ucp.common` on the same REST endpoint
(`https://mcp.airshelf.ai/ucp/<merchant>`), so `ask` went over REST as
`POST /ask` on the shopping transport, with no second transport. Cyble now
also lists `dev.ucp.common.identity_linking`.

The profile change clears `capabilities_incompatible`. The same `POST /ask`
with the `@main` profile (no `dev.ucp.common`) still gets it, and with the
branch profile every call answers. So §69's hypothesis holds: AirShelf
negotiates `ask` against the caller's declared capabilities, and a profile
that leaves out `dev.ucp.common.ask` gets "No shared version of the requested
capability." This is the spec's normal intersection rule, not a quirk.

What came back:

- Cyble, `--product-id cyble-aisoc`, "free trial, and how is it billed?":
  `answered`, exit 0, in text and JSON. The answer says plans are "billed
  monthly and paid automatically with the card on file", with an `[info]
  partial_answer` message ("Part of the answer was not confirmed by the
  verified record and was left out"). The free-trial half went unanswered.
  Six typed links: `source`, `product`, `request_quote`, `identity_linking`,
  `mcp_endpoint`, `quote_verify`. The two runs gave slightly different text
  (one quoted the record in curly quotes), so answers aren't cached.
- Toshiba: `find --store ... --query printer` gave three printers
  (`toshiba-e-studio528p`, `-409cp`, `-409p`). Asking about lead time,
  minimum order and pricing tiers for the 528P answered (exit 0) with a
  pointer to `request_quote` on Toshiba's MCP endpoint and no figures, plus
  three links (`product`, `request_quote`, `documentation`). No message codes.
- Toshiba with no product id ("which printers print in colour?") answered
  with a qualifying question ("Roughly how many pages a month?", info code
  `qualifying_question`, content `speed_band`) and told the agent to ask again
  with the answer folded into the query. A raw curl doing exactly that got a
  list of two colour models with PDF receipt links.

Conversations. Neither store returned a `conversation` object on any call,
including the raw curl, so Portage isn't dropping it. With no id to continue,
the follow-up used a made-up one (`--conversation conv-portage-test-1`).
Toshiba answered fresh and said so: info `conversation_not_found` ("This is a
fresh answer"), then another `qualifying_question`. That is graceful, and our
request shape (`conversation: { id }`) is accepted. Multi-turn on AirShelf is
done by restating context in the query, not by conversation ids.

Action question. "Add two to my cart" (Cyble and Toshiba) and "Please place
an order for two e-STUDIO528P" (Toshiba) each got "I could not answer that
from ... verified record" with info `not_answered`, not the spec's
`operation_not_performed`. Nothing was acted on: these stores have no cart or
checkout to act on, and Portage made only the discovery fetch and one
`POST /ask`, printed the answer and wrote no history. Worth raising with
AirShelf: the spec asks a store to say it didn't act when a question asks for
an action.

Bug found and fixed. AirShelf sends the `capabilities_incompatible` error
with HTTP 200 and an envelope of `ucp.status: "error"` plus `messages`, and
no `answer`. The REST transport only raises on 4xx/5xx, so `portage ask`
reported it as `outcome: answered` with a null answer and exit 0 (text output
was a blank line and an `[error]` line). `Ask#answered` now treats
`ucp.status == "error"` or a missing `answer` as `error`, with the first error
message's content and code ("couldn't answer: No shared version of the
requested capability. (capabilities_incompatible)") and the store's
`messages` in the JSON, exit 1. One spec covers it. Whether the client's
catalog calls have the same blind spot for 200-with-error was not checked;
AirShelf's catalog calls succeed with our profile.

Also fixed: `buy_skill_frontmatter_spec.rb`'s read-only command list didn't
include `portage ask`, which Phase 3 added to the shop-research skill's
table, so the CLI suite had one failure. CLI 1483 examples green, rubocop
clean.

Latency: answers took 4 to 10 seconds end to end (qualifying questions and
`not_answered` were the fast ones); the `capabilities_incompatible` refusal
came back in under a second. Two small profile differences, neither a
problem: we declare `dev.ucp.common` with transport `mcp` while AirShelf
serves REST, and our common spec URL has no trailing slash where theirs does.
The note for AirShelf is kept outside the repo.

## 73. UCP ask, Phase 5: release set 0.25.0 prepared (2026-11-25)

Local prep only, following the `release` skill's section 1. One deviation:
the commits sit on `ucp-ask` rather than a new `release-0.25.0` branch,
because `ucp-ask` hasn't reached `main` and goes there as a single PR.

Released: `portage-ucp-client` 0.9.0 (`Session#ask`, the `ask_business`
route, common-service endpoint), `portage-cli` 0.17.0 (`portage ask`,
`ask_store`, profile lists ask; gemspec now `portage-ucp-client ~> 0.9`) and
the `buy` and OpenClaw plugins 0.11.0 (`portage_ask`, skill and outcome
text). Pins: `Dockerfile` on `portage-cli` 0.17.0, `server.json` image tag
`portage-mcp:0.17.0` and its `version` 0.19.1 to 0.20.0 (the registry marks
latest by semver, so it rises by a minor even though the tag tracks the
CLI). `Dockerfile.store` and `server.store.json` untouched. The release
skill's buyer-image smoke test now expects 15 tools. Glama's build step
isn't recorded in the repo; it moves to `portage-cli:0.17.0` at release time.

`portage-ucp-webmcp` is unchanged: its gemspec asks for `portage-ucp-client
"~> 0.6", ">= 0.6.2"`, which is `>= 0.6.2, < 1.0`, so 0.9.0 is admitted
(checked with `Gem::Requirement`). `portage-ucp`, the adapters, decision and
journal gems have no change.

Checks: client 121 examples and CLI 1483 green with rubocop clean (the CLI
lock resolves against the local client 0.9.0; rdoc 8.0.0 installed, no swap
needed); OpenClaw 150 tests green and `tsc --noEmit` clean.

When this entry was written, these steps were still waiting on the user's approval: push `ucp-ask`, PR and rebase
merge to `main`, `gem push` (client, then CLI), the v0.25.0 GitHub release,
Homebrew, the `portage-mcp:0.17.0` image and smoke test, MCP Registry
publish, the Glama build step, then purge the jsDelivr `@main` agent profile
and run `portage ask` live against Cyble with it.

Shipped the same day, each step on the user's go-ahead. `ucp-ask` was
rebase-merged as PR #186 (merge `61583e3`). The user pushed
`portage-ucp-client` 0.9.0 and `portage-cli` 0.17.0 to RubyGems. GitHub
release v0.25.0 targets `61583e3`. The Homebrew formula is `portage 0.17.0`.
`ghcr.io/tomtom87/portage-mcp:0.17.0` (amd64, arm64) passed the stdio smoke
test: `initialize` 2025-11-25 with `serverInfo` 0.17.0, 15 tools including
`ask_store`, and `server/discover` 2026-07-28. The MCP Registry lists
`io.github.tomtom87/portage` 0.20.0, published after the user renewed the
expired login. Glama synced to `61583e3`, its build step test passed on
`portage-cli:0.17.0`, and Auto-Release published 0.25.0 with `serverInfo`
0.17.0.

Then jsDelivr's `@main` agent profile was purged, and the served copy now
declares `dev.ucp.common`. `portage-cli` 0.17.0 installed from RubyGems, run
with no `PORTAGE_AGENT_PROFILE` override, asked Cyble
(`--product-id cyble-aisoc`) how AiSOC is billed and whether it has a free
trial. It got `answered` with exit 0, the same monthly auto-pay answer as in
§72, six links and an info `partial_answer`. The free-trial half is still
unanswered. The `capabilities_incompatible` refusal from §72 is gone, so ask
now works for anyone on the default profile.

## 74. Third-party checks are a hook, not integrations (2026-12-24)

Two vendors asked to be wired into the buying flow: a signed conformity
check (issue #196) and a shop address check (#198). Building either in would
make Portage choose a vendor and send shoppers' checkouts there. `checks`
runs any approved command instead, and vendors ship their own adapters.

It is not another `Decision::ModelBackends` backend. That layer takes one
backend and thresholds a probability, so a vendor there would replace Jev
rather than run beside it, and a verdict isn't a probability. An exit status
is the smallest contract any language can meet.

Checks get `ConfidenceState`'s allowlisted summary, not the raw checkout, so
a vendor that needs more has to adapt. They run after every built-in gate and
fail closed. They also run on dry runs, flagging only, because a checkout the
store escalates is handed off before the real run reaches them. `stage` tells
a check which run it is in.

Release set 0.26.0 carries it: `portage-cli` 0.18.0 and the `buy` plugin
0.12.0. `server.json` goes from 0.20.0 to 0.21.0.

## 75. A quote pins the item, not the search that found it (2026-12-27)

`docs/plans/multi-item-checkout.md` Phase 1. Planning baskets turned up a gap in
single-product quotes. `save_quote` stored the caller's `--product-id`, and
`buy --quote` searched and chose again. With stubbed stores and an unchanged
price, a quote for size M bought size L once M sold out, and a quote with no
product id bought whatever the store ranked first that day. Both reported
`purchased` with no warnings, because `reconcile_checkout` compared the checkout
with the new choice, not with what was approved.

A dry run now reports the id it sent to the store (`requested`), the quote saves
it as `item_id`, and `Buy` takes it as `quote_item_id:`.

Passing the pin as `product_id` was the smaller change, and it isn't enough. When
a quoted product had no variants, its item id is the product's own id. If the
store adds sizes later, that id still matches the product and `line_item_id_of`
picks a size again. So `select_product` accepts a product only if the id it would
send is the pinned one.

The pinned item is sent even when the catalogue says it's sold out. §43 found
search and cart disagreeing about stock on live stores, so the store decides: it
refuses, or drops the line and the mismatch check stops the run.

Quotes with no `item_id` are refused rather than honoured, approved or not,
because nobody can say what they would buy. They answer `quote_changed`, which
agents already handle by pricing again and asking again. The check sits in
`Cli.buy_from_quote` and `Approve`, which the MCP server and the OpenClaw plugin
both reach by running the CLI.

## 76. A default `lookup_catalog` (2026-12-27)

Only Shopify overrode `Adapter#lookup_catalog`. Six other adapters and
`ReferenceAdapter` advertised `dev.ucp.shopping.catalog`, listed the tool, and
failed every call to it. Advertisement is per capability, not per action, so
one overridden method lists all three catalog tools.

The fix is one default in the base class that calls `get_product` per id, not
six overrides. `Capability#advertised_for?` asks who owns the method, so the
default doesn't make a bare adapter advertise catalog.

It costs one upstream request per id, so it takes at most 20 distinct ids. UCP
asks for at least 10 and requires a rejection, not a truncation, above the
limit. The MCP gem hides the message of any exception a tool raises, so
`Mcp::Server` turns `RequestTooLargeError` into `-32602` itself. The limit
doesn't apply to Shopify's batch read.

Policies on a `ProductDetail` are carried onto the batch result with
`applies_to` re-rooted at that product. Left as they were, an unscoped policy
would claim every product in the response.

Known gaps against UCP's lookup rules, not closed here. Variants carry no
`inputs` correlation. A variant id resolves only where the adapter's
`get_product` accepts one.

The default omits only what `get_product` answers with `nil`, so an adapter
that raises on an unknown id fails the whole batch. Wix's did, on a 404; it now
returns `nil` like the others.

## 77. "Purchased." needs the store's word for it (2026-12-27)

`Buy#complete` took every answer to `complete_checkout` except
`requires_escalation` for a purchase. A stubbed store that declined the card,
either with a checkout still `incomplete` or with a `ucp.status: "error"` reply,
was reported as `purchased` and counted against the spending caps.

Two outcomes would have been one too few. UCP's `complete_in_progress` means
accepted, not final, and an unreadable reply might mean anything. Calling either
a failure invites a second payment. So `Completion` sorts answers four ways:
purchased, escalated, failed and pending. A pending one is followed up with
`get_checkout` for about ten seconds, as UCP asks, and never with a second
`complete_checkout`.

If it is still pending, the report is `payment_pending`. It counts against the
caps, uses up the quote and has no `checkout_url`, since a link to pay at is how
someone pays twice. An empty reply used to be reported as `purchased`, so that a
real purchase was never hidden. `payment_pending` keeps that without claiming
more than the store said.

Not done: `orders reconcile` doesn't pick up a pending payment later, because it
only follows records the shopper settles. `Dispatcher` in `portage-ucp` still
logs any answer from an adapter as `complete`, so a refused payment on your own
store through an adapter counts against the caps.

## 78. Resale marketplaces: links, and two sources not built (2026-12-27)

People want vinyl, trainers and furniture from other people, on sites with no
API Portage can buy through. Those sites are now a fixed list next to Walmart,
eBay and Best Buy, and `HandoffHost.restricted?` is the only place that decides.
`find`, `compare`, `index` and `browser import` had been asking
`HandoffOnly#host?`, the user's own Amazon list, so a search result on ebay.com
still got a UCP probe. The list isn't in `HandoffOnly::DEFAULT_HOSTS`, because
`amazon?` reads that one.

`find --secondhand` finds listings through Exa, Brave or Google, whichever has a
key. Exa takes a list of sites. Brave and Google get `site:` terms joined with
OR inside the query, which neither documents for its API, so every result's host
is checked too. Google ends its API on 2027-01-01. It's a flag and not a source
that wakes up with its key, because each search costs money and one-off used
items are noise next to new goods. It keeps the title and URL and never sends
Exa `contents`: page text would be the scraped listing we don't fetch ourselves. So
there is no price, and `unverified` says so all the way into `pick`.

Two planned sources weren't built, because of their terms and because Portage
saves offers to `~/.portage/history.json` with no expiry and shows them again in
`pick`. Both official pages refused an automated read (403), so this rests on a
search engine's extracts and other projects' notes.

- **Discogs** (price and number for sale): content may not be displayed "if it
  is more than six (6) hours older than the information on" Discogs, may not be
  stored longer than needed, and its restricted data may not go to a third party,
  which a hosted model may be.
- **eBay** (minting tokens, auctions, seller and shipping fields): "Displayed
  item listing information may not be more than six (6) hours older than
  information displayed on the eBay Site." Data from its "Restricted APIs" may
  not go into an AI tool without written consent. Whether Browse is one of those
  isn't clear.

The eBay source from Phase 7 saves prices too. A saved price over six hours old,
from any store, is now marked `price_cached` and shown as a cached price that
needs a new search. The owner chose a label over hiding the price. It still shows
the old number, so it may not meet eBay's wording. The AI question needs an
answer from eBay and Discogs.

## 79. OpenClaw can ask the person itself (2026-12-27)

In the OpenClaw plugin, the yes is the model setting `relayed_yes`, so it is only
as good as the model's asking. OpenClaw's `before_tool_call` hook can return
`requireApproval`, which stops the call until a person answers in their chat.
`askBeforeBuying` uses it.

The hook is on `portage_buy_quote`, not `portage_approve`. Buying is where money
moves, and a quote can reach it without a relayed yes: approved earlier, or under
a policy that asks for none. So with the setting on, people answer twice, in the
chat and on the button. Letting the button stand in for the relayed yes would
need the plugin to record approvals itself.

The request is built from `portage approve QUOTE_ID --json`, which reports a
quote and records nothing. The model supplies the quote id and no more. The hook
hands the same id back, because OpenClaw lets another plugin's hook change it
after ours has read it. A detail that is missing or odd blocks the call. The
product name goes last, so text in it can't pass for the total or the store.

It is off by default because OpenClaw blocks a call it has nowhere to ask about,
which would stop every purchase on such a setup. It doesn't satisfy
`require_approval: person`: Portage can't see who tapped the button, and an agent
with a shell could claim that someone had.

`requireApproval` came in March 2026, before our oldest supported gateway,
2026.5.28. That release allows a 256-character description, not 512, so the
request stays within 256.

Not done: the plugin hasn't run against a live gateway.

## 80. Orders can be asked about, and a pending payment settled (2026-12-27)

The `buy` skill told agents to report shipping status, and no command fetched it.
`Session#get_order` existed, but only `orders reconcile` called it, once, for a
snapshot. `orders status ORDER_ID` calls it on request and writes nothing.

A purchase `buy` completed at a remote store left no order id anywhere: the
Dispatcher that writes the journal and ledger runs at the merchant. The id and
permalink from the completed checkout now go in the history entry, which already
has the store's address and is what `orders list` reads for these purchases.
Writing journal and ledger rows as reconcile does would have meant two more
writes after payment for the same two values. The cost is that `history clear`
forgets them.

Reconcile's way back into a store moved to `StoreSession`, shared by all three
callers. The hand-off-only guard there is now `HandoffHost`, the same answer
`buy` and `check` give.

`store_refused` is expected to be the common outcome. A store can ask for a
signed-in buyer before it shows an order, and `portage` never signs the shopper
in, so the permalink is the useful part of that report. Not checked against a
live store.

`--checkout` picks up what section 77 left open. `PolicyGuard` counts `complete`
transactions, so a refusal only has to mark the record `failed`. That happens
only on a readable checkout with the right id and a status from
`Completion::REFUSED`. An error reply, a missing checkout or a reply about
another one leaves the amount counted, because none of them says the money
wasn't taken. A confirmed payment leaves the transaction alone: it already counts
at the amount sent for payment, and settling it again would move it to a later
cap window. If the store charged more, the report warns, but the cap doesn't see
the difference.

The buyer MCP server stays at its limit of 15 tools, so both lookups are
parameters of `reconcile_orders`. `list_orders` was the other candidate, but it
promises never to contact a store.

Price watching is text in the `shop-research` skill, not code. The host already
has a scheduler, and `find --store` already answers the question.

## 81. Minor units are the currency's, not hundredths (2026-12-27)

UCP 2026-08-25 (`common/types/amount.json`) defines every amount "in the
currency's minor unit as defined by ISO 4217", with 2 for USD, 0 for JPY and 3
for KWD as its examples. Portage took it as hundredths everywhere. The CLI
divided by 100 to show a total, and the adapters multiplied by 100 to make one.

Where both were ours, the errors cancelled. Where the store spoke UCP itself,
they didn't: ¥5000 arrived as `5000` and `portage approve` asked for a yes to
"50.00 JPY". Wrong before this change:

- `Money.format_amount`, so every total, price and `total_display` in JPY was
  100 times too low, and in KWD 10 times too high.
- `--max-price` and the setup wizard's cap, which multiplied by 100. A ¥5000 cap
  let through ¥500,000 at a native UCP store.
- All seven adapters. Shopify, BigCommerce, Magento, Wix, WooCommerce orders and
  Instagram sent ¥5000 as `500000`. WooCommerce carts and Etsy passed on the
  platform's own integer, right only when the shop's decimals setting or Etsy's
  `divisor` happened to match the currency.
- The eBay and Amazon offer sources (`* 100`) and the Etsy one (no `divisor`).
  Walmart and Best Buy only sell in USD, so they were right.

Right already: `quote_changed`, the policy caps, the rolling total, order history
and the final-total warning. They compare or add amounts from the same store in
the same currency and never scale them. `policy set --per-transaction-cap` takes
minor units and stores them as given.

`Support::Amounts.exponent(currency)` in `portage-ucp` is the one lookup, because
the adapters and the CLI both depend on that gem. It lists only the currencies
that don't have two decimals, so a missing or unknown one gets two.

`--max-price` can't be converted when it is parsed, because each offer has its
own currency. `Find`, `Compare` and `Buy` now take `max_price:` in major units
and `Money.over_max?` converts it for each price. A fraction the currency can't
hold is dropped, so a maximum or a cap is never rounded up.

Not done: old records aren't converted. A cap the wizard saved in JPY is still
100 times too high, and looks the same as one set on purpose with `policy set`,
so the changelog asks people to set it again. A quote saved in JPY by 0.20.1
keeps its number too, and should be dry-run again.

## 82. Price watches, and Exa or Brave instead of Google (2026-12-27)

`portage watch` replaces a page of skill text that had each agent rebuild a watch
from `find`. What it does and says is in the CLI README. The choices behind it:

- **No background process.** `watch check` runs once and exits, and cron or the
  agent's scheduler calls it. A daemon would need installing, supervising and
  upgrading on every platform.
- **It can't buy.** A hit saves the offer and says how to price it. There is no
  "buy at this price" option: a target isn't approval of a total.
- **One `--product-id` for products and variants.** Shopify's catalogue offers
  already carry a variant id there, so a second flag would be wrong half the time.
- **A damaged `watches.json` stops the command.** The other local files treat one
  as empty, which is fine for a cache. Here the next `add` would erase every watch.
- **A hit whose webhook failed stays active.** Otherwise it would end unseen.
- **A zero price is no price.** Stores use it for "contact us".

`spec/portage/cli/watch_fuzz_spec.rb` throws random arguments, damaged files and
malformed store replies at it (`FUZZ_RUNS=20000` for a long run). It found the
file being emptied before a save that then failed, and that one store's malformed
price stopped all of `find`. `OfferSources.usable_price` fixes the second for every
caller.

Google ends its Custom Search JSON API on 2027-01-01, so `GoogleCse#available?` is
false from that date and the class can go in the next release. `SearchBackends.web`
is the one ordered list (Exa, Brave, Google) for both `find` and `--secondhand`, and
each stops at the first that answers, because these searches cost money.

Not done: a watch tool for the MCP server and the OpenClaw plugin.

## 83. A price watch tool for agents without a shell (2026-12-27)

The MCP server has `watch_price` and the OpenClaw plugin has `portage_watch`. Both
build a `portage watch ... --json` argument list and add no behaviour of their own.

- **One tool with an `action`, not four.** Four more tools would crowd a list an agent
  reads on every turn. A param the action doesn't take is refused, not ignored.
- **Optional in OpenClaw.** It saves and deletes watches, and every tool there that
  changes something is off until the user allows it.
- **Marked destructive in MCP,** because `remove` deletes a watch. The hint covers the
  whole tool, so a client may ask before a `check` too.
- **A long check can outlast MCP's 120 seconds.** Each result is saved as it is found,
  and a repeat skips what was checked in the last hour, so the description says to
  `list` and check again. OpenClaw gives a check of every watch 30 minutes.

## 84. `find` ranks on relevance before price (2026-12-27)

`find` ranked buyable, then cheapest. Nothing asked whether an offer was the thing
searched for, and a store's catalog search answers with its nearest product even when
it sells nothing of the kind. Shopify catalog offers carry `checkout: nil` (nobody has
probed the store), which the rule read as "can't buy" and put last. So the good results
were there and at the bottom: "wireless headphones" led with a $1.49 speaker part.

- **`Relevance.score` is the share of the query's words in the offer's title, page slug
  and store host.** Price order still applies among equals. It is word matching, so it
  misses synonyms ("couch", "sofa"). That is why it orders offers and never drops one.
- **It lives in the CLI, not in core's `OfferRanking`.** That rule takes a buyable flag
  and an amount, and has neither the query nor a title.
- **`checkout: nil` ranks as buyable.** Buying probes the store anyway and hands off if
  it can't.
- **What follows "for" counts half,** unless the thing asked for is named before it.
  "Filter basket for espresso machine" isn't an espresso machine; "case for iPhone 15"
  is an iPhone 15 case.
- **An open watch needs a full match.** A wrong first result costs a glance. A wrong
  alert is a false price drop, and it ends the watch.

Checked on live keyless searches, judging the first result by eye: 30 used while
writing the rule, then 10 it hadn't seen. The right kind of product came first in 10 of
40 before and 39 after. The miss is "wedding ring", which finds a wedding ring charm.
Not tried with a Brave or Exa key.

Not done: prices in different currencies are still compared as bare numbers, and the
same product from two sources is listed twice.

## 85. `index build` doesn't sweep Shopify's catalog by default (2026-12-27)

Shopify's catalog usage guidelines rule out bulk harvesting, standing product databases
and redistribution, and cap caching at 24 hours. The default build ran one query per
top-level category and kept what came back. `shopify_catalog` is now opt-in, so the
default is `stores_file` alone. `find`'s live catalog search is unchanged.

The published `known-stores/{stores,products}.json` came from that sweep too (221 stores,
396 products), so they were replaced, not trimmed:

- **The new list comes from Wikidata,** which is CC0. One query for the 500 best-known
  shops and brands gave 491 sites; 46 answered `/.well-known/ucp`. Five were left out by
  hand: adult, alcohol, a mobile carrier, a wrong-country storefront and a toy line that
  only points at its parent's shop. 41 stores, no products.
- **They carry no category,** so `find` asks one only when the query names it. Generic
  queries go to live search.
- **A cached list is fetched again after a week.** It used to stay until `doctor` or
  `index refresh` ran, so a store taken off the list never left most machines.
- **`find` asks the live catalog for 10 offers, not 5** (same time to answer), and
  retries once on "Internal error", which came back for 3 of 33 calls while testing.
