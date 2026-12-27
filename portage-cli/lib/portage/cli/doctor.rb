require "portage/ucp"
require "uri"
require_relative "confidence_check"
require_relative "checks"
require_relative "user_agent"
require_relative "proxy_settings"
require_relative "shipping_profile"
require_relative "dot_env"
require_relative "search_backends"
require_relative "agent_profile_url"
require_relative "index"
require_relative "handoff_target"
require_relative "handoff_only"
require_relative "offer_sources"

module Portage
  module Cli
    # `portage doctor` — sanity-checks a seller's Portage::Ucp setup for the
    # footguns nothing else catches automatically: an authenticator/rate
    # limiter left at their fail-safe default (Configuration#initialize),
    # no signing keys or payment handlers configured, and (when an adapter
    # class is given) a capability that's only half-implemented — one action
    # overridden, its siblings still raising Adapter's NotImplementedError.
    # Runs against whatever `Portage::Ucp.configuration` looks like in this
    # process, so a host app passes `--require` to load its own initializer
    # first (Rails: `--require ./config/environment`).
    class Doctor
      POST_QUANTUM_GROUP = "X25519MLKEM768".freeze

      # `level` is "warning" (something to fix; any one makes doctor exit 1)
      # or "info" (a report, e.g. how portage was installed). `details` is
      # structured data for `--json`; `to_h` drops it when there is none.
      Finding = Struct.new(:check, :message, :level, :details, keyword_init: true) do
        def initialize(level: "warning", **) = super
        def warning? = level == "warning"
        def to_h = super.compact
      end

      SELLER_CHECKS = "authenticator, rate limiter, signing keys, payment handlers".freeze

      # @param seller [Boolean] run the seller-side checks against
      #   Portage::Ucp.configuration. `portage doctor` passes true only when
      #   --require or --adapter loaded a seller's setup: in a bare shopper
      #   process that configuration is always the unconfigured default, so
      #   those four warnings were noise on every fresh install.
      def initialize(adapter_class: nil, proxy_settings: ProxySettings.new, install_doctor: InstallDoctor.new,
                     seller: true, dot_env_path: DotEnv.loaded_path, index_stores: Index::Store.new,
                     index_products: Index::ProductStore.new, known_cache: Index::KnownCache.new,
                     index_database: Index::Database.new(path: Index::Database.path_for(Index::Store::PATH)))
        @adapter_class = adapter_class
        @proxy_settings = proxy_settings
        @install_doctor = install_doctor
        @seller = seller
        @dot_env_path = dot_env_path
        @index_stores = index_stores
        @index_products = index_products
        @known_cache = known_cache
        @index_database = index_database
      end

      # `portage setup` always offers its wizard on a TTY; a bare `portage
      # doctor`/`configure` only offers it once, on a fresh install, rather
      # than on every run of someone who's already configured most of this
      # (docs/plans/buy-skill-and-local-browser.md Phase 4). Conservative on
      # purpose: true only when *all three* of the foundational settings —
      # no `.env` file was loaded, no shipping address, no policy at all —
      # are still untouched. Running `portage index build`/`browser import`
      # without ever touching shipping/policy still counts as "nothing
      # configured" here; those are the wizard's own later, opt-in steps,
      # not what decides whether it's worth offering in the first place.
      def nothing_configured?
        @dot_env_path.nil? && ShippingProfile.from_env.nil? && Portage::Ucp::Policy.load.to_h.empty?
      end

      def call
        [
          *@install_doctor.findings,
          dot_env_finding,
          *seller_findings,
          decision_backend_finding, checks_finding,
          search_backend_finding, google_search_finding, store_checks_finding,
          agent_profile_finding,
          index_finding,
          handoff_finding, retailer_offer_sources_finding,
          user_agent_finding,
          shipping_finding,
          proxy_finding, post_quantum_finding,
          *proxy_doctor_findings,
          *capability_findings
        ].compact
      end

      private

      def config = Portage::Ucp.configuration

      def seller_findings
        return [authenticator_finding, rate_limiter_finding, signing_keys_finding, payment_handlers_finding] if @seller

        [Finding.new(check: "seller", level: "info",
                     message: "Seller checks (#{SELLER_CHECKS}) skipped — pass --require with your app's " \
                              "initializer, or --adapter, to run them.")]
      end

      # Which env file DotEnv loaded, and a warning when it's readable by
      # other users: it's where store credentials and payment tokens end up.
      def dot_env_finding
        return unless @dot_env_path

        mode = File.stat(@dot_env_path).mode & 0o777
        details = { path: @dot_env_path, mode: format("%o", mode) }
        return Finding.new(check: "env_file", level: "info", message: "Loaded #{@dot_env_path}", details: details) \
          if mode.nobits?(0o077)

        Finding.new(check: "env_file", details: details,
                    message: "#{@dot_env_path} is readable by other users (mode #{details[:mode]}) and may hold " \
                             "credentials — run `chmod 600 #{@dot_env_path}`.")
      rescue SystemCallError
        nil
      end

      def authenticator_finding
        return unless config.authenticator.is_a?(Portage::Ucp::UnconfiguredAuthenticator)

        Finding.new(check: "authenticator",
                    message: "UnconfiguredAuthenticator is still in place — every mutating capability " \
                             "call is rejected. Set config.authenticator.")
      end

      def rate_limiter_finding
        return unless config.rate_limiter.is_a?(Portage::Ucp::NullRateLimiter)

        Finding.new(check: "rate_limiter",
                    message: "NullRateLimiter is still in place — no rate limiting is applied. " \
                             "Set config.rate_limiter if that's not intentional.")
      end

      def signing_keys_finding
        return unless Array(config.signing_keys).empty?

        Finding.new(check: "signing_keys", message: "No signing_keys configured — the manifest ships unsigned.")
      end

      # The confidence gate's backend, checked only once one is selected
      # (PORTAGE_DECISION_BACKEND): the gate is off by default, and a
      # missing key for a backend nobody chose is noise. Once one is
      # selected, anything short of ready holds every `--yes` purchase, so
      # it's flagged here rather than first surfacing mid-checkout. Covers
      # the gem not being installed, an unknown backend name, a missing
      # JEV_API_KEY, a missing Laya bridge, and a bad PORTAGE_MIN_CONFIDENCE.
      def decision_backend_finding
        problem = ConfidenceCheck.new.configuration_problem
        problem && Finding.new(check: "decision_backend",
                               message: "#{problem} — until then every `portage buy --yes` is held for the shopper.")
      rescue ArgumentError => e
        Finding.new(check: "decision_backend", message: e.message)
      end

      def checks_finding
        problem = Checks.new.configuration_problem
        problem && Finding.new(check: "checks", message: "~/.portage/config.json checks: #{problem}.")
      end

      # `portage buy`/`portage find` with no URL/--store depend on a search
      # backend to name candidate stores in the first place. Every install
      # gets DuckDuckGo's free Instant Answer API for free, but it only
      # resolves *entity* queries ("burton snowboards" → burton.com) — an
      # open-ended query ("coffee", "iphone", "screens") comes back empty
      # every time, regardless of what any store actually stocks (see
      # SearchBackends::DuckDuckGo). That's easy to mistake for "find is
      # broken" rather than "no real web search is configured", so this
      # flags it up front rather than letting every URL-less search rediscover
      # it one confusing empty result at a time.
      def search_backend_finding
        return if SearchBackends::Allowlist.new.available?

        backends = SearchBackends.default
        return unless SearchBackends.only_duckduckgo?(backends)

        Finding.new(check: "search_backend", level: "info",
                    message: "Only DuckDuckGo's free Instant Answer API is active for `portage find`/" \
                             "`portage buy` without a URL — it resolves specific brand/product names, not " \
                             "open-ended search terms. Set BRAVE_SEARCH_API_KEY or EXA_API_KEY for " \
                             "real web search, or list known stores in " \
                             "~/.portage/stores.yml.")
      end

      def google_search_finding
        notice = SearchBackends::GoogleCse.new.ending_notice
        notice && Finding.new(check: "google_search", level: "info", message: notice)
      end

      # Post-quantum key exchange stops recorded traffic being read by a
      # future quantum computer. OpenSSL 3.5+ offers it first on every
      # connection and falls back when a store can't, so there is nothing to
      # switch on: either this OpenSSL has it or it doesn't.
      def post_quantum_finding
        OpenSSL::SSL::SSLContext.new.ecdh_curves = POST_QUANTUM_GROUP
        Finding.new(check: "post_quantum", level: "info", details: { supported: true },
                    message: "Connections use post-quantum key exchange (#{POST_QUANTUM_GROUP}) with every store " \
                             "that supports it.")
      rescue OpenSSL::SSL::SSLError
        Finding.new(check: "post_quantum", level: "info", details: { supported: false },
                    message: "#{OpenSSL::OPENSSL_LIBRARY_VERSION} has no post-quantum key exchange. Connections are " \
                             "still encrypted as usual. A Ruby built with OpenSSL 3.5 or newer turns it on.")
      end

      # How an agent learns, on a fresh install or after an upgrade, that
      # `check` and a dry run report on the store (StoreSignals), and which
      # optional keys would add to it.
      def store_checks_finding
        keys = SetupWizard::Steps::StoreChecks::FIELDS.keys
        missing = keys.select { |key| ENV.fetch(key, "").empty? }
        optional = " Optional keys not set: #{missing.join(', ')} (`portage setup` asks for them)." if missing.any?
        Finding.new(check: "store_checks", level: "info", details: { set: keys - missing, missing: missing },
                    message: "`portage check` and `portage buy --dry-run` report on the store itself in " \
                             "`store_signals`: domain age, lookalike name, returns policy, buyer protection, " \
                             "outdated software, and reviews with a key.#{optional}")
      end

      # `find`/`buy`/OfferSources::ShopifyCatalog need
      # `meta.ucp-agent.profile` on every catalog/cart/checkout call
      # (Transports::Http#wire_meta) — PORTAGE_AGENT_PROFILE names it, and
      # AgentProfileUrl falls back to the repo's own published profile
      # (docs/agent-profile.md) so a fresh install without one set still
      # works well enough to try. Always info, never a warning — the
      # fallback isn't broken, just worth knowing about before a real
      # deployment.
      def agent_profile_finding
        url = AgentProfileUrl.resolve
        return Finding.new(check: "agent_profile", level: "info", message: "Agent profile: #{url}") \
          unless ENV.fetch("PORTAGE_AGENT_PROFILE", nil).to_s.strip.empty?

        Finding.new(check: "agent_profile", level: "info",
                    message: "PORTAGE_AGENT_PROFILE not set — falling back to the repo's own published " \
                             "profile (#{url}). Run `portage generate agent-profile` and set " \
                             "PORTAGE_AGENT_PROFILE to your own for production use.")
      end

      # `portage index build/refresh` (Phase 2b) writes ~/.portage/index/
      # {stores,products}.json — always info, never a warning: a fresh
      # install with no index still works, `find` just has less to route
      # by than one that's run `portage index build`.
      #
      # Also one of Phase 2c's three refresh triggers: this refreshes the
      # known-stores cache (Index::KnownCache) whenever it's stale (more
      # than 7 days old, which a missing cache counts as too), so a
      # long-running install's cache doesn't just sit there getting older
      # every time `find` happens not to trigger the lazy first-run fetch.
      # One short-timeout GET per file, swallowed on any failure exactly
      # like KnownCache's own #refresh! — this never turns doctor into a
      # warning, just a report of whatever the fetch (or its absence)
      # leaves behind.
      def index_finding
        refresh_known_cache_if_stale
        first = @index_stores.exists? ? index_message : no_index_message
        database = @index_database.info
        Finding.new(check: "index", level: "info", details: { database: database },
                    message: [first, database_message(database), known_cache_message].join("\n"))
      end

      def no_index_message
        "No local index yet — `portage index add URL` gives `find` a store to search on top of web search, " \
          "and `portage index build` adds the ones in stores.yml."
      end

      def database_message(info)
        "Index database: #{info[:path]} (#{info[:stores]} store row(s), #{info[:products]} product row(s), " \
          "FTS5 #{info[:fts5] ? 'available' : 'not available'})."
      end

      def refresh_known_cache_if_stale
        @known_cache.refresh! if @known_cache.stale?
      rescue StandardError
        nil
      end

      # Phase 7: which of the five retailer OfferSources are on. Always
      # info — every one of them is opt-in by design, and `find` behaves
      # identically with none configured. Every one of these still ends in
      # hand-off no matter how many are enabled, so this finding says that
      # plainly rather than implying more keys means more automation.
      def retailer_offer_sources_finding
        on = OfferSources.retailers.select(&:available?).map(&:name)
        message = if on.empty?
                    no_retailer_offer_sources_message
                  else
                    "Retailer offer sources active: #{on.join(', ')}. Every one still ends in hand-off; " \
                      "none can complete a purchase."
                  end
        Finding.new(check: "retailer_offer_sources", level: "info", details: { active: on }, message: message)
      end

      def no_retailer_offer_sources_message
        "No retailer offer sources configured (Walmart, eBay, Best Buy, Etsy, Amazon) — run `portage " \
          "setup` to add keys. Every one still ends in hand-off; none can complete a purchase."
      end

      def index_message
        age = @index_stores.oldest_verified_age
        staleness = age ? "oldest entry verified #{age / 86_400} day(s) ago" : "no entries verified yet"
        "Local index: #{@index_stores.all.length} store(s), #{@index_products.all.length} product(s) " \
          "(#{staleness}). Run `portage index refresh` to re-verify entries older than 7 days."
      end

      def known_cache_message
        unless @known_cache.exists?
          return "Known-stores list (fetched from the repo, docs/plans/buy-skill-and-local-browser.md " \
                 "Phase 2c): not fetched yet — offline, or the first fetch hasn't run."
        end

        age = @known_cache.age
        days = age ? age / 86_400 : "?"
        "Known-stores list: #{@known_cache.stores.length} store(s), #{@known_cache.products.length} " \
          "product(s), fetched #{days} day(s) ago."
      end

      # docs/plans/buy-skill-and-local-browser.md Phase 5 — always info:
      # both the current hand-off target and the hand-off-only host list are
      # legitimate to leave at their defaults. The disclaimer runs here as
      # well as on every `handoff_only` buy report and the `buy` skill's own
      # reference doc (decision 5).
      def handoff_finding
        target = HandoffTarget.new
        hosts = HandoffOnly.new.hosts
        Finding.new(check: "handoff", level: "info", details: { target: target.label, handoff_only_hosts: hosts },
                    message: "Hand-off target: #{target.label}. Hand-off-only hosts (#{hosts.length}): " \
                             "#{hosts.join(', ')}. #{HandoffOnly::LEGAL_NOTICE}")
      end

      # PORTAGE_USER_AGENT / config.json's "user_agent" (UserAgent) is sent
      # as-is on every outbound request. Net::HTTP raises ArgumentError on a
      # header value containing CR/LF rather than send it, so a bad override
      # would otherwise surface for the first time mid-checkout instead of
      # here.
      def user_agent_finding
        value = Portage::Cli::UserAgent.value
        return unless value =~ /[\r\n]/

        Finding.new(check: "user_agent",
                    message: "Configured User-Agent (PORTAGE_USER_AGENT or user_agent in " \
                             "~/.portage/config.json) contains a newline — every outbound request will " \
                             "raise instead of sending.")
      end

      # PORTAGE_SHIP_* (ShippingProfile, BuyerContext) has two jobs, and both
      # fail quietly: with no complete address an own-store checkout goes
      # out with no shipping destination, and with no PORTAGE_SHIP_COUNTRY a
      # native UCP store gets no buyer context, so a live Shopify store
      # builds a cart in no market and reports in-stock items as
      # `merchandise_out_of_stock` (docs/ucp-tool-gating-investigation.md).
      def shipping_finding
        missing = ShippingProfile::REQUIRED.map { |key| ShippingProfile::ENV_VARS.fetch(key) }
                                           .select { |var| ENV[var].to_s.empty? }
        return if missing.empty?

        Finding.new(check: "shipping", message: "#{shipping_gap(missing)} Set them in ~/.portage/.env " \
                                                "(.env.example lists every variable) or your shell.")
      end

      def shipping_gap(missing)
        country = ShippingProfile::ENV_VARS.fetch(:address_country)
        gap = if missing.length == ShippingProfile::REQUIRED.length
                "No shipping address set (#{missing.join(', ')})."
              else
                "Shipping address incomplete: missing #{missing.join(', ')}, and a partial address is " \
                  "treated as none."
              end
        gap += " `portage buy` sends no shipping destination to your own store's checkout"
        return "#{gap}." unless missing.include?(country)

        "#{gap}, and without #{country} a native UCP store (e.g. Shopify) gets no market to price in " \
          "and can report in-stock items as out of stock."
      end

      # The env proxy Support::Connection and Faraday both use for anything
      # `--proxy*`/config.json doesn't route: https_proxy for an https://
      # target, http_proxy for an http:// one, neither covering the other.
      # Nearly every store is https, so http_proxy alone gets its own hint.
      def proxy_finding
        https = env_proxy("https")
        http = env_proxy("http")
        return unless https || http

        parts = [https || "https:// requests go direct: set https_proxy to proxy them, http_proxy doesn't cover them",
                 http].compact
        Finding.new(check: "proxy", message: "#{parts.join('; ')}#{no_proxy_suffix}.")
      end

      # Lowercase wins and an empty value counts as unset, as in
      # Support::Connection.
      def env_proxy(scheme)
        name = ["#{scheme}_proxy", "#{scheme.upcase}_PROXY"].find { |key| !ENV[key].to_s.empty? }
        name && "#{scheme}:// requests proxy through #{redact_proxy_url(ENV.fetch(name))} (from #{name})"
      end

      def no_proxy_suffix
        no_proxy = ENV["no_proxy"] || ENV.fetch("NO_PROXY", nil)
        no_proxy ? "; no_proxy=#{no_proxy}" : ""
      end

      # `http://***@host:port` — never the real credentials (see the plan's
      # "Credentials stay safe" constraint).
      def redact_proxy_url(url)
        uri = URI.parse(url.include?("://") ? url : "http://#{url}")
        userinfo = uri.userinfo ? "***@" : ""
        port = uri.port ? ":#{uri.port}" : ""
        "#{uri.scheme}://#{userinfo}#{uri.host}#{port}"
      rescue URI::InvalidURIError
        "(unparseable proxy URL)"
      end

      # Phase 2's own checks against whatever ProxySettings resolved
      # (flags/env/config.json), kept separate from proxy_finding above —
      # see ProxyDoctor's own comment for why the two don't merge.
      def proxy_doctor_findings
        ProxyDoctor.new(proxy_settings: @proxy_settings).findings
      end

      def payment_handlers_finding
        return unless Array(config.payment_handlers).empty?

        Finding.new(check: "payment_handlers",
                    message: "No payment_handlers configured — buyers can't complete a " \
                             "payment-enrolled checkout.")
      end

      # Only action-based capabilities (predicate-based ones like discount/
      # fulfillment need a live instance to call their predicate method, and
      # doctor never instantiates an arbitrary adapter — it may need real
      # credentials to construct).
      def capability_findings
        return [] unless @adapter_class

        Portage::Ucp::Capabilities::ALL.filter_map { |capability| partial_capability_finding(capability) }
      end

      def partial_capability_finding(capability)
        return if capability.actions.nil? || capability.actions.empty?

        overridden = capability.actions.values.select { |method_name| overridden?(method_name) }
        return if overridden.empty? || overridden.length == capability.actions.length

        Finding.new(check: "capability:#{capability.name}",
                    message: "#{capability.name} implements #{overridden.length}/#{capability.actions.length} " \
                             "actions (#{overridden.join(', ')}) — the rest still raise NotImplementedError.")
      end

      def overridden?(method_name)
        @adapter_class.instance_method(method_name).owner != Portage::Ucp::Adapter
      end
    end
  end
end

# Loaded after Doctor closes — ProxyDoctor calls Doctor::Finding.new, so
# Doctor has to exist first (this file requires proxy_settings, not
# proxy_doctor, at the top for exactly this reason).
require_relative "proxy_doctor"
require_relative "install_doctor"
