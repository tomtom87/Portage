require "time"
require "uri"
require "portage/ucp"
require_relative "completion"
require_relative "final_total"
require_relative "history"
require_relative "store_session"
require_relative "store_text"

module Portage
  module Cli
    # `portage orders status --checkout CHECKOUT_ID` — what became of a
    # purchase `buy` left as `payment_pending` (see Completion). One
    # `get_checkout`, never a `complete_checkout`, so it can't pay again.
    #
    # Only the store's own final word changes a record. `completed` makes the
    # history entry a purchase, with its order. A refusal stops the amount
    # counting against the spending caps: PolicyGuard counts `complete`
    # transactions, so the record becomes `failed`. No answer, or one that
    # isn't final, leaves everything as it was, still counted.
    class PendingPayment
      DONT_PAY = "It may still be charged, so don't pay again: look for the store's confirmation email, or ask " \
                 "the store.".freeze
      STILL_COUNTED = "The transaction log couldn't be updated, so this still counts against your spending caps. " \
                      "Run this again.".freeze
      WHY = { "handoff_only" => "This is a hand-off-only store, so Portage never contacts it.",
              "store_unreachable" => "Portage couldn't reach the store." }.freeze

      def initialize(history: History.new, transaction_log: Portage::Ucp::Support::TransactionLog.new,
                     clock: -> { Time.now })
        @history = history
        @transaction_log = transaction_log
        @clock = clock
      end

      def call(checkout_id)
        found = @history.purchases.select { |purchase| purchase["checkout_id"] == checkout_id }
        purchase = found.reverse.find { |entry| entry["outcome"] == "payment_pending" }
        return not_pending(checkout_id, found.last) unless purchase

        checkout, outcome, reason = StoreSession.ask(purchase["url"]) do |session|
          session.get_checkout(checkout_id: checkout_id, meta: StoreSession.agent_meta)
        end
        return unanswered(purchase, outcome, reason) if outcome

        decide(purchase, about(checkout_id, Completion.readable(checkout)))
      end

      private

      # A reply about some other checkout says nothing about this payment.
      def about(checkout_id, checkout)
        [nil, checkout_id].include?(checkout["id"]) ? checkout : {}
      end

      def decide(purchase, checkout)
        case Completion.verdict(checkout)
        when :purchased then purchased(purchase, checkout)
        when :failed then refused(purchase, checkout)
        else still_pending(purchase, checkout)
        end
      end

      def purchased(purchase, checkout)
        record = transaction(purchase) || {}
        order = Completion.order(checkout)
        warning = FinalTotal.difference(checkout, expected: record["amount"], currency: record["currency"],
                                                  label: "total sent for payment", allowed: ..0)
        settle(purchase, checkout, "purchased", "The store confirmed the order.", warnings: [warning].compact, **order)
      end

      # The cap is released first: if that write fails, the payment stays
      # pending in the history, so another run tries again.
      def refused(purchase, checkout)
        said = StoreText.line(Completion.reason(checkout))
        message = ["The store didn't complete the payment, so nothing was bought.", said && "It said: #{said}"]
                  .compact.join(" ")
        record = transaction(purchase)
        @transaction_log.complete(idempotency_key: record["idempotency_key"], status: "failed") if record
        settle(purchase, checkout, "payment_failed", message)
      rescue SystemCallError => e
        report(purchase, "payment_failed", message, reason: e.message, warnings: [STILL_COUNTED])
      end

      def settle(purchase, checkout, outcome, message, warnings: [], **order)
        status = StoreText.line(checkout["status"])
        @history.settle_purchase(purchase, outcome: outcome, checkout_status: status, message: message, **order)
        report(purchase, outcome, message, checkout_status: status, warnings: warnings, **order)
      end

      def still_pending(purchase, checkout)
        escalated = Completion.verdict(checkout) == :escalated
        why = escalated ? "The store needs something from the buyer first." : "The store still hasn't confirmed it."
        report(purchase, "payment_pending", "#{why} #{DONT_PAY}", checkout_status: StoreText.line(checkout["status"]))
      end

      # A store that has lost the checkout hasn't said whether it charged.
      def unanswered(purchase, outcome, reason)
        outcome = "store_refused" if outcome == "not_found"
        why = WHY.fetch(outcome, "The store wouldn't say what happened to this payment.")
        report(purchase, outcome, "#{why} #{DONT_PAY}", reason: reason)
      end

      def not_pending(checkout_id, purchase)
        return blank(checkout_id, "checkout_not_found", "No checkout #{checkout_id} in Portage's history.") unless
          purchase

        blank(checkout_id, "not_pending",
              "Checkout #{checkout_id} has no payment waiting to be confirmed (its outcome was " \
              "#{purchase['outcome'] || 'not recorded'}). `portage orders reconcile --checkout #{checkout_id}` " \
              "follows a hand-off.").merge(store: purchase["url"])
      end

      def blank(checkout_id, outcome, message)
        { outcome: outcome, checkout_id: checkout_id, store: nil, checkout_status: nil, order_id: nil,
          permalink_url: nil, warnings: [], asked_at: nil, message: message }
      end

      def report(purchase, outcome, message, **fields)
        asked = @clock.call.utc.iso8601 unless outcome == "handoff_only"
        blank(purchase["checkout_id"], outcome, message).merge(store: purchase["url"], asked_at: asked, **fields)
      end

      # The record that counts this payment. Another store may use the same
      # checkout id, and an own-store adapter's record names no shop.
      def transaction(purchase)
        host = URI.parse(purchase["url"].to_s).host
        @transaction_log.each_record.find do |record|
          record["checkout_id"] == purchase["checkout_id"] && record["status"] == "complete" &&
            record["settled_by"].nil? && [nil, host].include?(record["shop"])
        end
      end
    end
  end
end
