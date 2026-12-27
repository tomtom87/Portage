require "date"

module Portage
  module Cli
    # StoreSignals' findings as advice in plain English, for the shopper
    # and the agent. Only what's worth a second look gets a note.
    class StoreNotes
      NEW_DOMAIN_DAYS = 90
      # Fewer reviews than this say little either way.
      MIN_REVIEWS = 10
      POOR_AVERAGE = 2.5
      POOR_ONE_STAR_PERCENT = 40

      def self.call(host, report, today:) = new(host, report, today: today).call

      def initialize(host, report, today:)
        @host = host
        @report = report
        @today = today
      end

      def call
        [untrusted_note, payee_note(@report[:payee]), safe_browsing_note(@report[:safe_browsing]),
         ("You haven't bought from #{@host} through Portage before." unless @report[:bought_before]),
         lookalike_note(@report[:lookalike_of]), punycode_note, age_note, review_note(@report[:reviews]),
         *page_notes].compact
      end

      private

      def untrusted_note
        return unless @report[:homepage] == "untrusted"

        "The server answering for #{@host} couldn't prove it is #{@host} (its https certificate failed). On public " \
          "Wi-Fi that can mean someone is redirecting you. Don't buy on this network."
      end

      def payee_note(payee)
        if payee[:status] == "missing"
          return "Couldn't read who gets paid at #{@host}, though it was readable before. Try again before paying."
        end
        return unless payee[:status] == "changed"

        changes = payee[:changes].map { |change| "#{change[:what]} was #{change[:was]}, now #{change[:now]}" }
        "Who gets paid at #{@host} has changed since you last looked: #{changes.join('; ')}. Stores do move, but so " \
          "do payments after a hijack. Confirm with the store before paying."
      end

      def safe_browsing_note(status)
        case status
        when "listed"
          "Google Safe Browsing lists this address as possibly dangerous (phishing, malware or unwanted software). " \
          "Advisory provided by Google: https://developers.google.com/safe-browsing/v4/advisory"
        when "failed" then "Couldn't check this address with Google Safe Browsing. If that keeps happening, check " \
                           "GOOGLE_SAFE_BROWSING_API_KEY."
        end
      end

      def lookalike_note(known_host)
        return unless known_host

        "#{@host} looks a lot like #{known_host}, which you've bought from. Check it's the store you mean."
      end

      def punycode_note
        return unless @host.split(".").any? { |label| label.start_with?("xn--") }

        "This address uses non-Latin characters, which can imitate another store's name."
      end

      def age_note
        if @report[:registration] == "shared_host"
          return "#{@host} is an address on a shared shop platform, so how old the store is isn't known."
        end
        if @report[:registration] == "failed"
          return "Couldn't look up when this domain was registered, so it may be new."
        end
        return unless @report[:registered_on]

        days = (@today - Date.parse(@report[:registered_on])).to_i
        "This domain was registered #{days} day#{'s' unless days == 1} ago." if days < NEW_DOMAIN_DAYS
      end

      def review_note(reviews)
        if reviews[:status] == "failed"
          return "Couldn't look up this store's Trustpilot reviews. If that keeps happening, check TRUSTPILOT_API_KEY."
        end
        return unless reviews[:status] == "found" && reviews[:count] >= MIN_REVIEWS
        return unless reviews[:average].to_f < POOR_AVERAGE || reviews[:one_star_percent] >= POOR_ONE_STAR_PERCENT

        "A lot of negative reviews: #{reviews[:average]} out of 5 on Trustpilot from #{reviews[:count]} reviews, " \
          "#{reviews[:one_star_percent]}% of them one star."
      end

      def page_notes
        return ["Couldn't read the store's homepage, so its returns and software weren't checked."] if
          @report[:homepage] == "failed"
        return [] unless @report[:homepage] == "read"

        [("No returns policy found from the store's homepage." unless @report[:returns_url]),
         *@report[:outdated_software].map do |software|
           "The store says it runs #{software}, which no longer gets security fixes or has known holes."
         end]
      end
    end
  end
end
