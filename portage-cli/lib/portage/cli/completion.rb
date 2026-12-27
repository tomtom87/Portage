require_relative "store_text"

module Portage
  module Cli
    # What a store's answer to `complete_checkout` means for the shopper's
    # money. Only `completed` is a purchase. `complete_in_progress` was
    # accepted but isn't final, and an answer with no status Portage knows
    # might be: both are `:pending`, never `:failed`, because a shopper told
    # that a payment failed will pay again.
    module Completion
      REFUSED = %w[incomplete ready_for_complete canceled].freeze
      # UCP: poll an accepted completion with get_checkout, never by calling
      # complete_checkout again. Kept short, since the caller is waiting.
      POLL_DELAYS = [1, 2, 3, 4].freeze

      module_function

      # @param checkout [Hash] the store's answer, already readable.
      # @return [Symbol] `:purchased`, `:escalated`, `:failed` or `:pending`.
      def verdict(checkout)
        status = checkout["status"]
        return :purchased if status == "completed"
        return :escalated if status == Portage::Ucp::Support::Escalation::STATUS
        return :failed if REFUSED.include?(status) || error?(checkout)

        :pending
      end

      # Asks again while the answer is pending. A failed or unusable read
      # says nothing about the payment, so the last real answer stands.
      # @yieldreturn [Hash] the checkout as the store has it now.
      def settle(checkout, &fetch)
        POLL_DELAYS.each do |delay|
          break unless verdict(checkout) == :pending

          sleep(delay)
          latest = read(&fetch)
          checkout = latest if latest && !(latest["status"].nil? || error?(latest))
        end
        checkout
      end

      # @return [String, nil] the store's own explanation, on one line.
      def reason(checkout)
        texts = Array(checkout["messages"]).map { |message| message["content"] }.grep(String)
        texts.join(" ").gsub(/\s+/, " ").strip.then { |text| text unless text.empty? }
      end

      # A store's checkout with every part in the shape its readers expect.
      # A malformed one must never raise: after payment that would hide a
      # purchase from the person who made it. A line that can't be read is
      # kept, empty, so it still counts as one nobody asked for.
      def readable(checkout)
        return {} unless checkout.is_a?(Hash)

        lists = checkout.slice("totals", "links", "messages").transform_values { |list| [list].flatten.grep(Hash) }
        lists["line_items"] = readable_lines(checkout["line_items"]) if checkout["line_items"]
        lists["currency"] = nil unless checkout["currency"].is_a?(String)
        lists["order"] = nil unless checkout["order"].is_a?(Hash)
        checkout.merge(lists)
      end

      def readable_lines(lines)
        [lines].flatten.map do |line|
          line = {} unless line.is_a?(Hash)
          line.merge("item" => line["item"].is_a?(Hash) ? line["item"] : {})
        end
      end

      # @param checkout [Hash] a completed checkout, already readable.
      # @return [Hash] what its order confirmation gives of `order_id:` and
      #   `permalink_url:`, for `orders status` to ask about later.
      def order(checkout)
        order = checkout["order"] || {}
        { order_id: StoreText.line(order["id"]), permalink_url: StoreText.link(order["permalink_url"]) }.compact
      end

      def error?(checkout) = checkout["ucp"].is_a?(Hash) && checkout["ucp"]["status"] == "error"

      def read
        yield
      rescue StandardError
        nil
      end
    end
  end
end
