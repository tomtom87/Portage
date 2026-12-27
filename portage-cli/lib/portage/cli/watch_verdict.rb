require_relative "offer_sources"
require_relative "relevance"
require_relative "store_text"

module Portage
  module Cli
    # Reads what a `find` brought back for one price watch, and says whether
    # the price is right. Offers are the store's own words, so any part may be
    # missing or the wrong type.
    module WatchVerdict
      NO_FULL_MATCH = "Found offers, but none whose name has every word of this search. Watch fewer words, " \
                      "or one item with --offer.".freeze

      module_function

      # @param watch [Hash] a saved watch (see Watches).
      # @param report [Hash] Find's report.
      # @return [Hash] outcome:, and amount:, offer: and message: where known.
      def call(watch, report)
        found = named(watch, report[:offers]).filter_map { |offer| price_in(offer, watch["product_id"]) }
        return missing(watch, report) if found.empty?

        priced = found.select { |price| price[:amount]&.positive? }
        priced.empty? ? { outcome: "no_price" } : compare(watch, priced)
      end

      # A watch with no product id takes the cheapest match, and a store answers
      # with its nearest product even when it sells nothing of the kind. Only an
      # offer whose name says everything asked for may set off an alert: an iPod
      # battery is not a deal on "aa batteries".
      def named(watch, offers)
        watch["product_id"] ? offers : offers.select { |offer| Relevance.full?(watch["query"], offer) }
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
        unnamed = !silent && !watch["product_id"] && report[:offers].any?
        return { outcome: "not_found", message: NO_FULL_MATCH } if unnamed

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
