module Portage
  module Cli
    # How portage-cli prints an amount in minor units, in one place, so
    # `find`/`history`/`buy` output, Buy's `quote_changed` message and the
    # `approve` summary (docs/plans/human-pick-and-approve.md Phase 2) never
    # disagree on what a total looks like. No FX.
    module Money
      module_function

      # @param amount [Integer] minor units.
      # @param currency [String, nil]
      def format_amount(amount, currency)
        digits = Portage::Ucp::Support::Amounts.exponent(currency)
        "#{format("%.#{digits}f", amount / (10.0**digits))}#{" #{currency}" if currency}"
      end

      # Whether a price is over `--max-price 400`, which means 400 of whatever
      # that price is in. So it stays in major units until there is a currency
      # to compare it in.
      # @param amount [Integer, nil] minor units; no price is never over.
      # @param max_price [Numeric, nil] major units; nil is no limit.
      def over_max?(amount, currency, max_price)
        return false unless amount && max_price

        amount > Portage::Ucp::Support::Amounts.decimal_to_minor(max_price, currency)
      end
    end
  end
end
