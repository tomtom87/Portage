require "date"
require "did_you_mean"
require "time"
require "uri"
require "portage/ucp"
require_relative "history"
require_relative "rdap"
require_relative "safe_browsing"
require_relative "store_notes"
require_relative "store_page"
require_relative "store_payee"
require_relative "trustpilot"

module Portage
  module Cli
    # What a shopper might want to know about a store before paying it: is
    # it new to them, is its domain new, does its name look like one they
    # already use, how do others rate it, does it say how to return things,
    # does it run software with known holes. Advice only. None of it proves
    # a store is bad, so nothing here holds or blocks a purchase, and no
    # notes never means "safe".
    class StoreSignals
      # Shorter names are too close to each other by chance.
      LOOKALIKE_MIN_LENGTH = 6
      # All lookups run side by side; one still going by then has failed.
      DEADLINE = 12

      def self.call(url, **) = new(url, **).call

      # @param visit [Boolean] false leaves the store itself uncontacted,
      #   for a hand-off-only host.
      def initialize(url, visit: true, history: History.new, now: Time.now,
                     transaction_log: Portage::Ucp::Support::TransactionLog.new)
        @url = url.to_s
        @host = normalize(URI(@url).host)
        @visit = visit
        @history = history
        @transaction_log = transaction_log
        @now = now
      end

      # @return [Hash] see docs/api/cli-json.md, "Store signals".
      def call
        registration, registered_on, reviews, safe_browsing, payee, page = look_up
        report = { bought_before: known.include?(@host), lookalike_of: lookalike_of, registration: registration,
                   registered_on: registered_on&.iso8601,
                   reviews: reviews, safe_browsing: safe_browsing, payee: payee, **page }
        report.merge(notes: StoreNotes.call(@host, report, today: @now.to_date))
      end

      private

      def look_up
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + DEADLINE
        age = look { Rdap.new(now: @now).registered_on(@host) }
        reviews = look { Trustpilot.new.call(@host) }
        listed = look { SafeBrowsing.new.call(real_host) }
        payee = look { payee_of_store }
        page = look { read_page }
        [*finish(age, deadline, ["failed", nil]), finish(reviews, deadline, { status: "failed" }),
         finish(listed, deadline, "failed"), finish(payee, deadline, { status: "unknown" }),
         finish(page, deadline, StorePage.unread("failed"))]
      end

      # With its www., which Google lists separately.
      def real_host = URI(@url).host
      def payee_of_store = @visit ? StorePayee.new(now: @now).call(@url) : { status: "unknown" }
      def read_page = @visit ? StorePage.new(@url, now: @now).call : StorePage.unread("skipped")

      # Quiet: a lookup that fails is reported as failed, not as a backtrace.
      def look
        Thread.new do
          Thread.current.report_on_exception = false
          yield
        end
      end

      def finish(thread, deadline, fallback)
        left = [deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC), 0].max
        return thread.value if thread.join(left)

        thread.kill
        fallback
      rescue StandardError
        fallback
      end

      # Hosts a purchase completed at, by Portage or by the shopper after a
      # hand-off that was reconciled.
      def known
        @known ||= [*bought_urls, *settled_shops].filter_map { |address| host_of(address) }
                                                 .map { |host| normalize(host) }.uniq
      rescue StandardError
        @known = []
      end

      def bought_urls
        @history.purchases.filter_map { |entry| entry["url"] if entry["outcome"] == "purchased" }
      end

      def settled_shops
        @transaction_log.all.filter_map { |record| record["shop"] if record["status"] == "complete" }
      end

      def host_of(address)
        address.to_s.include?("://") ? URI(address).host : address
      rescue URI::InvalidURIError
        nil
      end

      # One edit away (two for a longer name). A subdomain of a known store
      # isn't a lookalike, nor is the same name under another ending: big
      # stores have both.
      def lookalike_of
        return if known.include?(@host)

        known.find do |host|
          next if name(host) == name(@host) || name(host).length < LOOKALIKE_MIN_LENGTH

          DidYouMean::Levenshtein.distance(name(host), name(@host)) <= (name(host).length < 10 ? 1 : 2)
        end
      end

      def name(host) = host.split(".").first.to_s

      def normalize(host) = host.to_s.downcase.delete_prefix("www.").chomp(".")
    end
  end
end
