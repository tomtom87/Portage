require_relative "offer_sources"
require_relative "store_text"

module Portage
  module Cli
    # Reads what a `find` brought back for one price watch, and says whether
    # the price is right. Offers are the store's own words, so any part may be
    # missing or the wrong type.
    module WatchVerdict
      module_function

      # @param watch [Hash] a saved watch (see Watches).
      # @param report [Hash] Find's report.
      # @return [Hash] outcome:, and amount:, offer: and message: where known.
      def call(watch, report)
        found = report[:offers].filter_map { |offer| price_in(offer, watch["product_id"]) }
        return missing(watch, report) if found.empty?

        priced = found.select { |price| price[:amount]&.positive? }
        priced.empty? ? { outcome: "no_price" } : compare(watch, priced)
      end

      def compare(watch, priced)
        same = priced.select { |price| price[:currency].to_s.casecmp?(watch["currency"]) }
        return other_currency(priced.first) if same.empty?

        cheapest(same.select { |price| price[:in_stock] }, watch["target"])
      end

      def cheapest(prices, target)
        best = prices.min_by { |price| price[:amount] } or return { outcome: "out_of_stock" }
        { outcome: best[:amount] <= target ? "hit" : "above_target", amount: best[:amount], offer: best[:offer] }
      end

      def missing(watch, report)
        silent = watch["store"] && report[:stores].empty?
        { outcome: silent ? "store_unavailable" : "not_found", message: StoreText.line(report[:message]) }
      end

      def other_currency(price)
        { outcome: "other_currency",
          message: "Priced in #{StoreText.line(price[:currency]) || 'an unnamed currency'}. Portage doesn't convert." }
      end

      # The offer's own price, or that of the one size (variant) watched.
      # @return [Hash, nil] nil when the offer isn't the watched item.
      def price_in(offer, wanted)
        variants = Array(hash(offer[:product])["variants"]).grep(Hash)
        if wanted.nil? || offer[:product_id] == wanted
          return { offer: offer, amount: offer[:amount], currency: offer[:currency],
                   in_stock: variants.empty? || variants.any? { |variant| in_stock?(variant) } }
        end

        variant = variants.find { |candidate| candidate["id"] == wanted } or return
        amount, currency = OfferSources.usable_price(*hash(variant["price"]).values_at("amount", "currency"))
        { offer: offer, amount: amount, currency: currency, in_stock: in_stock?(variant) }
      end

      def in_stock?(variant) = hash(variant["availability"])["available"] != false
      def hash(value) = value.is_a?(Hash) ? value : {}
    end
  end
end
