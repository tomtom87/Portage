require_relative "watches"
require_relative "watch_verdict"
require_relative "history"
require_relative "money"
require_relative "notifier"
require_relative "macos_notifier"
require_relative "reconcile_notify"

module Portage
  module Cli
    # `portage watch check`: looks up each watched price once, live, and tells
    # the shopper about any at or below its target. It has no timer of its own;
    # cron or an agent's scheduler runs it. It never buys, quotes or approves.
    class PriceWatch
      # A run that names no watch skips one checked this recently, so a
      # schedule set to every minute doesn't hammer a store.
      RECHECK_AFTER = 60 * 60
      # What `portage watch check` found nothing wrong with: the store answered
      # about this item. Anything else counts as a miss.
      ANSWERED = %w[hit above_target out_of_stock].freeze
      THROTTLE = 0.5

      def initialize(watches: Watches.new, history: History.new, webhook: Notifier.new, macos: MacosNotifier.new,
                     channels: ReconcileNotify.resolve, now: Time.now, throttle: THROTTLE,
                     search: ->(**query) { Find.new(**query).call })
        @watches = watches
        @history = history
        @webhook = webhook
        @macos = macos
        @channels = channels
        @now = now.to_i
        @throttle = throttle
        @search = search
      end

      # @return [String] "Mug at https://shop.example is 18.00 USD (target 20.00 USD)"
      def self.hit_line(result)
        price, target = result.values_at(:amount, :target).map { |minor| Money.format_amount(minor, result[:currency]) }
        "#{result[:title] || result[:query]} at #{result[:store]} is #{price} (target #{target})"
      end

      # @param id [String, nil] one watch, or every active one.
      # @return [Array<Hash>, nil] a result each; nil when there's no such watch.
      def call(id = nil)
        watches = @watches.all
        return watches.select { |w| w["status"] == "active" }.map { |watch| scheduled(watch) } unless id

        watch = watches.find { |w| w["id"] == id }
        watch && [check(watch)]
      end

      private

      def scheduled(watch)
        since = @now - watch["checked_at"].to_i
        return check(watch) unless since.between?(0, RECHECK_AFTER - 1)

        summary(watch, outcome: "checked_recently", amount: watch["last_amount"])
      end

      def check(watch)
        sleep(@throttle) if @asked && @throttle.positive?
        @asked = true
        result = summary(watch, **WatchVerdict.call(watch, look_up(watch)))
        result = hit(watch, result) if result[:outcome] == "hit"
        save(watch, result)
      rescue Watches::Error
        raise
      rescue StandardError => e
        save(watch, summary(watch, outcome: "failed", message: StoreText.line(e.message)))
      end

      # A store that didn't answer once is remembered for a day by the usual
      # probe cache, which would hide it from tomorrow's run too. So a named
      # store is asked afresh.
      def look_up(watch)
        return @search.call(query: watch["query"]) unless watch["store"]

        @search.call(query: watch["query"], store: watch["store"], cache: (@fresh ||= ProbeCache.new(path: File::NULL)))
      end

      def summary(watch, outcome:, amount: nil, offer: nil, message: nil)
        result = { id: watch["id"], outcome: outcome, query: watch["query"], store: watch["store"],
                   product_id: watch["product_id"], target: watch["target"], currency: watch["currency"],
                   amount: amount, message: message }
        return result unless offer

        result.merge(store: offer[:store], title: StoreText.line(offer[:title]), url: StoreText.link(offer[:url]),
                     offer: offer)
      end

      # Saves the offer, so its `offer_ref` works in `portage buy --offer`. A
      # watch ends once the shopper has been told: if the webhook failed it
      # stays on, and the next run tries again.
      def hit(watch, result)
        offer = result[:offer].merge(amount: result[:amount], currency: watch["currency"],
                                     product_id: watch["product_id"] || result[:offer][:product_id])
        @history.record_search(query: watch["query"], offer_count: 1, message: "Price watch #{watch['id']}",
                               url: watch["store"], offers: [offer])
        result = result.merge(offer_ref: offer[:offer_ref])
        error = notify(result)
        error ? result.merge(notify_error: error) : result
      end

      def notify(result)
        @macos.call(title: "Portage price watch", message: PriceWatch.hit_line(result)) if @channels.include?("macos")
        return unless @channels.include?("webhook")

        @webhook.call({ event: "price_watch_hit",
                        text: PriceWatch.hit_line(result) }.merge(result.except(:offer, :outcome, :message)))
      end

      def save(watch, result)
        misses = ANSWERED.include?(result[:outcome]) ? 0 : watch["misses"] + 1
        ended = result[:outcome] == "hit" && !result[:notify_error]
        fields = { "checked_at" => @now, "misses" => misses, "last_outcome" => result[:outcome],
                   "status" => ended ? "hit" : watch["status"] }
        fields["last_amount"] = result[:amount] if result[:amount]
        @watches.update(watch["id"], fields)
        result.except(:offer).merge(misses: misses).compact
      end
    end
  end
end
