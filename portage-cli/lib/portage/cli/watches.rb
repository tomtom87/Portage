require "json"
require "fileutils"
require "securerandom"
require "portage/ucp"
require_relative "find"
require_relative "handoff_host"
require_relative "store_text"

module Portage
  module Cli
    # The shopper's price watches (`portage watch`), in
    # ~/.portage/watches.json. A watch is only a note of what to look for and
    # the price wanted: PriceWatch does the looking, and nothing here or there
    # buys, quotes or approves.
    #
    # A file this can't read raises rather than counting as empty, or the next
    # `watch add` would write over every watch in it.
    class Watches
      PATH = File.join(Dir.home, ".portage", "watches.json").freeze
      MAX_WATCHES = 50
      # Plain digits only: BigDecimal reads "1e999999999" too, and would then
      # try to build that number.
      TARGET_FORMAT = /\A\d{1,12}(\.\d{1,4})?\z/
      CURRENCY_FORMAT = /\A[A-Z]{3}\z/

      # Something the person asked for can't be done; the message says why.
      class Error < StandardError; end

      def initialize(path: PATH, now: Time.now)
        @path = path
        @now = now.to_i
      end

      # @param target [String] major units of `currency`, as typed.
      # @param product_id [String, nil] a product, or one size of it (a
      #   variant id). Needs `store`: ids mean nothing across stores.
      # @return [Hash] the saved watch.
      def add(query:, target:, currency:, store: nil, product_id: nil)
        currency = currency_code(currency)
        watch = { "id" => "w_#{SecureRandom.hex(4)}", "query" => query_text(query), "store" => store_origin(store),
                  "product_id" => StoreText.line(product_id), "target" => target_minor(target, currency),
                  "currency" => currency, "status" => "active", "misses" => 0, "created_at" => @now }
        raise Error, "--product-id needs --store: a product id only means something at its own store." if
          watch["product_id"] && !watch["store"]

        change do |watches|
          raise Error, "You already have #{MAX_WATCHES} watches. Remove one first." if watches.length >= MAX_WATCHES

          watches << watch
        end
        watch
      end

      def all = File.exist?(@path) ? locked(File::LOCK_SH) { |file| read(file) } : []

      # @return [Hash, nil] the removed watch.
      def remove(id)
        removed = nil
        change { |watches| removed = watches.find { |watch| watch["id"] == id } and watches.delete(removed) }
        removed
      end

      # Saves what a check found. A watch removed while the store was being
      # asked stays removed.
      def update(id, fields)
        change { |watches| watches.find { |watch| watch["id"] == id }&.merge!(fields) }
      end

      private

      def query_text(query)
        StoreText.line(query) or raise Error, "Say what to watch: --query \"...\", or --offer REF from `portage find`."
      end

      def currency_code(currency)
        code = StoreText.line(currency).to_s.upcase
        return code if code.match?(CURRENCY_FORMAT)

        raise Error, "--currency must be a three-letter code such as USD."
      end

      def target_minor(target, currency)
        text = StoreText.line(target).to_s
        raise Error, "--target must be a price such as 45 or 45.50." unless text.match?(TARGET_FORMAT)

        minor = Portage::Ucp::Support::Amounts.decimal_to_minor(text, currency)
        minor.positive? ? minor : raise(Error, "--target must be more than zero in #{currency}.")
      end

      def store_origin(store)
        return if store.nil?

        origin = Find.store_origin(StoreText.line(store)) or raise Error, "--store needs an http(s) store URL."
        host = URI.parse(origin).host
        raise Error, "Portage never contacts #{host}, so it can't watch a price there." if HandoffHost.restricted?(host)

        origin
      end

      def change
        locked(File::LOCK_EX) do |file|
          watches = read(file)
          result = yield(watches)
          # Before emptying the file: if this raises, the old one is still whole.
          saved = JSON.pretty_generate({ "watches" => watches })
          file.rewind
          file.truncate(0)
          file.write(saved)
          file.flush
          result
        end
      rescue JSON::GeneratorError # an edited file held a number JSON can't write back
        raise_damaged
      end

      def locked(mode)
        FileUtils.mkdir_p(File.dirname(@path))
        File.open(@path, File::RDWR | File::CREAT, 0o600) do |file|
          file.flock(mode)
          yield file
        end
      rescue SystemCallError => e
        raise Error, "Can't use #{@path}: #{e.message}"
      end

      def read(file)
        raw = file.read
        return [] if raw.empty?

        watches = parse(raw)
        watches.is_a?(Array) && watches.all? { |watch| valid?(watch) } ? watches : raise_damaged
      end

      # JSON.parse takes invalid UTF-8 that JSON.generate then refuses.
      def parse(raw)
        parsed = JSON.parse(raw) if raw.valid_encoding?
        parsed["watches"] if parsed.is_a?(Hash)
      rescue JSON::ParserError
        nil
      end

      def raise_damaged
        raise Error, "#{@path} is damaged, so Portage left it alone. Fix it, or delete it to start again."
      end

      FIELD_TYPES = { "id" => [String], "query" => [String], "currency" => [String], "status" => [String],
                      "target" => [Integer], "misses" => [Integer], "store" => [String, NilClass],
                      "product_id" => [String, NilClass], "checked_at" => [Integer, NilClass],
                      "last_amount" => [Integer, NilClass] }.freeze
      private_constant :FIELD_TYPES

      def valid?(watch)
        watch.is_a?(Hash) && FIELD_TYPES.all? { |name, types| types.include?(watch[name].class) }
      end
    end
  end
end
