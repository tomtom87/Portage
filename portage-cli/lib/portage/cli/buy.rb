require "net/http"
require "uri"
require "json"
require "portage/ucp"
require "portage/ucp/client"
require "portage/ucp/journal"
require_relative "secure_url"
require_relative "agent_profile_url"
require_relative "payment_methods"
require_relative "setting"
require_relative "decisions"
require_relative "confidence_check"
require_relative "confidence_state"
require_relative "checks"
require_relative "checkout_handoff"
require_relative "money"
require_relative "final_total"
require_relative "completion"
require_relative "notifier"
require_relative "handoff_only"
require_relative "handoff_host"
require_relative "offer_sources"
require_relative "handoff_target"
require_relative "handoff_agents"
require_relative "user_agent"
require_relative "homepage_fetch"
require_relative "permissive_authenticator"
require_relative "handoff_reconciler"
require_relative "handoff_spend_mode"
require_relative "webmcp"
require_relative "webmcp_checkout_mode"
require_relative "webmcp_mappings"
require_relative "webmcp_mapping_confirm"
require_relative "webmcp_autofill_mode"
require_relative "webmcp_autofill_fields"
require_relative "webmcp_autofill_confirm"

module Portage
  module Cli
    # `portage buy <url>` — the single entrypoint for "get this thing bought",
    # regardless of whether the target store speaks native UCP, only offers a
    # catalog, or doesn't speak UCP at all but happens to run a platform we
    # have an adapter (and this process's own credentials) for.
    #
    # Never tries to buy as an anonymous shopper via scraping/session-hijacking
    # (ToS violation, explicitly ruled out), and never falls back to an
    # adapter unless this process already has that platform's own env vars
    # set — i.e. it's your own store, or one you're integrated with, never a
    # stranger's. See docs/design-log.md for the reasoning behind it.
    class Buy
      CART_CAP = "dev.ucp.shopping.cart".freeze
      CHECKOUT_CAP = "dev.ucp.shopping.checkout".freeze
      REDIRECT_LIMIT = 5

      # @param product_id [String, nil] buy exactly this product instead of
      #   whatever the catalog search happens to rank first — how `portage
      #   find` hands a picked offer over without the ranking being guessed
      #   twice.
      # @param auto_open [Boolean, nil] per-invocation override for whether a
      #   dead-end checkout_url auto-opens in the shopper's browser — nil
      #   (the default) defers to PORTAGE_AUTO_OPEN_CHECKOUT / config.json
      #   (see CheckoutHandoff).
      # @param notify_webhook [String, nil] per-invocation override for the
      #   webhook URL a dead-end checkout_url is POSTed to — nil (the
      #   default) defers to PORTAGE_NOTIFY_WEBHOOK_URL / config.json (see
      #   Notifier).
      # @param handoff_target [HandoffTarget, nil] docs/plans/
      #   buy-skill-and-local-browser.md Phase 5 — which of default/print/
      #   profile/agent:<name> a hand-off dispatches to. nil (the default)
      #   builds one from PORTAGE_HANDOFF_TARGET/config.json with no
      #   per-invocation override — `Cli.run_buy` builds and validates one
      #   from `--handoff-target` up front instead, the same posture as
      #   `confidence_check:`.
      # @param confidence_check [ConfidenceCheck, nil] the opt-in confidence
      #   gate in front of an unattended completion. nil (the default) builds
      #   one from PORTAGE_DECISION_BACKEND / PORTAGE_MIN_CONFIDENCE, which is
      #   a no-op when no backend is named.
      # @param transaction_log [Portage::Ucp::Support::TransactionLog, nil]
      #   where a remote purchase is recorded, and what the spend policy's
      #   rolling cap and velocity limit count. nil (the default) is the
      #   real ~/.portage/transactions.json, the file Dispatcher writes for
      #   own-store purchases.
      # @param max_price [Integer, nil] the most one unit may cost, in minor
      #   units (same as Find's). A product priced above it is never picked,
      #   even with a --product-id; one with no price to go on still is, as
      #   in Find, and the checkout's own total then meets the spend policy.
      # @param webmcp_bridge [#list_tools, #execute_tool, nil] docs/plans/
      #   handoff-reconcile.md Phase 4 — a `portage-ucp-webmcp` outbound
      #   Bridge (already pointed at a navigated page) an embedding caller
      #   already holds. nil (the default) skips WebMCP entirely — zero
      #   behavior change from before this parameter existed. Given one,
      #   attempted after native-UCP discovery finds nothing at this URL
      #   and before a platform-adapter fallback (see #webmcp_flow).
      #   docs/plans/buy-skill-and-local-browser.md Phase 6: `portage buy`
      #   from the shell now builds one itself — a
      #   Portage::Cli::BrowserProfile::Bridge onto the Portage browser
      #   profile — whenever `--handoff-target profile` resolves and that
      #   profile is running (`Cli.profile_webmcp_bridge`); any other
      #   target still leaves this nil, the CLI's original "no browser of
      #   its own" posture.
      # @param webmcp_mappings [Portage::Cli::WebmcpMappings, nil] Phase 2's
      #   confirmed-mapping store (docs/plans/webmcp-universal-outbound.md).
      #   nil (the default) builds the real `~/.portage/webmcp_mappings.json`
      #   -backed one lazily, only if #webmcp_matched_session ever runs —
      #   injectable so specs don't touch it.
      # @param webmcp_mapping_confirm [Portage::Cli::WebmcpMappingConfirm, nil]
      #   Phase 2's confirm-before-mutate gate. nil (the default) builds one
      #   from whether stdin is a real TTY and `json:` is off — injectable so
      #   a spec can simulate an interactive "y" without a real terminal.
      # @param json [Boolean] whether this run is `--json` — Phase 2's
      #   mapping confirmation prompt never fires under it (same posture as
      #   "no TTY"), since a caller reading structured stdout has nowhere to
      #   put an interactive prompt.
      # @param autofill [Boolean, nil] docs/plans/webmcp-universal-outbound.md
      #   Phase 3 — `--autofill`'s value: true when the flag was passed, nil
      #   (the default) otherwise. Only ever turns WebmcpAutofillMode on;
      #   `PORTAGE_WEBMCP_AUTOFILL=approve`/config.json still work with this
      #   left nil. Approving the mode is still only half of Phase 3's
      #   opt-in — see #webmcp_autofill_confirm.
      # @param webmcp_autofill_confirm [Portage::Cli::WebmcpAutofillConfirm, nil]
      #   Phase 3's per-run "fill exactly these fields?" prompt. nil (the
      #   default) builds one from the same interactive? posture as Phase
      #   2's webmcp_mapping_confirm; injectable so a spec can simulate an
      #   interactive "y" without a real terminal.
      # @param quote_total [Integer, nil] minor units — set by `buy --quote`:
      #   the total the person was quoted. Every path that would charge or
      #   hand off the real checkout first checks its total against this
      #   (with `quote_currency:`) and reports `quote_changed` instead if it
      #   is higher, in another currency, or missing. See #finish_checkout.
      # @param quote_store [String, nil] the approved quote's store, and
      # @param quote_title [String, nil] its title — set by `buy --quote`
      #   alongside quote_total:. Only the confidence check reads them: they
      #   go into its `approved_quote` (see #confidence_quote).
      # @param quote_id [String, nil] the approved quote's id. Sent only to
      #   the shopper's own Checks, never to the confidence check's backend.
      # @param quote_item_id [String, nil] set by `buy --quote`: the exact
      #   item id the dry run asked the store for. It replaces product_id:,
      #   and the run buys that item or reports `no_match`, never another
      #   size or product. See #requested?.
      # rubocop:disable Metrics/ParameterLists, Metrics/MethodLength, Metrics/AbcSize -- all keywords; one per flag, plus
      # injectable collaborators, each assigned to its own ivar
      def initialize(url:, query:, qty: 1, payment_token: nil, yes: false, dry_run: false, product_id: nil,
                     auto_open: nil, notify_webhook: nil, handoff_target: nil, confidence_check: nil,
                     transaction_log: nil, max_price: nil, webmcp_bridge: nil, webmcp_mappings: nil,
                     webmcp_mapping_confirm: nil, autofill: nil, webmcp_autofill_confirm: nil, json: false,
                     quote_total: nil, quote_currency: nil, quote_store: nil, quote_title: nil,
                     quote_id: nil, quote_item_id: nil)
        # rubocop:enable Metrics/ParameterLists, Metrics/MethodLength, Metrics/AbcSize
        @uri = SecureUrl.parse(url)
        @query = query
        @qty = qty
        @payment_token = payment_token
        @yes = yes
        @dry_run = dry_run
        @product_id = quote_item_id || product_id
        @auto_open = auto_open
        @notify_webhook = notify_webhook
        @handoff_target = handoff_target
        @confidence_check = confidence_check
        @transaction_log = transaction_log
        @max_price = max_price
        @webmcp_mappings = webmcp_mappings
        @webmcp_mapping_confirm = webmcp_mapping_confirm
        @autofill = autofill
        @webmcp_autofill_confirm = webmcp_autofill_confirm
        @json = json
        @quote_total = quote_total
        @quote_currency = quote_currency
        @quote_store = quote_store
        @quote_title = quote_title
        @quote_id = quote_id
        @quote_item_id = quote_item_id
        @webmcp_bridge = webmcp_bridge
        @decisions = {}
      end

      class UntrustedConnection < StandardError; end
      private_constant :UntrustedConnection

      # Link `type`s that are never the checkout — see #checkout_url_of.
      POLICY_LINK_TYPES = /policy|policies|terms|contact|privacy|legal|imprint/i

      def call
        handoff_only? ? handoff_only_report : buy_from_store
      rescue UntrustedConnection
        untrusted_connection_report
      rescue Portage::Ucp::Client::InsecureEndpointError
        untrusted_connection_report(insecure_endpoint: true)
      end

      # A REST refusal's message is already the store's own text led by its HTTP
      # status; an MCP refusal's is the whole envelope, so #summary. Shared with
      # Ask, so every command prints a store's refusal the same way.
      def self.server_error_text(error)
        error.message.start_with?("HTTP ") ? error.message : error.summary
      end

      private

      def buy_from_store
        session = discover(@uri)
        return native_flow(session) if session

        body, headers = fetch_homepage(@uri)

        linked = manifest_link(body)
        if linked
          session = discover(linked)
          return native_flow(session) if session
        end

        webmcp_result = webmcp_flow
        return webmcp_result if webmcp_result

        platform = Portage::Ucp::Resolver.detect_platform(body, headers)
        adapter_flow(platform) || dead_end
      end

      # --- Step 0: hand-off-only hosts (Tier C) ---

      # Checked before anything else in #call so a hand-off-only host never
      # sees a single request from this process — no UCP probe, no
      # homepage fetch, no cart (docs/plans/buy-skill-and-local-browser.md
      # Phase 5, decision 5). Amazon by default; ~/.portage/config.json's
      # "handoff_only_hosts" is the user's own list (see HandoffOnly).
      def handoff_only?
        @handoff_only ||= HandoffOnly.new
        HandoffHost.restricted?(@uri.host, handoff_only: @handoff_only)
      end

      def etsy_buyer_host? = HandoffHost.etsy_buyer_host?(@uri.host)

      # No checkout was ever built — there's nothing to browse or complete,
      # just a link and why. `checkout_url` is built, never fetched: the
      # product page/cart-add URL when a product id is known (Amazon's own
      # URL shape only — that's the only pattern this phase knows), or the
      # retailer's own search URL for the query, or (a user-added host with
      # no known pattern) the origin's homepage.
      def handoff_only_report
        url = handoff_only_checkout_url
        handoff = @dry_run ? nil : dispatch_handoff_only(url)
        build_report(source: "handoff_only", outcome: "handoff_only", browse: false, checkout: false,
                     checkout_url: url, legal_notice: HandoffOnly::LEGAL_NOTICE, handoff: handoff,
                     message: "#{@uri.host} restricts automated purchasing agents — Portage opens the page " \
                              "and you buy.")
      end

      def dispatch_handoff_only(url)
        payload = handoff_notify_payload({}, url, reason: "handoff_only", source: "handoff_only",
                                                  message: "Hand-off-only retailer — no automated checkout " \
                                                           "was attempted.", warnings: [], over_cap: false)
        finalize_handoff(url, dispatch_to_target(url, payload), notified: false, notify_error: nil)
      end

      def handoff_only_checkout_url
        return amazon_checkout_url if HandoffOnly.amazon?(@uri.host)
        return @uri.to_s if OfferSources.retail_handoff_host?(@uri.host) || etsy_buyer_host?

        origin_homepage
      end

      def amazon_checkout_url
        return amazon_cart_add_url if @product_id
        return amazon_search_url unless @query.to_s.strip.empty?

        origin_homepage
      end

      def amazon_search_url
        "#{origin}/s?k=#{URI.encode_www_form_component(@query.to_s)}"
      end

      def amazon_cart_add_url
        "#{origin}/gp/aws/cart/add.html?ASIN.1=#{URI.encode_www_form_component(@product_id.to_s)}&Quantity.1=#{@qty}"
      end

      def origin_homepage = "#{origin}/"

      def origin = "#{@uri.scheme}://#{@uri.host}"

      # --- Step 1: native UCP manifest ---

      def discover(url)
        Portage::Ucp::Client.discover(url.to_s, headers: UserAgent.headers)
      rescue Portage::Ucp::Client::ManifestShapeError => e
        # The store *is* running UCP — this client just couldn't parse its
        # manifest. Distinct from a genuine 404/unreachable host below:
        # falling through silently there would hide a bug in this gem behind
        # the same "no automated path" message a store with no UCP support
        # gets, so this warns instead.
        warn "portage: #{url} serves a UCP manifest this client couldn't parse (#{e.message})"
        nil
      rescue Portage::Ucp::Client::InsecureEndpointError
        raise
      rescue Portage::Ucp::Client::DiscoveryError => e
        raise UntrustedConnection if bad_certificate?(e)

        warn "portage: #{e.message}" if e.is_a?(Portage::Ucp::Client::EndpointError)
        nil
      end

      # The HTTP libraries wrap the OpenSSL error, some of them twice.
      def bad_certificate?(error)
        error && (error.message.include?("certificate verify failed") || bad_certificate?(error.cause))
      end

      # Whoever answered couldn't prove it's the store, which is what a
      # poisoned DNS record or a hostile Wi-Fi network looks like from here.
      # So no hand-off either: a browser would be sent to the same server.
      def untrusted_connection_report(insecure_endpoint: false)
        why = if insecure_endpoint
                "#{@uri.host} takes checkouts over plain http, which anyone on the network could read or answer. " \
                  "Nothing was paid. Buy from another store."
              else
                "The server answering for #{@uri.host} couldn't prove it is #{@uri.host} (its https certificate " \
                  "failed). Nothing was paid. The store's certificate may have lapsed, but on public Wi-Fi it can " \
                  "mean someone is redirecting you. Don't click past a browser warning; try again on a network " \
                  "you trust."
              end
        build_report(source: "none", outcome: "untrusted_connection", browse: false, checkout: false, message: why)
      end

      def native_flow(session)
        if session.advertises?(CART_CAP) && session.advertises?(CHECKOUT_CAP)
          full_buy(session, source: "native_ucp")
        else
          catalog_only(session)
        end
      rescue Portage::Ucp::Client::MissingAgentProfileError, Portage::Ucp::Client::UnsupportedWireShapeError,
             Portage::Ucp::Client::ServerError, MCP::Client::RequestHandlerError, Faraday::SSLError => e
        raise UntrustedConnection if bad_certificate?(e)

        native_flow_error_report(e)
      end

      def native_flow_error_report(error)
        case error
        when Portage::Ucp::Client::MissingAgentProfileError
          build_report(source: "native_ucp", outcome: "agent_profile_missing", browse: false, checkout: false,
                       message: "Set PORTAGE_AGENT_PROFILE to a URL that describes this agent — " \
                                "#{@uri} verifies it before answering any UCP call.")
        when Portage::Ucp::Client::UnsupportedWireShapeError
          build_report(source: "native_ucp", outcome: "unsupported_wire_shape", browse: true, checkout: false,
                       message: "Can't complete checkout on #{@uri} yet: #{error.message}")
        when Portage::Ucp::Client::ServerError
          server_error_report(error)
        else
          # MCP::Client::RequestHandlerError doesn't retain the server's JSON
          # error body on this path, so this can't quote the server's own
          # explanation — a common cause is PORTAGE_AGENT_PROFILE not
          # pointing at a real, JSON agent-profile document the store's UCP
          # endpoint accepts.
          build_report(source: "native_ucp", outcome: "request_rejected", browse: false, checkout: false,
                       message: "#{@uri} rejected the request (#{error.message}) — if PORTAGE_AGENT_PROFILE " \
                                "is set, check it points at a real agent-profile document the store accepts.")
        end
      end

      # A store refusing a cart/checkout call on its own terms — out of stock,
      # a line it won't accept, a cart that expired — is an answer, not a
      # crash. This used to escape `#call` as an unhandled ServerError,
      # printing a Ruby backtrace whose "message" was the server's entire
      # several-kilobyte `ucp` envelope (confirmed live 2026-09-22: a
      # genuinely sold-out variant on a Shopify store). Report the server's
      # own sentence instead, and hand back the `continue_url` it supplied so
      # the shopper has somewhere to go — same posture as
      # #escalation_report/#permission_denied_report.
      #
      # Deliberately not routed through #hand_off: that fires the auto-open
      # and webhook side effects, which belong to a checkout this agent
      # actually built. There's no checkout here — the call that failed is
      # what would have created one.
      def server_error_report(error)
        url = browser_link(error.continue_url)
        build_report(
          source: "native_ucp", outcome: "store_refused", browse: true, checkout: false, checkout_url: url,
          message: "#{@uri} couldn't complete this: #{server_error_text(error)}#{url && " — finish it at #{url}"}"
        )
      end

      # A REST refusal's message is already the store's own text led by its
      # HTTP status ("HTTP 403: Invalid API key"); #summary would drop the
      # status. An MCP refusal's message is the whole envelope, so #summary.
      def server_error_text(error) = self.class.server_error_text(error)

      def catalog_only(session)
        products = safe_search(session)
        report = build_report(
          source: "native_ucp", outcome: "browse_only", browse: true, checkout: false, products: products,
          message: "I can browse this store but can't check out via UCP yet."
        )
        merge_adapter_checkout_fallback(report)
      end

      # No manifest advertised checkout — see whether a platform adapter can
      # still cover it (fetches the homepage fresh; the "fetch once" rule in
      # the design only covers the "no manifest at all" branch below, since
      # this is a genuinely separate path).
      def merge_adapter_checkout_fallback(report)
        body, headers = fetch_homepage(@uri)
        platform = Portage::Ucp::Resolver.detect_platform(body, headers)
        fallback = platform && adapter_flow(platform)
        return report unless fallback && fallback[:checkout]

        # The original `report[:message]` ("I can browse this store but
        # can't check out via UCP yet.") goes stale the moment `checkout:`
        # flips to true here — leaving it would tell the caller there's no
        # checkout path in the same report that hands them a checkout_url.
        report.merge(source: fallback[:source], checkout: true, checkout_url: fallback[:checkout_url],
                     message: "#{report[:message]} Falling back to #{fallback[:source]} — " \
                              "follow the link to buy it that way instead.")
      end

      # --- Step 1 fallback: alternate manifest pointer in <head> ---

      def manifest_link(body)
        return nil unless body

        match = body.match(/<link[^>]+rel=["']ucp["'][^>]+href=["']([^"']+)["']/i) ||
                body.match(/<link[^>]+href=["']([^"']+)["'][^>]+rel=["']ucp["']/i)
        match && URI.join(@uri, match[1])
      end

      # --- Step 1b: WebMCP outbound (docs/plans/handoff-reconcile.md Phase 4) ---
      #
      # Opt-in only: nil unless a caller passed `webmcp_bridge:` (see
      # #initialize), so `portage buy` from the shell — with no browser of
      # its own — sees no behavior change here at all. Attempted after
      # native-UCP discovery finds nothing at this URL and before falling
      # back to a platform adapter, since a WebMCP page, like native UCP,
      # works without this process holding the store's own credentials.
      #
      # `express_stop` (the only implemented mode) builds the cart and
      # checkout, then always hands off rather than attempting
      # #complete_checkout — which a WebMCP page doesn't expose by default
      # in the first place (ToolCatalog leaves it out: it needs a
      # server-side Confirmer swap this gem doesn't have a seam for yet).
      # That hand-off feeds Phases 1-3 completely unchanged: reason
      # `express_stop` reserves a pending record, notifies, and later
      # reconciles exactly like any other hand-off.
      #
      # `preset_name` is resolved once here (docs/plans/
      # webmcp-universal-outbound.md Phase 1, decision 1) and handed to
      # `connect` explicitly (a nil/Symbol either way skips its own
      # detection) so the same answer also tells this method whether the
      # page's checkout capability came from a real `create_checkout` tool
      # or only from a preset's hand-off-only one — see
      # #webmcp_handoff_checkout_flow.
      #
      # When a plain connect (no preset, no tool_names:) doesn't advertise
      # cart+checkout, and no preset matched, #webmcp_matched_session (Phase
      # 2) is the fallback: a confirmed mapping from a prior run, or a fresh
      # one proposed by `Matcher` and confirmed here. A page that already
      # speaks either a preset's names or the plain UCP action names never
      # reaches it at all — Transport's own tool_names:/bare-action
      # resolution already covers both, with nothing to confirm.
      def webmcp_flow
        return nil unless @webmcp_bridge
        return webmcp_not_installed_report unless Portage::Cli::Webmcp.available?

        preset_name = webmcp_preset_name
        session, unresolved = webmcp_session(preset_name)
        return unresolved if unresolved
        return nil unless session

        return webmcp_token_unsupported_report if webmcp_checkout_mode == "token"

        run_webmcp_checkout(session, preset_name)
      rescue Portage::Ucp::WebMcp::BridgeError, Portage::Ucp::WebMcp::ToolNotFoundError,
             Portage::Ucp::Client::ServerError => e
        # A Portage::Cli::BrowserProfile::DomainNotAllowedError (Phase 6's
        # domain allowlist, tripped inside Bridge#evaluate) always surfaces
        # here as a BridgeError — Bridges::ScriptEvaluator#evaluate wraps
        # whatever its injected evaluate: callable raises, StandardError
        # included, so there's no separate rescue clause for it.
        build_report(source: "webmcp", outcome: "webmcp_error", browse: false, checkout: false,
                     message: "WebMCP checkout failed: #{e.message}")
      end

      # Split out of #webmcp_flow just to keep its own branching (bridge
      # given?, gem installed?, cart/checkout capable?, token mode?) from
      # also carrying the Phase 2 fallback fork (Metrics/CyclomaticComplexity)
      # — same reasoning as #run_webmcp_checkout's own split.
      #
      # @return [Array(Session, nil)] a cart/checkout-capable session.
      # @return [Array(nil, nil)] no cart/checkout capability anywhere —
      #   #webmcp_flow falls through to adapter detection, same as before
      #   Phase 2 existed.
      # @return [Array(nil, Hash)] a webmcp_mapping_unconfirmed report.
      def webmcp_session(preset_name)
        session = Portage::Ucp::WebMcp.connect(bridge: @webmcp_bridge, preset: preset_name)
        return [session, nil] if webmcp_cart_and_checkout?(session)
        return [nil, nil] if preset_name

        matched, unresolved = webmcp_matched_session
        return [nil, unresolved] if unresolved
        return [nil, nil] unless webmcp_cart_and_checkout?(matched)

        [matched, nil]
      end

      def webmcp_cart_and_checkout?(session)
        session&.advertises?(CART_CAP) && session.advertises?(CHECKOUT_CAP)
      end

      # Phase 2 fallback (docs/plans/webmcp-universal-outbound.md): a
      # previously confirmed mapping for this exact tool fingerprint is
      # reused with no prompt (decision 3); otherwise `Matcher.propose`
      # builds one and #webmcp_mapping_confirm decides whether it can be
      # used — reads unconditionally, mutating actions only once approved.
      #
      # @return [Array(Session, nil)] a session built with the resolved
      #   tool_names:, when there was anything to resolve.
      # @return [Array(nil, nil)] nothing usable — the page has no tools a
      #   candidate scored high enough against; #webmcp_flow's own
      #   post-connect capability check reports it same as any other
      #   cart/checkout-incapable page.
      # @return [Array(nil, Hash)] a webmcp_mapping_unconfirmed report, when
      #   a mutating action was proposed but couldn't be confirmed.
      def webmcp_matched_session
        tools = @webmcp_bridge.list_tools
        tool_names = webmcp_mappings.lookup(tools)

        if tool_names.nil?
          proposal = Portage::Ucp::WebMcp::Matcher.propose(tools)
          return [nil, nil] if proposal.empty?

          tool_names = webmcp_mapping_confirm.call(proposal, tools)
          return [nil, webmcp_mapping_unconfirmed_report(proposal)] if tool_names.nil?

          webmcp_mappings.confirm!(tools, tool_names: tool_names, origin: @uri.host)
        end

        [Portage::Ucp::WebMcp.connect(bridge: @webmcp_bridge, preset: nil, tool_names: tool_names), nil]
      end

      def webmcp_mappings
        @webmcp_mappings ||= Portage::Cli::WebmcpMappings.load
      end

      def webmcp_mapping_confirm
        @webmcp_mapping_confirm ||= Portage::Cli::WebmcpMappingConfirm.new(interactive: !@json && $stdin.tty?)
      end

      def webmcp_mapping_unconfirmed_report(proposal)
        build_report(
          source: "webmcp", outcome: "webmcp_mapping_unconfirmed", browse: false, checkout: false,
          message: "This page's WebMCP tools don't match a known preset. Here's the proposed mapping — " \
                   "confirm it and retry, passing it back as tool_names:, or run this interactively (a real " \
                   "TTY, no --json) to confirm it now.",
          tool_names_proposal: webmcp_serialize_proposal(proposal)
        )
      end

      def webmcp_serialize_proposal(proposal)
        proposal.transform_values do |match|
          { tool_name: match.tool, confidence: match.confidence, reason: match.reason }
        end
      end

      def webmcp_preset_name
        Portage::Ucp::WebMcp::Presets.detect(@webmcp_bridge.list_tools)
      end

      # Split out of #webmcp_flow just to keep that method's own branching
      # (bridge given?, gem installed?, cart/checkout capable?, token mode?)
      # from also carrying this preset-shaped fork (Metrics/CyclomaticComplexity).
      def run_webmcp_checkout(session, preset_name)
        preset = preset_name && Portage::Ucp::WebMcp::Presets.fetch(preset_name)
        return webmcp_handoff_checkout_flow(session, preset) if preset&.handoff_checkout

        full_buy(session, source: "webmcp", force_handoff: true)
      end

      # A preset whose fingerprint has no `create_checkout` tool at all —
      # Shopify's is the only one so far (see Presets::SHOPIFY) — can't run
      # #full_buy's `session.create_checkout`; there's nothing on the page to
      # call it against. Builds a cart, reads it back through the (already
      # cart/checkout-capable, per the gate in #webmcp_flow) session so
      # #reconcile_checkout has a `get_cart`-shaped document to check against
      # (there's no checkout document either), stops there if the quote cap,
      # the mismatch check or the opt-in confidence check holds it
      # (#webmcp_cart_held_report), and only then calls the preset's
      # `handoff_checkout` tool directly on the bridge — after the cart
      # read-back, not before, so any post-mutation "page not ready" gap
      # (see Transport's own retry) has already been waited out by then.
      #
      # The checkout URL comes from whatever the hand-off tool itself
      # returns, or — Shopify's `proceed_to_checkout` is a navigation, not
      # data, and returns nothing url-shaped (README "Shopify storefronts")
      # — from the bridge's own `#location` once the tab has navigated
      # there, when the bridge offers one (Bridges::ScriptEvaluator does).
      #
      # Once the tab has navigated to that checkout page, this is also
      # where Phase 3's autofill runs (#attempt_webmcp_autofill) — the bridge's
      # browser is sitting on the store's own checkout, cart already built,
      # which is exactly the moment (and the only flow) autofill needs: a
      # real checkout DOM, not a UCP checkout wire object #full_buy never
      # navigates a browser to at all.
      def webmcp_handoff_checkout_flow(session, preset)
        products = safe_search(session)
        product = select_product(products)
        unless product
          return build_report(source: "webmcp", outcome: "no_match", browse: true, checkout: true,
                              products: products, message: no_match_message)
        end

        @product = product
        return webmcp_handoff_dry_run_report(products, product, preset) if @dry_run

        cart = webmcp_build_cart(session, product)
        held = webmcp_cart_held_report(products, product, cart)
        return held if held

        result = @webmcp_bridge.execute_tool(preset.handoff_checkout, {})
        autofill = attempt_webmcp_autofill(preset)
        webmcp_handoff_report("webmcp", products, cart.merge("continue_url" => url_from_handoff(result)), [],
                              autofill: autofill)
      end

      # The same gates #finish_checkout runs before anything leaves this
      # process, in the same order, all before the hand-off tool sends the
      # tab to checkout and before anything is autofilled: the quote cap,
      # then the deterministic mismatch stop, then (only when a decision
      # backend is enabled) the confidence check. The confidence check only
      # sees a cart the first two let through, so it can hold this hand-off
      # but never let through one they stop.
      # @return [Hash, nil] the report for the first gate that held, or nil.
      def webmcp_cart_held_report(products, product, cart)
        warnings = reconcile_checkout(product, cart)
        return quote_changed_report("webmcp", products, cart, warnings) if quote_exceeded?(cart)
        return webmcp_cart_mismatch_report(products, cart, warnings) if warnings.any?

        webmcp_gate_held_report(products, cart)
      end

      # The opt-in gates, shared by both WebMCP hand-offs: the confidence
      # check, then the shopper's own Checks.
      def webmcp_gate_held_report(products, cart)
        webmcp_low_confidence_report(products, cart) || webmcp_check_held_report(products, cart)
      end

      def webmcp_check_held_report(products, cart)
        verdict = decide_checks(cart, [], stage: "buy")
        return nil if verdict.nil? || verdict[:proceed]

        handoff_report("webmcp", products, cart.merge("continue_url" => webmcp_cart_page_url), [],
                       outcome: "check_held",
                       message: "#{check_held_message(verdict)} Checkout wasn't opened, and nothing was autofilled.")
      end

      # A hold here points at the store's cart page, like the mismatch stop:
      # checkout was never opened, so there's nothing at a checkout URL yet.
      def webmcp_low_confidence_report(products, cart)
        verdict = decide_confidence(cart, [])
        return nil if verdict.nil? || verdict[:proceed]

        handoff_report("webmcp", products, cart.merge("continue_url" => webmcp_cart_page_url), [],
                       outcome: "low_confidence",
                       message: "#{low_confidence_message(verdict)} Checkout wasn't opened, and nothing was " \
                                "autofilled.")
      end

      # Adds the line to the store's cart, then reads the cart back.
      def webmcp_build_cart(session, product)
        created = session.create_cart(line_items: [{ product_id: line_item_id_of(product), quantity: @qty }],
                                      context: buyer_context, meta: agent_meta)
        session.get_cart(cart_id: created["id"], meta: agent_meta)
      end

      # Same fail-closed rule as #full_buy (see #decide_escalation): a cart
      # that doesn't match the request stops here, before the hand-off tool
      # sends the tab to checkout and before anything is autofilled. This
      # flow used to only add the mismatch to `warnings` and carry on to
      # checkout. The cart already exists on the store, so the report points
      # at the store's cart page for the person to inspect, not at checkout.
      # Every preset with a `handoff_checkout` tool today is Shopify's, where
      # that page is /cart. A cart has no checkout status, so the verdict is
      # the mismatch alone: `decisions.escalation.reason` is "mismatch", as
      # on #full_buy's own stop.
      def webmcp_cart_mismatch_report(products, cart, warnings)
        @decisions[:escalation] = Decisions.escalation(checkout_status: nil, warnings: warnings)
        handoff_report("webmcp", products, cart.merge("continue_url" => webmcp_cart_page_url), warnings,
                       outcome: "checkout_mismatch",
                       message: "Stopped before checkout — the store's cart didn't match the request: " \
                                "#{warnings.join(' ')} Nothing was bought, and checkout wasn't opened.")
      end

      def webmcp_cart_page_url
        URI.join(@uri, "/cart").to_s
      end

      # Unlike #full_buy's dry run (which still creates a UCP checkout, since
      # that's a document the store drops on its own), a dry run here stops
      # before `create_cart`: every step after it changes something outside
      # this process — a real cart on the store, the bridge's own tab
      # navigated to checkout, and (with autofill on) typing into that page.
      # None of that is safe to do on a preview run, so this only reports
      # what the run would have done. That also means there's no cart to
      # reconcile, so unlike #dry_run_report this can never carry
      # `checkout_mismatch: true`; the real run checks the cart and stops
      # there instead. No checkout_id either, so History
      # records it as a search, not a purchase.
      def webmcp_handoff_dry_run_report(products, product, preset)
        build_report(
          source: "webmcp", outcome: "dry_run", browse: true, checkout: true, products: products, handoff: nil,
          decisions: @decisions.dup, requested: requested_items,
          would: { line_items: [{ product_id: line_item_id_of(product), quantity: @qty }],
                   handoff_checkout: preset.handoff_checkout, autofill: webmcp_autofill_approved? },
          message: "Dry run — would add #{product['title'] || line_item_id_of(product)} to the store's cart and " \
                   "hand off through #{preset.handoff_checkout}. Nothing was added, and no checkout was opened."
        )
      end

      # Best-effort: the hand-off tool's own result shape isn't documented
      # anywhere in this repo (see Presets::SHOPIFY's comment on
      # `update_cart_lines`/`proceed_to_checkout`), so this only recognizes
      # the shapes any WebMCP tool result already comes back in — a bare URL
      # string, or a Hash carrying one under `url`/`continue_url` — before
      # falling back to the bridge's own location.
      def url_from_handoff(result)
        from_result = case result
                      when String then result if result.start_with?("http")
                      when Hash then result["url"] || result["continue_url"]
                      end
        from_result || (@webmcp_bridge.location if @webmcp_bridge.respond_to?(:location))
      end

      # docs/plans/webmcp-universal-outbound.md Phase 3. Three gates, in
      # order, any of which means nothing gets typed:
      #   1. WebmcpAutofillMode off (the default) — no attempt at all, same
      #      shape the report had before Phase 3 existed (no `autofill:` key).
      #   2. Nothing to fill — no PORTAGE_SHIP_*/PORTAGE_SHIP_EMAIL
      #      configured.
      #   3. The shopper doesn't approve the exact fields/values in
      #      #webmcp_autofill_confirm's prompt (decision 2) — including
      #      "can't even ask", under --json or with no TTY.
      # Past those, Portage::Ucp::WebMcp::Autofill (portage-ucp-webmcp) does
      # the actual work against the checkout page the bridge's browser has
      # already navigated to; its own gates (headless?, a CAPTCHA/challenge
      # on the page) apply independently of these three.
      #
      # @return [Hash, nil] nil when gate 1 or 2 stopped this before ever
      #   reaching the shopper — the report gets no `autofill:` key at all,
      #   same as before Phase 3. Otherwise a Hash with a stable `outcome:`
      #   (`autofill_declined`, `autofill_needs_headed_browser`,
      #   `autofill_blocked`, `autofill_unsupported`, `autofill_filled`) plus
      #   whatever `filled:`/`unmatched:`/`rate:` Autofill reported.
      def attempt_webmcp_autofill(preset)
        return nil unless webmcp_autofill_approved?

        fields = Portage::Cli::WebmcpAutofillFields.build
        return nil if fields.empty?
        return { outcome: "autofill_declined" } unless webmcp_autofill_confirm.call(fields)

        result = webmcp_autofill.call(bridge: @webmcp_bridge, fields: fields, selectors: preset.checkout_selectors)
        { outcome: "autofill_#{result.outcome}", filled: result.filled, unmatched: result.unmatched,
          rate: result.rate }
      end

      def webmcp_autofill_approved?
        Portage::Cli::WebmcpAutofillMode.approved?(override: @autofill)
      end

      def webmcp_autofill_confirm
        @webmcp_autofill_confirm ||= Portage::Cli::WebmcpAutofillConfirm.new(interactive: !@json && $stdin.tty?)
      end

      # Injectable so a spec can stand in for portage-ucp-webmcp's real
      # Autofill without a real browser (same reasoning as
      # webmcp_mappings/webmcp_mapping_confirm above) — nil by default
      # rather than a constructor kwarg since it's only ever reached once
      # `webmcp_bridge:` and autofill are both already in play, deep enough
      # into #call that a kwarg here would rarely be worth threading through
      # every other spec's Buy.new.
      def webmcp_autofill
        @webmcp_autofill ||= Portage::Ucp::WebMcp::Autofill
      end

      def webmcp_checkout_mode
        Portage::Cli::WebmcpCheckoutMode.resolve
      end

      def webmcp_not_installed_report
        build_report(source: "webmcp", outcome: "webmcp_not_installed", browse: false, checkout: false,
                     message: "A WebMCP bridge was given but portage-ucp-webmcp isn't installed — " \
                              "`gem install portage-ucp-webmcp`.")
      end

      # `token` mode isn't implemented: it needs `Mcp::Server.build` to swap
      # in a payment-token Confirmer for a WebMCP session (see
      # portage-ucp-webmcp's README, "complete_checkout"), plus PayPal/Stripe
      # agent-token enrollment in `portage payment enroll` — neither exists
      # yet (docs/plans/handoff-reconcile.md Phase 4 is explicitly a sketch
      # pending that design). Fails loudly here rather than silently
      # behaving like `express_stop`, so a caller who configured `token`
      # notices instead of getting a hand-off they didn't ask for.
      def webmcp_token_unsupported_report
        build_report(source: "webmcp", outcome: "webmcp_token_unsupported", browse: false, checkout: false,
                     message: "webmcp_checkout_mode=token isn't supported yet — see " \
                              "docs/plans/handoff-reconcile.md Phase 4. Use express_stop (the default), or " \
                              "complete the checkout via the page's own payment button.")
      end

      # --- Step 2/3: platform detection + adapter fallback ---

      def adapter_flow(platform)
        return nil unless platform

        env = Portage::Ucp::Resolver.env_for(platform)
        return nil if Portage::Ucp::Resolver.missing_env(platform, env).any?

        begin
          adapter = Portage::Ucp::Resolver.build_adapter(platform, env)
        rescue LoadError
          return nil
        rescue StandardError => e
          # Distinct from LoadError above: the gem *is* installed and this
          # platform *was* detected, so a raise here is a real config
          # problem (e.g. malformed WOOCOMMERCE_BILLING_ADDRESS JSON) — same
          # "actionable, don't hide it behind dead_end" posture as
          # #run_adapter_flow's own rescue, just one step earlier.
          return build_report(source: "adapter:#{platform.name}", outcome: "adapter_misconfigured", browse: false,
                              checkout: false, message: "#{platform.name} adapter misconfigured: #{e.message}")
        end

        run_adapter_flow(adapter, platform)
      end

      # Once the adapter gem is installed and the adapter itself is live, a
      # `StandardError` it raises is a real, actionable failure (e.g. "no
      # payment_method configured") — surface it instead of falling through
      # to `dead_end`'s generic "visit it yourself" message, which would hide
      # it identically to "there's no adapter for this platform at all".
      def run_adapter_flow(adapter, platform)
        if adapter_supports_checkout?(adapter)
          full_buy(client_for(adapter), source: "adapter:#{platform.name}", fulfillment_adapter: adapter)
        else
          catalog_only_adapter(adapter, platform)
        end
      rescue StandardError => e
        # `e.message` is the store's own text where the adapter raised an
        # ApiError (see Support::ApiError#detail) — quoted verbatim, not
        # replaced with a generic message, so the actual cause (a missing
        # param, an out-of-stock line, a bad gateway id) is visible. Always
        # paired with a next action, since "here's an error" alone leaves the
        # caller to guess whether to retry, reconfigure, or give up.
        build_report(source: "adapter:#{platform.name}", outcome: "adapter_error", browse: false, checkout: false,
                     message: "#{platform.name} adapter error: #{e.message} — visit #{@uri} yourself, " \
                              "or fix the adapter's env/config and retry.")
      end

      def adapter_supports_checkout?(adapter)
        Portage::Ucp::Capabilities::CART.advertised_for?(adapter) &&
          Portage::Ucp::Capabilities::CHECKOUT.advertised_for?(adapter)
      end

      # `journal:` closes design-log §37's named gap — `Mcp::Server.build`
      # (and the `Loopback`/`Client.for_adapter` it sits behind) now forward
      # a `journal:` kwarg straight to `Dispatcher`, but nothing on this own-
      # store loopback path ever passed one, so `portage buy` against your
      # own store settled real transactions/orders while leaving the journal
      # `nil`. `PurchaseJournal.new`'s own default (`FileStore.new`) is
      # `~/.portage/journal.jsonl` — the same "real file-backed default"
      # posture `transaction_log:`/`order_ledger:` already get from
      # `Dispatcher#initialize`.
      def client_for(adapter)
        Portage::Ucp::Client.for_adapter(adapter, authenticator: PermissiveAuthenticator.new,
                                                  journal: Portage::Ucp::Journal::PurchaseJournal.new)
      end

      def catalog_only_adapter(adapter, platform)
        products = CatalogProducts.from(adapter.search_catalog(query: @query, limit: 10))
        checkout = redirect_checkout(adapter, products)
        build_report(
          source: "adapter:#{platform.name}", outcome: "browse_only", browse: true, checkout: !!checkout,
          products: products, checkout_url: checkout && checkout.links.first&.url,
          message: "Found it on #{platform.name}, but checkout there isn't a live UCP transaction — " \
                   "#{checkout ? 'follow the link to buy it yourself.' : 'no checkout path at all.'}"
        )
      end

      def redirect_checkout(adapter, products)
        return nil if products.empty? || !Portage::Ucp::Capabilities::CHECKOUT.advertised_for?(adapter)

        item_id = products.first.variants&.first&.id || products.first.id
        adapter.create_checkout(line_items: [{ product_id: item_id, quantity: @qty }],
                                idempotency_key: "portage-buy-#{item_id}")
      rescue StandardError
        nil
      end

      # --- The actual buy, shared by native and adapter-loopback sources ---

      # `fulfillment_adapter:` is only ever set by #adapter_flow (the
      # own-store loopback path) — #native_flow has no raw Adapter object to
      # inspect for `fulfillment_supported?`, just a Session talking to a
      # remote store, so shipping-address/rate selection stays loopback-only
      # for now rather than guessing at a wire shape no real UCP server has
      # confirmed (see docs/design-log.md).
      # @param force_handoff [Boolean] docs/plans/handoff-reconcile.md Phase
      #   4's `express_stop` — skips escalation/confirmation/completion
      #   entirely and always hands the built checkout off, once past the
      #   `--dry-run` check. Only #webmcp_flow ever sets this.
      def full_buy(session, source:, fulfillment_adapter: nil, force_handoff: false)
        products = safe_search(session)
        product = select_product(products)
        unless product
          return build_report(source: source, outcome: "no_match", browse: true, checkout: true, products: products,
                              message: no_match_message)
        end

        @product = product
        checkout = session.create_checkout(line_items: [{ product_id: line_item_id_of(product), quantity: @qty }],
                                           fulfillment: requested_fulfillment(fulfillment_adapter),
                                           context: buyer_context, meta: agent_meta)
        checkout = select_cheapest_shipping(session, checkout) if fulfillment_adapter
        checkout = readable_checkout(checkout)

        warnings = reconcile_checkout(product, checkout)
        finish_checkout(session, source, products, checkout, warnings, force_handoff: force_handoff)
      end

      # A store can silently drop the requested line, change its quantity, or
      # price it differently than its own catalog just quoted a moment
      # earlier in #safe_search — none of that raises, since it's a normal
      # (if surprising) checkout response, not a transport error. Buying
      # blind against a mismatch this method could have caught defeats the
      # point of an agent shopping on the buyer's behalf, so this always
      # checks, and any warning it returns stops a real purchase before
      # payment (see #decide_escalation). The quoted total and currency are
      # #quote_exceeded?'s job, not this method's.
      #
      # This is the authoritative check, and it always runs first: the
      # opt-in model check (#decide_confidence) only ever sees a checkout
      # that already passed it, and can hold that checkout but never
      # overrule a warning from here.
      def reconcile_checkout(product, checkout)
        item_id = line_item_id_of(product)
        lines = Array(checkout["line_items"])
        line = lines.find { |li| li.dig("item", "id") == item_id }
        return ["Store dropped the requested item (#{item_id}) from checkout."] unless line

        warnings = []
        if line["quantity"] != @qty
          warnings << "Store checked out quantity #{line['quantity']}, not the requested #{@qty}."
        end
        warnings + price_mismatches(product, item_id, line, checkout["currency"]) +
          unrequested_lines(lines.reject { |li| li.equal?(line) })
      end

      # Only one line is ever requested, so any other line is something the
      # person never asked for: an upsell, a "shipping protection" add-on,
      # or (on a WebMCP cart) whatever was already sitting in the store's
      # cart. One that costs nothing is let through, so a store's free gift
      # or $0 sample doesn't stop the purchase; one whose cost can't be read
      # is treated as costing something, so it stops.
      def unrequested_lines(extras)
        extras.reject { |li| line_cost(li)&.zero? }.map do |li|
          label = [li.dig("item", "id"), li.dig("item", "title")].compact.join(" ")
          "Store added #{label.empty? ? 'a line' : label} to checkout, which wasn't requested."
        end
      end

      # The line's own total, else its unit price times its quantity; nil
      # when the line carries neither.
      def line_cost(line)
        total = Portage::Ucp::Support::Totals.amount(line["totals"])
        return total if total.is_a?(Numeric)

        price = line.dig("item", "price")
        quantity = line["quantity"] || 1
        price * quantity if price.is_a?(Numeric) && quantity.is_a?(Numeric)
      end

      # A unit price is only comparable in the catalog's own currency, so a
      # checkout in another one is reported as that, not as a price change.
      def price_mismatches(product, item_id, line, currency)
        catalog_currency = expected_unit_currency(product, item_id)
        if catalog_currency && currency && catalog_currency != currency
          return ["Store checked out in #{currency}, not the catalog's #{catalog_currency}."]
        end

        expected = expected_unit_price(product, item_id)
        actual = line.dig("item", "price")
        return [] unless expected && actual && expected != actual

        ["Store priced the item at #{actual} #{currency} minor units per unit, not the catalog's #{expected}."]
      end

      def expected_unit_price(product, item_id)
        expected_price_of(product, item_id)&.dig("amount")
      end

      def expected_unit_currency(product, item_id)
        expected_price_of(product, item_id)&.dig("currency")
      end

      def expected_price_of(product, item_id)
        variant = Array(product["variants"]).find { |v| v["id"] == item_id }
        variant&.dig("price") || product.dig("price_range", "min")
      end

      # Submits PORTAGE_SHIP_* (see Portage::Cli::ShippingProfile) as the
      # checkout's shipping destination, but only when the adapter actually
      # advertises dev.ucp.shopping.fulfillment — an adapter that doesn't
      # override #fulfillment_supported? would just ignore the param anyway
      # (Adapter#create_checkout's default), but there's no point building it
      # at all in that case.
      def requested_fulfillment(adapter)
        return nil unless adapter && Portage::Ucp::Capabilities::FULFILLMENT.advertised_for?(adapter)

        address = Portage::Cli::ShippingProfile.from_env
        return nil unless address

        Portage::Ucp::CheckoutFulfillment.new(
          shipping_methods: [Portage::Ucp::FulfillmentMethod.new(
            id: "requested", type: "shipping", line_item_ids: [],
            destinations: [Portage::Ucp::ShippingDestination.new(id: "current", address: address)]
          )]
        )
      end

      # Once the merchant has priced options against the submitted address,
      # auto-picks the cheapest unselected option per fulfillment group and
      # submits it via #update_checkout — no interactive rate picker; a CLI
      # driving a single automated purchase needs a deterministic default,
      # not a prompt. A checkout with no fulfillment groups at all (no
      # address was submitted, or the merchant hasn't priced anything yet)
      # passes through unchanged.
      def select_cheapest_shipping(session, checkout)
        groups = checkout.dig("fulfillment", "methods", 0, "groups") || []
        selections = groups.filter_map { |g| cheapest_option_selection(g) }
        return checkout if selections.empty?

        session.update_checkout(
          checkout_id: checkout["id"], line_items: current_line_items(checkout),
          fulfillment: Portage::Ucp::CheckoutFulfillment.new(
            shipping_methods: [Portage::Ucp::FulfillmentMethod.new(id: "requested", type: "shipping",
                                                                   line_item_ids: [], groups: selections)]
          )
        )
      end

      def cheapest_option_selection(group)
        return nil if group["selected_option_id"] || (group["options"] || []).empty?

        cheapest = group["options"].min_by { |o| o.dig("totals", 0, "amount") || 0 }
        Portage::Ucp::FulfillmentGroup.new(id: group["id"], line_item_ids: group["line_item_ids"],
                                           selected_option_id: cheapest["id"])
      end

      # Checkout's line_items are response-shaped ({item: {id, ...}, ...});
      # #update_checkout takes request-shaped hashes, same asymmetry
      # #product_id_of already handles for search results.
      def current_line_items(checkout)
        checkout["line_items"].map { |li| { product_id: li.dig("item", "id"), quantity: li["quantity"] } }
      end

      def no_match_message
        budget = @max_price ? " at or under #{@max_price} minor units" : ""
        return "No product matched \"#{@query}\"#{budget}." unless @product_id

        "Product #{@product_id} isn't in this store's results for \"#{@query}\"#{budget}."
      end

      # With a --product-id, that exact product or nothing: falling back to the
      # top search hit when the requested id isn't in the results would buy
      # something the caller never chose.
      #
      # Without one, the top hit a shopper could actually buy: checking out a
      # sold-out top hit dead-ends on the store's "Sold out" refusal even
      # when an in-stock match sits right below it (confirmed live
      # 2026-09-23 on allbirds.com and billabong.com). Falls back to the top
      # hit when nothing reports stock, so the store still gets to answer.
      #
      # Either way, only among products within --max-price: before it
      # reached here, `buy <url> --max-price` checked out whatever the store
      # ranked first (confirmed live 2026-09-24: a $679.95 board on
      # burton.com under --max-price 600).
      # A --product-id match also checks each product's own variants, not
      # just its top-level id: OfferSources::ShopifyCatalog hands Find an
      # offer whose product_id is the merchant's own variant gid (the
      # catalog's own product id is a global one the merchant doesn't
      # recognise — see that class), so the product carrying it is found by
      # its variant, not its id.
      def select_product(products)
        products = products.select { |product| within_max_price?(product) }
        return products.find { |product| available?(product) } || products.first unless @product_id

        products.find { |product| requested?(product) }
      end

      # A quoted item is matched on the id that would be sent to the store,
      # not on the product's: a product quoted without sizes can have them by
      # now, and its own id would still match while #line_item_id_of picked a
      # size nobody approved. Stock isn't checked, so the store answers for
      # the quoted item itself.
      def requested?(product)
        return line_item_id_of(product) == @quote_item_id if @quote_item_id

        product_id_of(product) == @product_id || variant_matching(product, @product_id)
      end

      # nil `id` matches nothing — a product's variants are never searched
      # for a nil id, the same way #select_product's own `unless @product_id`
      # branch never gets here without one.
      def variant_matching(product, id)
        return nil unless id

        Array(product["variants"]).find { |variant| variant["id"] == id }
      end

      # Priced the way #reconcile_checkout expects the store to charge: the
      # variant #line_item_id_of would check out, else the product's lowest
      # price.
      def within_max_price?(product)
        return true unless @max_price

        price = expected_unit_price(product, line_item_id_of(product))
        price.nil? || price <= @max_price
      end

      # A product with no variant availability to go on counts as buyable —
      # only an explicit `available: false` on every variant rules it out.
      def available?(product)
        variants = Array(product["variants"])
        variants.empty? || variants.any? { |variant| variant_available?(variant) }
      end

      def variant_available?(variant) = variant.dig("availability", "available") != false

      # #select_product only ever sees products from #safe_search, which reads
      # through a Session — native remote or the own-store loopback session
      # built via Client.for_adapter alike — so Dispatcher#wrap has already
      # called #to_wire_h on every result; a string-keyed wire hash either
      # way, never a raw Portage::Ucp::Product struct.
      def product_id_of(product)
        product["id"]
      end

      # `create_checkout`'s `line_items[].product_id` is the conformance
      # kit's overloaded name (portage-ucp/lib/portage/ucp/rspec.rb) for
      # "whatever id this adapter's cart actually takes" — for a backend
      # where a product's variants have their own id (confirmed live on
      # Shopify: a ProductVariant GID, distinct from the parent Product
      # GID), that's the first/default variant, not the catalog id
      # #product_id_of returns for display/--product-id matching. A
      # product with no variants (or a backend that doesn't distinguish
      # the two) falls back to the product id unchanged (see
      # docs/design-log.md §41). The first in-stock variant wins over the
      # first variant, for the same reason #select_product skips sold-out
      # products (a live Brooklinen sheet set lists its sold-out size first).
      def line_item_id_of(product)
        matched = variant_matching(product, @product_id)
        return matched["id"] if matched

        variants = Array(product["variants"])
        (variants.find { |variant| variant_available?(variant) } || variants.first)&.dig("id") ||
          product_id_of(product)
      end

      def finish_checkout(session, source, products, checkout, warnings = [], force_handoff: false)
        return quote_changed_report(source, products, checkout, warnings) if quote_exceeded?(checkout)

        escalation = decide_escalation(checkout, warnings)
        # A dry run never hands off, so an escalating checkout is still just
        # a priced dry run: reporting it as `requires_escalation` saved no
        # quote, and the CLI's approval gate had nothing to approve
        # (design-log §55). The real run after approval escalates and hands
        # off, which is where the pending record gets written.
        return dry_run_report(source, products, checkout, warnings, escalates: escalation[:escalate]) if @dry_run
        return escalated_report(source, products, checkout, warnings, escalation) if escalation[:escalate]
        return webmcp_handoff_checkout_report(source, products, checkout, warnings) if force_handoff
        return confirmation_needed_report(source, products, checkout, warnings) unless confirmed?

        complete(session, source, products, checkout, warnings)
      end

      # The non-preset WebMCP hand-off (`express_stop` through #full_buy). Same
      # last gate as #webmcp_handoff_checkout_flow's: with a decision backend
      # enabled, the confidence check runs before anything is handed off, on a
      # checkout the quote cap and the mismatch stop already let through. A
      # hold reports `low_confidence` pointing at the store's cart page, as the
      # preset flow's does, so nothing is sent to a `profile` target's checkout.
      # No backend named: straight to the hand-off, as before.
      def webmcp_handoff_checkout_report(source, products, checkout, warnings)
        webmcp_gate_held_report(products, checkout) ||
          webmcp_handoff_report(source, products, checkout, warnings)
      end

      # First in #finish_checkout, ahead of the escalation gates: a
      # `quote_changed` refusal never hands off, since that would spend the
      # quote and open a checkout the person never approved. #complete is
      # the only place this file charges, and it is reached only through
      # #finish_checkout.
      #
      # A quote with no total (its dry run had none to show, as a WebMCP
      # preset dry run never does) caps nothing, so it refuses too, rather
      # than buying at whatever the store now asks.
      def quote_exceeded?(checkout)
        return false unless quote_run?

        total = checkout_total(checkout)
        @quote_total.nil? || total.nil? || total > @quote_total || checkout["currency"] != @quote_currency
      end

      def quote_changed_report(source, products, checkout, warnings)
        total = checkout_total(checkout)
        checkout_report(source, products, checkout, outcome: "quote_changed", warnings: warnings,
                                                    quoted_total: @quote_total, quoted_currency: @quote_currency,
                                                    current_total: total, current_currency: checkout["currency"],
                                                    message: quote_changed_message(total, checkout["currency"]))
      end

      def quote_changed_message(total, currency)
        if @quote_total.nil?
          return "The quote has no total to hold this checkout (now #{quoted_amount(total, currency)}) to — " \
                 "nothing was bought. Dry-run again for a priced quote."
        end

        "The price changed since the quote (was #{quoted_amount(@quote_total, @quote_currency)}, " \
          "now #{quoted_amount(total, currency)}) — nothing was bought."
      end

      def quoted_amount(amount, currency) = amount ? Money.format_amount(amount, currency) : "unknown"

      # Hand off vs. keep going is Decisions.escalation's call
      # (docs/plans/system-one-decision-layer.md § Responsibilities 2): a
      # literal `requires_escalation` status always escalates, and so does
      # any mismatch from #reconcile_checkout, with no setting to turn that
      # off. This used to only warn unless PORTAGE_ABORT_ON_CHECKOUT_MISMATCH
      # was set, so by default a checkout that didn't match what the person
      # approved was still paid for and reported `purchased`. That variable
      # is now ignored. A --dry-run never pays, so there the mismatch stays
      # in `warnings` and #dry_run_report flags it instead, since an agent
      # needs the priced checkout to tell the person what went wrong.
      # The verdict lands on the report's `decisions:`, and the report's
      # `outcome:` names which gate (if any) stopped the purchase.
      def decide_escalation(checkout, warnings)
        verdict = Decisions.escalation(checkout_status: checkout["status"], warnings: @dry_run ? [] : warnings)
        @decisions[:escalation] = verdict
        verdict
      end

      def escalated_report(source, products, checkout, warnings, verdict)
        return escalation_report(source, products, checkout, warnings) unless verdict[:reason] == "mismatch"

        handoff_report(source, products, checkout, warnings,
                       outcome: "checkout_mismatch",
                       message: "Aborted before purchase — checkout didn't match the request: #{warnings.join(' ')}")
      end

      # One guard per gate, in the order they run: a payment token, the
      # buyer's spend policy, the opt-in confidence check, then the store's
      # own answer to the completion.
      def complete(session, source, products, checkout, warnings = [])
        @payment_token ||= PaymentMethods.default
        return no_payment_token_report(source, products, checkout, warnings) unless @payment_token

        held = held_report(source, products, checkout, warnings)
        return held if held

        completion_report(source, products, checkout, pay(session, source, checkout), warnings)
      rescue Portage::Ucp::Client::PaymentPermissionError => e
        permission_denied_report(source, products, checkout, warnings, e)
      end

      # Pays once. An answer that isn't final is followed up with
      # `get_checkout` (see Completion), never with a second payment.
      def pay(session, source, checkout)
        recording_transaction(source, checkout) do
          paid = session.complete_checkout(checkout_id: checkout["id"], payment_token: @payment_token,
                                           meta: agent_meta)
          Completion.settle(readable_checkout(paid)) do
            readable_checkout(session.get_checkout(checkout_id: checkout["id"], meta: agent_meta))
          end
        end
      end

      # "Purchased." only when the store says `completed`. This once took
      # every answer but `requires_escalation` for a purchase, so a declined
      # card was reported as bought.
      def completion_report(source, products, checkout, completed, warnings)
        decide_escalation(completed, [])
        case Completion.verdict(completed)
        when :escalated then escalation_report(source, products, completed, warnings)
        when :failed then payment_failed_report(source, products, checkout, completed, warnings)
        when :pending then payment_pending_report(source, products, checkout, completed, warnings)
        else
          checkout_report(source, products, completed, outcome: "purchased", message: "Purchased.",
                                                       warnings: warnings + Array(@unrecorded_warning) +
                                                                 Array(final_total_warning(checkout, completed)))
        end
      end

      # The store took no payment. An error reply carries no checkout, so
      # the one that was sent for payment fills in the link and the total.
      # A canceled checkout can't be paid any more, so it isn't handed off.
      def payment_failed_report(source, products, checkout, completed, warnings)
        shown = checkout.merge(completed.compact)
        shown = shown.merge(checkout.slice("links", "continue_url")) unless checkout_url_of(completed)
        said = Completion.reason(completed)
        message = ["The store didn't complete the payment, so nothing was bought.", said && "It said: #{said}"]
                  .compact.join(" ")
        return handoff_report(source, products, shown, warnings, outcome: "payment_failed", message: message) unless
          completed["status"] == "canceled"

        checkout_report(source, products, shown, outcome: "payment_failed", message: message, warnings: warnings)
      end

      # Neither bought nor refused. No checkout_url and no hand-off: a link
      # to pay at is how the shopper would end up paying twice.
      def payment_pending_report(source, products, checkout, completed, warnings)
        checkout_report(source, products, checkout.merge(completed.compact),
                        outcome: "payment_pending", warnings: warnings + Array(@unrecorded_warning),
                        message: "The payment was sent, but the store hasn't confirmed the order yet. Don't pay " \
                                 "again: look for the store's confirmation email, or ask the store about " \
                                 "checkout #{checkout['id']}.")
      end

      # The approved total is the quote's, or on a run without one the total
      # of the checkout that was sent for payment. Only a warning, and only
      # when it cost more or can't be compared: the money has already moved,
      # so the outcome stays `purchased`.
      def final_total_warning(checkout, completed)
        FinalTotal.difference(completed, expected: @quote_total || checkout_total(checkout),
                                         currency: @quote_currency || checkout["currency"],
                                         label: "approved total", allowed: ..0)
      end

      # PolicyGuard's rolling cap and velocity limit count the completed
      # records in the transaction log. On the own-store loopback path the
      # in-process Dispatcher writes those itself, so only a remote
      # completion is recorded here. Recording both would count a loopback
      # purchase twice.
      #
      # Same shape as Dispatcher's record: reserved `pending` before the
      # store is asked to complete, so a crash mid-charge leaves evidence,
      # then settled. A purchase settles as `complete`, the one status those
      # limits count, and so does a payment still pending, which may yet be
      # taken.
      def recording_transaction(source, checkout)
        return yield unless source == "native_ucp"

        key = "portage-buy:#{@uri.host}:#{checkout['id']}"
        transaction_log.reserve(idempotency_key: key, checkout_id: checkout["id"], shop: @uri.host,
                                payment_token_ref: token_ref, amount: checkout_total(checkout),
                                currency: checkout["currency"])
        begin
          completed = yield
        rescue StandardError
          transaction_log.complete(idempotency_key: key, status: "failed", policy_decision: @decisions[:policy])
          raise
        end
        settle_transaction(key, checkout, completed)
        completed
      end

      # Money has moved by now. TransactionLog raises on a failed write so
      # spend-cap state never drifts silently, but an escaped exception here
      # would drop the purchase's report and history entry too, so the
      # failure is put on the report as a warning instead.
      # A reply with no total leaves the approved one on the record.
      def settle_transaction(key, checkout, completed)
        spent = %i[purchased pending].include?(Completion.verdict(completed))
        transaction_log.complete(idempotency_key: key, status: spent ? "complete" : "failed",
                                 amount: checkout_total(completed) || checkout_total(checkout),
                                 currency: completed["currency"] || checkout["currency"],
                                 policy_decision: @decisions[:policy])
      rescue StandardError => e
        @unrecorded_warning = "The payment was sent, but it couldn't be recorded in the transaction log " \
                              "(#{e.message}), so your spend policy's rolling cap and velocity limit won't count it."
      end

      def transaction_log
        @transaction_log ||= Portage::Ucp::Support::TransactionLog.new
      end

      # nil when every pre-completion gate passes; otherwise the report for
      # the first one that held the purchase. Checks go last, so a third
      # party is only sent a checkout everything else let through.
      def held_report(source, products, checkout, warnings)
        policy = decide_policy(checkout)
        return policy_blocked_report(source, products, checkout, warnings, policy) unless policy[:allowed]
        return total_unknown_report(source, products, checkout, warnings) unless FinalTotal.total(checkout)

        confidence = decide_confidence(checkout, warnings)
        unless confidence.nil? || confidence[:proceed]
          return handoff_report(source, products, checkout, warnings, outcome: "low_confidence",
                                                                      message: low_confidence_message(confidence))
        end

        check_held_report(source, products, checkout, warnings)
      end

      def check_held_report(source, products, checkout, warnings)
        verdict = decide_checks(checkout, warnings, stage: "buy")
        return nil if verdict.nil? || verdict[:proceed]

        handoff_report(source, products, checkout, warnings,
                       outcome: "check_held",
                       message: "#{check_held_message(verdict)} Visit the link to review and finish it yourself.")
      end

      # Sends the same allowlisted summary the confidence check does, never
      # the payment token, the address or contact details. `stage` lets a
      # check that only cares about real purchases pass a dry run, and
      # `quote_id` (only on `buy --quote`) lets one tie its answer to the
      # single-use quote being bought.
      def decide_checks(checkout, warnings, stage:)
        verdict = (@checks ||= Checks.new).call do
          { "stage" => stage, "quote_id" => @quote_id }.compact.merge(confidence_state(checkout, warnings))
        end
        @decisions[:checks] = verdict if verdict
        verdict
      end

      def check_held_message(verdict)
        "Held by #{verdict[:check] ? "the #{verdict[:check]} check" : 'your checks config'} — not completed: " \
          "#{verdict[:error]}"
      end

      # The buyer's own spend policy (`portage policy set`), checked through
      # Decisions.policy before any completion is attempted. PolicyGuard is
      # core, so this runs with or without the optional decision gem.
      # Dispatcher runs PolicyGuard as well, but only in-process. A remote
      # native-UCP store's Dispatcher belongs to the merchant, not to this
      # buyer, so without this check the buyer's caps, allowlist and token
      # scopes never applied to a remote store at all. PolicyGuard.check!
      # only reads, so for the own-store adapter flow this repeats a check
      # Dispatcher also runs. It doesn't double-count anything.
      #
      # The rolling cap and velocity limit count the transaction log's
      # completed records: Dispatcher writes them for own-store purchases,
      # and #recording_transaction for remote ones.
      def decide_policy(checkout)
        verdict = Decisions.policy(amount: checkout_total(checkout), currency: checkout["currency"],
                                   merchant: @uri.host, token_ref: token_ref, transaction_log: transaction_log)
        @decisions[:policy] = verdict
        verdict
      end

      def token_ref = Portage::Ucp::Support::TokenRef.for(@payment_token)

      def checkout_total(checkout)
        Portage::Ucp::Support::Totals.amount(checkout["totals"])
      end

      # Runs only on a checkout that already passed #reconcile_checkout, the
      # quote cap and the spend policy, so it can hold a purchase but never
      # let through one those would stop. The state is ConfidenceState's
      # allowlisted summary — never the payment token, the address or the
      # buyer's contact details — because it goes to a model backend that
      # may be a hosted third-party API (Jev).
      def decide_confidence(checkout, warnings)
        return nil unless confidence_check.enabled?

        verdict = confidence_check.call(confidence_state(checkout, warnings))
        @decisions[:confidence] = verdict if verdict
        verdict
      end

      def confidence_state(checkout, warnings)
        item_id = @product && line_item_id_of(@product)
        ConfidenceState.build(
          request: { query: @query, merchant: @uri.host, quantity: @qty, item_id: item_id,
                     item_title: picked_title(item_id) },
          checkout: checkout, warnings: warnings, quote: confidence_quote
        )
      end

      # The picked product's title from the store's own search, plus its
      # variant's when the checked-out variant has one ("Tee — Large").
      def picked_title(item_id)
        return nil unless @product

        [@product["title"], variant_matching(@product, item_id)&.dig("title")].compact.uniq.join(" — ")
      end

      # What a dry run asked the store for, which is what its quote pins
      # (Cli.save_quote). The checkout's own `items:` can't say: a store may
      # add lines, or drop the one that was asked for.
      def requested_items
        item_id = line_item_id_of(@product)
        [{ item_id: item_id, title: picked_title(item_id), quantity: @qty }]
      end

      # What `buy --quote` pinned, as the person approved it. nil on a run
      # with no quote.
      def confidence_quote
        return nil unless quote_run?

        { store: @quote_store, product_id: @product_id, title: @quote_title, quantity: @qty,
          total: @quote_total, currency: @quote_currency }
      end

      def quote_run? = !(@quote_store || @quote_total || @quote_currency).nil?

      def confidence_check
        @confidence_check ||= ConfidenceCheck.new
      end

      def policy_blocked_report(source, products, checkout, warnings, verdict)
        handoff_report(source, products, checkout, warnings,
                       outcome: "policy_blocked",
                       message: "Blocked by your spend policy (#{verdict[:reason]}) — not completed. Review it " \
                                "with `portage policy show`, or visit the link to finish this checkout yourself.")
      end

      # Never pay an amount nobody has seen. A quote run already refused this
      # as `quote_changed` and a spend cap as `policy_blocked`, so it only
      # catches a run with neither (`require_approval: off` and no cap).
      def total_unknown_report(source, products, checkout, warnings)
        handoff_report(source, products, checkout, warnings,
                       outcome: "total_unknown",
                       message: "The store gave no total for this checkout — not completed. Visit the link to " \
                                "see the price and finish it yourself.")
      end

      def low_confidence_message(verdict)
        backend = verdict[:backend]
        unless verdict[:reason] == "below_threshold"
          return "Confidence check (#{backend}) couldn't answer — not completed: #{verdict[:error]} " \
                 "Visit the link to finish this checkout yourself."
        end

        "Confidence check (#{backend}) scored this checkout #{verdict[:confidence].round(2)}, below the " \
          "#{verdict[:threshold]} threshold — not completed. Visit the link to review and finish it yourself."
      end

      def no_payment_token_report(source, products, checkout, warnings)
        handoff_report(source, products, checkout, warnings,
                       outcome: "no_payment_token",
                       message: "No --payment-token given, and no default payment method on file — run " \
                                "`portage payment enroll` or pass --payment-token, or visit the link to " \
                                "finish this checkout yourself.")
      end

      # Same posture as #escalation_report: a completion this agent isn't
      # granted permission for is a normal outcome, not a failure — the
      # shopper finishes on the merchant's own continue_url/checkout link,
      # same hand-off requires_escalation already uses (see
      # Client::PaymentPermissionError).
      def permission_denied_report(source, products, checkout, warnings, error)
        handoff_report(source, products, checkout, warnings,
                       outcome: "permission_denied",
                       message: "This agent isn't yet granted permission to complete checkout on this store " \
                                "(#{permission_text(error)}) — visit the link to finish it yourself.")
      end

      # Over MCP the refusal wraps the store's ServerError as its cause, whose
      # message is the whole envelope, so trim it the same way. REST raises
      # it with the status and store text already in the message.
      def permission_text(error)
        error.cause.is_a?(Portage::Ucp::Client::ServerError) ? server_error_text(error.cause) : error.message
      end

      def escalation_report(source, products, checkout, warnings)
        handoff_report(source, products, checkout, warnings,
                       outcome: "requires_escalation",
                       message: "Checkout requires buyer escalation — visit the link to complete it.")
      end

      # Every checkout this process can't finish itself — a gate held it, or
      # the store escalated or refused permission — hands the shopper its URL
      # (and fires the auto-open/webhook side effects) rather than leaving
      # them at a dead end. `outcome` doubles as the webhook's `reason`, so a
      # relay and an agent loop branch on the same value.
      # @param extra [Hash] merged straight onto the report — Phase 3's
      #   `autofill:` (see #webmcp_handoff_report) is the only caller today.
      def handoff_report(source, products, checkout, warnings, outcome:, message:, extra: {})
        handoff = hand_off(checkout, reason: outcome, source: source, message: message, warnings: warnings)
        checkout_report(source, products, checkout, outcome: outcome, message: message,
                                                    warnings: warnings + Array(@pending_handoff_warning),
                                                    checkout_url: checkout_url_of(checkout), handoff: handoff,
                                                    **extra)
      end

      # docs/plans/handoff-reconcile.md Phase 4 — #webmcp_flow's
      # `express_stop` mode. Reuses #handoff_report as-is: reason
      # `express_stop` reserves a pending shopper record and fires
      # auto-open/notify exactly like any other hand-off (Phases 1-3 apply
      # unchanged), even though it got here because a mode setting chose to
      # stop, not because anything was denied or escalated.
      #
      # @param autofill [Hash, nil] docs/plans/webmcp-universal-outbound.md
      #   Phase 3 — #webmcp_handoff_checkout_flow's own autofill attempt
      #   (#attempt_webmcp_autofill), attached as the report's `autofill:`
      #   key when there was one to attach. nil (the default, and always for
      #   #finish_checkout's own force_handoff call) adds no key at all —
      #   the report is byte-for-byte what it was before Phase 3 existed.
      def webmcp_handoff_report(source, products, checkout, warnings, autofill: nil)
        message = "Cart and checkout are built — finish payment with the store's own express-pay button " \
                  "on the page."
        extra = autofill ? { autofill: autofill } : {}
        handoff_report(source, products, checkout, warnings, outcome: "express_stop", message: message, extra: extra)
      end

      # Never fires on --dry-run (a dry run creates a real checkout but never
      # attempts completion — auto-opening/notifying over a preview run would
      # be actively wrong), and never fires without a checkout_url to hand
      # off. Best-effort: a failed open or failed webhook POST never raises
      # out of #call (see CheckoutHandoff, Notifier), so the checkout itself
      # — created, or correctly escalated — stays the outcome of record
      # either way.
      #
      # The webhook body carries the report's own `message`, plus the store
      # and the shopper's query, so a Slack/Zapier relay can post it as-is
      # without a lookup back into this process.
      #
      # Also where docs/plans/handoff-reconcile.md Phase 1 records a pending
      # `settled_by: "shopper"` TransactionLog row (best-effort — a failed
      # write surfaces as a warning, never blocks the hand-off itself), and
      # where Phase 2's `precheck` spend mode suppresses auto-open when this
      # checkout's total would already exceed the buyer's own spend cap.
      def hand_off(checkout, reason:, source:, message:, warnings:)
        url = checkout_url_of(checkout)
        return nil if @dry_run || url.nil?

        over_cap = precheck_mode? && over_spend_cap?(checkout)
        record_pending_handoff(checkout, reason: reason)

        payload = handoff_notify_payload(checkout, url, reason: reason, source: source, message: message,
                                                        warnings: warnings, over_cap: over_cap)
        dispatch = over_cap ? { target: handoff_target.label, opened: false } : dispatch_to_target(url, payload)
        error = notifier.call(payload)
        finalize_handoff(url, dispatch, notified: notifier.enabled? && error.nil?, notify_error: error,
                                        over_cap: over_cap)
      end

      # Same payload for both `--notify-webhook` and `agent:<name>`
      # (docs/plans/buy-skill-and-local-browser.md Phase 5, decision 3): the
      # checkout URL plus the approved cart summary — items, qty (each
      # item's own `quantity`), total (`totals`) and store. Reused as-is
      # for #handoff_only_report with `checkout: {}` — no cart was ever
      # built there, so `checkout_id`/`totals`/`items` come back nil/empty,
      # never fabricated.
      def handoff_notify_payload(checkout, url, reason:, source:, message:, warnings:, over_cap:)
        payload = { event: "checkout_handoff", reason: reason, message: message, store: @uri.to_s,
                    query: @query, checkout_url: url, checkout_id: checkout["id"], source: source,
                    totals: checkout["totals"], items: checkout_items(checkout), warnings: warnings }
        over_cap ? payload.merge(over_cap: true) : payload
      end

      # docs/plans/buy-skill-and-local-browser.md Phase 5 — routes a
      # hand-off to whichever target `--handoff-target`/PORTAGE_HANDOFF_TARGET/
      # config.json resolved to. `payload` is only used by the `agent`
      # branch; building it unconditionally is cheap and keeps this method
      # a plain dispatch with no branching on whether it's needed.
      def dispatch_to_target(url, payload)
        case handoff_target.kind
        when "print" then { target: "print", opened: false }
        when "profile" then dispatch_to_profile(url)
        when "agent" then dispatch_to_agent(payload)
        else { target: "default", opened: CheckoutHandoff.new(auto_open: @auto_open).call(url) }
        end
      end

      # docs/plans/buy-skill-and-local-browser.md Phase 6: when this run
      # already has a Portage browser profile bridge attached (`Cli.
      # profile_webmcp_bridge`, only when `--handoff-target profile`
      # resolved and the profile was running), navigate that same browser
      # to the checkout URL — the cart was built there too, when the
      # WebMCP flow ran, or is about to be paid there for the first time,
      # for a native-UCP store. `#navigate` permits the URL's own host
      # first (the "plus its checkout host" half of the allowlist), so
      # this is never blocked by the allowlist itself; it's the one
      # deliberate Portage-initiated navigation the allowlist always lets
      # through. Any other bridge failure (the profile process died mid
      # run, a stale WebSocket) is reported rather than raised, same
      # posture as every other hand-off dispatch.
      def dispatch_to_profile(url)
        unless @webmcp_bridge.respond_to?(:navigate)
          return { target: "profile", opened: false,
                   message: "No Portage browser profile is attached — run `portage browser profile open` " \
                            "first, then retry with --handoff-target profile." }
        end

        @webmcp_bridge.navigate(url)
        { target: "profile", opened: true }
      rescue StandardError => e
        { target: "profile", opened: false, message: "Couldn't open the checkout in the Portage browser " \
                                                     "profile (#{e.message}) — showing the link instead." }
      end

      def dispatch_to_agent(payload)
        agent = handoff_agents.lookup(handoff_target.agent_name)
        unless agent
          return { target: handoff_target.label, opened: false, agent_delivered: false,
                   agent_error: "#{handoff_target.agent_name.inspect} isn't approved in " \
                                "~/.portage/config.json's handoff_agents — showing the link instead." }
        end

        error = agent.call(payload)
        { target: handoff_target.label, opened: false, agent_delivered: error.nil?, agent_error: error }
      end

      def finalize_handoff(url, dispatch, notified:, notify_error:, over_cap: false)
        result = { url: url, opened: dispatch[:opened], notified: notified, notify_error: notify_error,
                   handoff_target: dispatch[:target] }
        result[:agent_delivered] = dispatch[:agent_delivered] if dispatch.key?(:agent_delivered)
        result[:agent_error] = dispatch[:agent_error] if dispatch.key?(:agent_error)
        result[:target_message] = dispatch[:message] if dispatch[:message]
        over_cap ? result.merge(over_cap: true) : result
      end

      def handoff_target
        @handoff_target ||= HandoffTarget.new
      end

      def handoff_agents
        @handoff_agents ||= HandoffAgents.new
      end

      # Never raises: a record that can't be written is a warning on the
      # report (surfaced via @pending_handoff_warning, see #handoff_report),
      # not a reason to fail the hand-off itself — same posture as
      # #settle_transaction's own @unrecorded_warning.
      def record_pending_handoff(checkout, reason:)
        transaction_log.reserve(idempotency_key: handoff_transaction_key(checkout), checkout_id: checkout["id"],
                                shop: @uri.host, payment_token_ref: token_ref, amount: checkout_total(checkout),
                                currency: checkout["currency"], settled_by: "shopper", handoff_reason: reason,
                                store_url: @uri.to_s, expires_at: checkout["expires_at"])
      rescue StandardError => e
        @pending_handoff_warning = "Couldn't save this hand-off for later reconcile (#{e.message}) — " \
                                   "run `portage orders reconcile --checkout #{checkout['id']}` once fixed, " \
                                   "or it'll never be picked up automatically."
      end

      def handoff_transaction_key(checkout)
        "portage-buy:#{@uri.host}:#{checkout['id']}"
      end

      def precheck_mode?
        Portage::Cli::HandoffSpendMode.resolve == "precheck"
      end

      # Same PolicyGuard the buyer's own spend cap already goes through
      # (#decide_policy) — reused here so a hand-off that never reached
      # #decide_policy at all (escalation, permission_denied, no_payment_token,
      # checkout_mismatch) still gets the buyer a heads-up that finishing
      # this checkout by hand would blow the cap, before they do.
      def over_spend_cap?(checkout)
        Portage::Ucp::PolicyGuard.check!(amount: checkout_total(checkout), currency: checkout["currency"],
                                         merchant: @uri.host, token_ref: token_ref, transaction_log: transaction_log)
        false
      rescue Portage::Ucp::PolicyViolationError
        true
      end

      def notifier
        @notifier ||= Notifier.new(webhook_url: @notify_webhook)
      end

      # `continue_url` first, because on a real store it is the only field
      # that ever holds the checkout. This used to be
      # `links.find { |l| l["url"] }` on the reasoning that not every
      # backend's link entries name a type — but live UCP stores put nothing
      # *except* policy links in `links`: five third-party Shopify stores
      # checked 2026-09-22 returned `refund_policy`, `privacy_policy`,
      # `terms_of_service`, `shipping_policy`, `contact_information` and
      # nothing else, with the checkout at `continue_url` every time. So the
      # old "first link with a url" handed the shopper a refund policy on
      # every real store, `--auto-open` opened it, and `--notify-webhook`
      # posted it.
      #
      # The `links` fallback stays for backends whose checkout genuinely
      # lives there, but skips anything named as a policy or contact link:
      # for a hand-off, no URL is a better answer than the wrong one, since
      # the report and the message both then say there's nowhere to go
      # instead of pointing somewhere useless.
      def checkout_url_of(checkout)
        browser_link(checkout["continue_url"] || checkout_link_url(checkout))
      end

      # The shopper pays on this page, so it's never handed over as http.
      def browser_link(url)
        url.to_s.match?(/\Ahttp:/i) ? SecureUrl.parse(url).to_s : url
      rescue URI::Error
        nil
      end

      def checkout_link_url(checkout)
        Array(checkout["links"])
          .reject { |l| l["type"].to_s.match?(POLICY_LINK_TYPES) }
          .find { |l| l["url"] }&.fetch("url", nil)
      end

      def confirmed?
        @yes
      end

      # `warnings` here are #reconcile_checkout's mismatches, which a real
      # run of the same checkout stops on — so the report says so up front,
      # before anyone approves a quote for it.
      def dry_run_report(source, products, checkout, warnings = [], escalates: false)
        message = "Dry run — checkout created but not completed."
        message += " The store needs the shopper to finish this checkout, so a real run hands it off." if escalates
        extra = escalates ? { handoff_expected: true } : {}
        if warnings.any?
          message += " It doesn't match the request (#{warnings.join(' ')}), so a real purchase would stop " \
                     "with checkout_mismatch."
          extra[:checkout_mismatch] = true
        elsif (held = dry_run_check_hold(checkout))
          # Also a warning: `needs_approval` keeps those but replaces the message.
          warnings += [held]
          message += " #{held}"
          extra[:check_held] = true
        end
        checkout_report(source, products, checkout, outcome: "dry_run", warnings: warnings, message: message,
                                                    requested: requested_items, **extra)
      end

      # Checks run on a dry run too, flagging rather than stopping, like a
      # mismatch does. Most purchases end in a hand-off that never reaches
      # #held_report, so this is where the shopper hears about those stores.
      def dry_run_check_hold(checkout)
        verdict = decide_checks(checkout, [], stage: "dry_run")
        check_held_message(verdict) if verdict && !verdict[:proceed]
      end

      def confirmation_needed_report(source, products, checkout, warnings = [])
        checkout_report(source, products, checkout, outcome: "needs_confirmation", warnings: warnings,
                                                    message: "Checkout ready — pass --yes to confirm the purchase.")
      end

      # Flattens the parts of a Checkout wire hash a CLI caller actually
      # wants to see (id/status/totals) onto the report, rather than nesting
      # the raw hash under a key that'd collide with the boolean `checkout:`
      # field the output struct already reserves (§ output shape). `items:`
      # is what the checkout actually holds; `products:` is only what the
      # search returned, most of which was never bought.
      def checkout_report(source, products, checkout, outcome:, message:, checkout_url: nil, handoff: nil,
                          warnings: [], **extra)
        build_report(source: source, outcome: outcome, browse: true, checkout: true, products: products,
                     message: message, checkout_url: checkout_url, checkout_id: checkout["id"],
                     checkout_status: checkout["status"], currency: checkout["currency"],
                     totals: checkout["totals"], items: checkout_items(checkout), handoff: handoff,
                     warnings: warnings, decisions: @decisions.dup, **extra)
      end

      # A store's checkout with every part in the shape the rest of this
      # class reads. A malformed one must never raise: after payment that
      # would hide a purchase from the person who made it. A line that can't
      # be read is kept, empty, so it still counts as one nobody asked for.
      def readable_checkout(checkout)
        return {} unless checkout.is_a?(Hash)

        lists = checkout.slice("totals", "links", "messages").transform_values { |list| [list].flatten.grep(Hash) }
        lists["line_items"] = readable_lines(checkout["line_items"]) if checkout["line_items"]
        lists["currency"] = nil unless checkout["currency"].is_a?(String)
        lists["order"] = nil unless checkout["order"].is_a?(Hash)
        checkout.merge(lists)
      end

      def readable_lines(lines)
        [lines].flatten.map do |line|
          line = {} unless line.is_a?(Hash)
          line.merge("item" => line["item"].is_a?(Hash) ? line["item"] : {})
        end
      end

      def checkout_items(checkout)
        Array(checkout["line_items"]).map do |line|
          { id: line.dig("item", "id"), title: line.dig("item", "title"), quantity: line["quantity"] }
        end
      end

      def safe_search(session)
        CatalogProducts.from(session.search_catalog(query: @query, limit: 10, context: buyer_context,
                                                    meta: agent_meta))
      end

      # A real store resolves which market — and so which inventory and
      # prices — a call is scoped to from this (see
      # Portage::Cli::BuyerContext). The loopback/stdio transports drop it.
      def buyer_context
        @buyer_context ||= BuyerContext.from_env.tap do |ctx|
          next unless ctx.empty?

          # See BuyerContext's own comment: a live Shopify store scoped a
          # cart to no market and dropped every line item with no context at
          # all, reporting `merchandise_out_of_stock` for products its own
          # search just returned. That failure mode looks like a store bug
          # from the report alone — this names the likely cause up front.
          warn "portage: no buyer context set (#{BuyerContext::ENV_VARS.values.join(', ')}) — some stores " \
               "drop line items or misprice without one. Set at least PORTAGE_SHIP_COUNTRY."
        end
      end

      # Real UCP servers fetch this URL to verify the caller's identity
      # before answering any call (see Transports::Http) — the own-store
      # loopback path ignores it harmlessly, so it's cheapest to always pass
      # it rather than branch on which transport `session` happens to be.
      def agent_meta
        { agent_profile: AgentProfileUrl.resolve }
      end

      # --- Homepage fetch (used by both the manifest-not-found path and the
      # catalog-only-native adapter-checkout-fallback path) ---

      def fetch_homepage(uri, limit = REDIRECT_LIMIT)
        HomepageFetch.call(uri, limit: limit)
      end

      def dead_end
        build_report(source: "none", outcome: "dead_end", browse: false, checkout: false,
                     message: "No automated path — visit #{@uri} yourself.")
      end

      def build_report(**fields)
        { url: @uri.to_s, checkout_url: nil, products: [], warnings: [] }.merge(fields)
      end
    end
  end
end
