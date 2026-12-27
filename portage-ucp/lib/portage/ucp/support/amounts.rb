require "bigdecimal"

module Portage
  module Ucp
    module Support
      # Money arithmetic every adapter gem's Mapper needs. UCP wire shapes
      # carry integer minor units (schemas/shopping/types/total.json), while
      # commerce APIs hand back either decimal strings ("12.50") or already-
      # minor-unit integers-as-strings ("1250") — one conversion per shape,
      # defined once here rather than re-derived per gem.
      #
      # Mappers keep their own one-line `money`/`minor_units` wrappers around
      # these: the wrapper's signature is platform-shaped (a GraphQL price
      # node, an amount plus a threaded-in currency), only the arithmetic is
      # shared.
      module Amounts
        # ISO 4217 minor-unit exponents, the ones that aren't 2. UCP's
        # amount.json defines every amount by them: ¥5000 is 5000, KWD 1.250
        # is 1250.
        EXPONENTS = {
          0 => %w[BIF CLP DJF GNF ISK JPY KMF KRW PYG RWF UGX UYI VND VUV XAF XOF XPF],
          3 => %w[BHD IQD JOD KWD LYD OMR TND],
          4 => %w[CLF UYW]
        }.flat_map { |exponent, codes| codes.map { |code| [code, exponent] } }.to_h.freeze

        module_function

        # Decimal places between a currency's major and minor unit. 2 for a
        # missing or unknown currency.
        def exponent(currency) = EXPONENTS.fetch(currency.to_s.upcase, 2)

        # Decimal-string (or numeric) major units -> integer minor units of
        # `currency`. nil/"" is 0 rather than an exception: several APIs omit
        # a money field entirely instead of sending a zero.
        def decimal_to_minor(amount, currency = nil)
          return 0 if amount.nil? || amount == ""

          (BigDecimal(amount.to_s) * (10**exponent(currency))).to_i
        end

        # Values a platform already sends as integers (e.g. WooCommerce's
        # Store API sends "500" for $5.00). `divisor` is how many of them the
        # platform counts to one major unit, which is its own setting and not
        # always ISO 4217's: a yen store can send "500000" with a divisor of
        # 100 for ¥5000. Without one they are taken as minor units already.
        def subunits_to_minor(amount, currency = nil, divisor = nil)
          return 0 if amount.nil?
          return amount.to_i unless divisor

          decimal_to_minor(BigDecimal(amount.to_s) / divisor, currency)
        end

        def money(amount, currency)
          Portage::Ucp::Money.new(amount_minor: decimal_to_minor(amount, currency), currency: currency)
        end
      end
    end
  end
end
