require "portage/ucp"
require_relative "money"

module Portage
  module Cli
    # Compares the total a store reports on a completed checkout with the
    # one it was expected to charge (issue #204). Used by Buy#complete and
    # HandoffReconciler, both after the money has moved, so this only
    # describes a difference and never raises: a total that can't be read
    # counts as missing.
    module FinalTotal
      module_function

      # @param checkout [Hash] the completed checkout, as the store sent it.
      # @param expected [Integer, nil] minor units. nil (a hand-off recorded
      #   with no total) leaves nothing to compare with.
      # @param label [String] what `expected` is, such as "approved total".
      # @param allowed [Range] changes to say nothing about, in minor units.
      # @return [String, nil] nil when there's nothing to report.
      def difference(checkout, expected:, currency:, label:, allowed: 0..0)
        return nil unless expected.is_a?(Numeric)

        checkout = {} unless checkout.is_a?(Hash)
        final = total(checkout)
        change = final - expected if final && checkout["currency"] == currency
        return nil if change && allowed.cover?(change)

        "#{describe(final, checkout['currency'], change)}; the #{label} was #{Money.format_amount(expected, currency)}."
      end

      # `change` is nil when the two totals can't be subtracted.
      def describe(final, currency, change)
        return "The store didn't report a final total" unless final

        text = "The store's final total is #{Money.format_amount(final, currency || '(no currency given)')}"
        return text unless change

        "#{text}, #{Money.format_amount(change.abs, currency)} #{change.positive? ? 'more' : 'less'}"
      end

      # @return [Numeric, nil] nil when the total is missing or unreadable.
      def total(checkout)
        amount = Portage::Ucp::Support::Totals.amount(checkout["totals"])
        amount if amount.is_a?(Numeric)
      rescue StandardError
        nil
      end

      private_class_method :describe
    end
  end
end
