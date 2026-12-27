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

      def error?(checkout) = checkout["ucp"].is_a?(Hash) && checkout["ucp"]["status"] == "error"

      def read
        yield
      rescue StandardError
        nil
      end
    end
  end
end
