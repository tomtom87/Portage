require "fileutils"
require "json"
require "uri"
require_relative "search_backends"
require_relative "secure_url"

module Portage
  module Cli
    # Remembers who a UCP store's checkout pays, and says when that changes:
    # its checkout server and its shop and gateway account ids, all from its
    # public manifest. Unlike an IP address or a certificate, which big
    # stores change all the time, these stay put until the money would go
    # somewhere else, as after a hijacked domain.
    #
    # The first look is taken on trust; the https certificate is what
    # vouches for the store then.
    class StorePayee
      PATH = File.join(Dir.home, ".portage", "store-payees.json").freeze
      ACCOUNT_KEY = /\A(shop|merchant|account|gateway_?merchant)_?id\z/i
      # A change keeps being reported this long, not just on the first run.
      REPORT_SECONDS = 30 * 86_400

      def initialize(path: PATH, now: Time.now)
        @path = path
        @now = now.to_i
      end

      # @return [Hash] `status` (`first_seen`, `same`, `changed`, `unknown`,
      #   or `missing` for a store that was readable before) and, when
      #   changed, `changes`: `[{ what:, was:, now: }]`.
      def call(url)
        origin = URI.join(SecureUrl.parse(url).to_s, "/")
        current = payees(SearchBackends.get_json(URI.join(origin, "/.well-known/ucp"), route: :store))
        host = origin.host.downcase.delete_prefix("www.")
        return { status: read.key?(host) ? "missing" : "unknown" } if current.empty?

        compare(host, current)
      end

      private

      def compare(host, current)
        store = read
        known = known_in(store, host)
        fresh = changes(known["payees"], current)
        entry = known.merge("payees" => known["payees"].merge(current))
        entry = entry.merge("changes" => fresh, "changed_at" => @now) if fresh.any?
        write(store.merge(host => entry))
        return { status: "first_seen" } if known["payees"].empty?

        return { status: "same" } if @now - entry["changed_at"].to_i > REPORT_SECONDS

        { status: "changed", changes: entry["changes"].map { |change| change.transform_keys(&:to_sym) } }
      end

      def known_in(store, host)
        entry = store[host]
        entry.is_a?(Hash) && entry["payees"].is_a?(Hash) ? entry : { "payees" => {} }
      end

      # Something new or gone isn't a change of payee: stores add and drop
      # payment methods.
      def changes(known, current)
        current.filter_map do |what, now|
          { "what" => what, "was" => known[what], "now" => now } if known.fetch(what, now) != now
        end
      end

      # `{ "dev.ucp.shopping server" => host, "dev.shopify.shop_pay shop_id" => id }`
      def payees(manifest)
        ucp = manifest.is_a?(Hash) ? manifest["ucp"] || manifest : {}
        return {} unless ucp.is_a?(Hash)

        servers(ucp["services"]).merge(accounts(ucp["payment_handlers"]))
      end

      def servers(services)
        return {} unless services.is_a?(Hash)

        services.each_with_object({}) do |(name, entries), found|
          hosts = [entries].flatten.filter_map { |entry| host_of(entry["endpoint"]) if entry.is_a?(Hash) }
          found["#{name} server"] = hosts.uniq.sort.join(", ") if hosts.any?
        end
      end

      def host_of(endpoint)
        URI(endpoint.to_s).host
      rescue URI::Error
        nil
      end

      # Every value, sorted: one more account beside the usual one is a
      # change, the same ones in another order aren't.
      def accounts(handlers)
        return {} unless handlers.is_a?(Hash)

        handlers.each_with_object({}) do |(name, config), found|
          ids = leaves(config).select { |key, _value| key.match?(ACCOUNT_KEY) }.group_by(&:first)
          ids.each { |key, pairs| found["#{name} #{key}"] = pairs.map { |pair| pair.last.to_s }.uniq.sort.join(", ") }
        end
      end

      # Every `[key, value]` at any depth.
      def leaves(node)
        case node
        when Array then node.flat_map { |entry| leaves(entry) }
        when Hash then node.flat_map { |key, value| value.is_a?(Enumerable) ? leaves(value) : [[key, value]] }
        else []
        end
      end

      def read
        parsed = File.exist?(@path) ? JSON.parse(File.read(@path)) : {}
        parsed.is_a?(Hash) ? parsed : {}
      rescue JSON::ParserError, SystemCallError
        {}
      end

      def write(store)
        FileUtils.mkdir_p(File.dirname(@path))
        File.write("#{@path}.#{Process.pid}", JSON.generate(store))
        File.rename("#{@path}.#{Process.pid}", @path)
      rescue SystemCallError
        nil
      end
    end
  end
end
