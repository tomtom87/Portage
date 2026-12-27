require "time"
require "portage/ucp"
require_relative "order_history"
require_relative "store_session"
require_relative "store_text"

module Portage
  module Cli
    # `portage orders status ORDER_ID` — asks the store where an order is.
    # Read-only: one `get_order` (UCP 2026-08-25 order.json), and nothing is
    # settled, recorded, notified or paid.
    #
    # The local records only say which store to ask and where the order's own
    # page is. Everything reported about the order is the store's answer,
    # which is untrusted: each field is picked by name, and dropped when it
    # isn't the type the schema says. The delivery address is left out.
    class OrderStatus
      MESSAGES = {
        "not_found" => "The store says it has no such order.",
        "store_refused" => "The store won't share this order's status here, as many don't without a sign-in.",
        "store_unreachable" => "Portage couldn't reach the store's order service.",
        "unreadable_reply" => "The store's reply couldn't be read.",
        "handoff_only" => "This is a hand-off-only store, so Portage never contacts it."
      }.freeze

      def initialize(order_history: OrderHistory.new, clock: -> { Time.now })
        @order_history = order_history
        @clock = clock
      end

      # ponytail: the newest order with this id, so two stores that number
      # orders alike can be confused; add --store if that ever happens. The
      # report names the store it asked.
      def call(order_id)
        entry = @order_history.call.find { |order| order["order_id"] == order_id }
        return unknown(order_id) unless entry

        order, outcome, reason = StoreSession.ask(entry["store_url"]) do |session|
          session.get_order(order_id: order_id, meta: StoreSession.agent_meta)
        end
        outcome ||= "unreadable_reply" unless readable?(order)
        return unanswered(entry, outcome, reason) if outcome

        base(entry, "order_status").merge(details(order))
                                   .merge(permalink_url: StoreText.link(order["permalink_url"]) || permalink(entry))
      end

      private

      def readable?(order)
        order.is_a?(Hash) && (order["line_items"].is_a?(Array) || order["fulfillment"].is_a?(Hash))
      end

      def unknown(order_id)
        { outcome: "order_not_found", order_id: order_id, store: nil, permalink_url: nil, asked_at: nil,
          message: "No order #{order_id} in Portage's records on this machine, so no store was asked." }
      end

      def base(entry, outcome)
        { outcome: outcome, order_id: entry["order_id"], store: entry["store_url"],
          permalink_url: permalink(entry), asked_at: @clock.call.utc.iso8601 }
      end

      def permalink(entry) = StoreText.link(entry["permalink_url"])

      # `reason` is the store's text, or this gem's own error.
      def unanswered(entry, outcome, reason)
        report = base(entry, outcome == "not_found" ? "order_not_found" : outcome)
        report[:asked_at] = nil if outcome == "handoff_only"
        look = "Look it up at #{report[:permalink_url]}" if report[:permalink_url]
        report.merge(reason: reason,
                     message: "#{MESSAGES.fetch(outcome)} #{look || "Check the store's confirmation email"}.")
      end

      def details(order)
        fulfillment = order["fulfillment"].is_a?(Hash) ? order["fulfillment"] : {}
        { label: StoreText.line(order["label"]), currency: StoreText.line(order["currency"]),
          line_items: hashes(order["line_items"]).map { |line| line_item(line) },
          shipments: hashes(fulfillment["events"]).map { |event| shipment(event) },
          expectations: hashes(fulfillment["expectations"]).map { |expected| expectation(expected) },
          adjustments: hashes(order["adjustments"]).map { |adjustment| adjustment(adjustment) } }
      end

      def line_item(line)
        item = line["item"].is_a?(Hash) ? line["item"] : {}
        quantity = line["quantity"].is_a?(Hash) ? line["quantity"] : {}
        texts(line, "id", "status").merge(title: StoreText.line(item["title"]), quantity: integer(quantity["total"]),
                                          fulfilled: integer(quantity["fulfilled"]))
      end

      def shipment(event)
        { **texts(event, "type", "occurred_at", "carrier", "tracking_number"),
          tracking_url: StoreText.link(event["tracking_url"]), **texts(event, "description"),
          line_items: line_refs(event) }
      end

      def expectation(expected)
        { **texts(expected, "method_type", "description", "fulfillable_on"), line_items: line_refs(expected) }
      end

      # `amount` is signed, as the schema has it: negative is money back.
      def adjustment(adjustment)
        { **texts(adjustment, "type", "status", "occurred_at", "description"),
          amount: integer(Portage::Ucp::Support::Totals.amount(hashes(adjustment["totals"]))),
          line_items: line_refs(adjustment) }
      end

      def line_refs(holder)
        hashes(holder["line_items"]).map { |ref| { **texts(ref, "id"), quantity: integer(ref["quantity"]) } }
      end

      def texts(hash, *keys) = keys.to_h { |key| [key.to_sym, StoreText.line(hash[key])] }
      def hashes(list) = list.is_a?(Array) ? list.grep(Hash) : []
      def integer(value) = (value if value.is_a?(Integer))
    end
  end
end
