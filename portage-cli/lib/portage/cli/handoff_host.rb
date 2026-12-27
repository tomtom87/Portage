require_relative "handoff_only"
require_relative "offer_sources"

module Portage
  module Cli
    # The one answer to "is this host hand-off only?" that every command
    # gives, so none of them requests a site another one won't. Three sources:
    # the user's own list (HandoffOnly, Amazon by default), the built-in
    # retail and resale hosts (OfferSources), and Etsy for an
    # ordinary buyer — portage-ucp-etsy is a seller-side adapter, so a shop
    # owner with their own ETSY_* credentials set is not hand-off only.
    module HandoffHost
      # Sites where the buyer usually meets a stranger with the item.
      IN_PERSON_HOSTS = %w[craigslist.org facebook.com].freeze
      IN_PERSON_ADVICE = "Meet in a public place, inspect the item before paying, and never send a deposit.".freeze

      # What `buy` and `check` say about a restricted host.
      def self.message(host)
        text = "#{host} is hand-off only: Portage opens the page and you buy."
        HandoffOnly.matches_any?(host, IN_PERSON_HOSTS) ? "#{text} #{IN_PERSON_ADVICE}" : text
      end

      def self.restricted?(host, handoff_only: HandoffOnly.new)
        return true if handoff_only.host?(host)
        return true if OfferSources.retail_handoff_host?(host)

        etsy_buyer_host?(host)
      end

      def self.etsy_buyer_host?(host)
        HandoffOnly.matches_any?(host, %w[etsy.com]) && !etsy_adapter_configured?
      end

      def self.etsy_adapter_configured?
        platform = Portage::Ucp::Resolver::PLATFORMS.find { |p| p.name == "Etsy" }
        return false unless platform

        Portage::Ucp::Resolver.missing_env(platform, Portage::Ucp::Resolver.env_for(platform)).empty?
      end
    end
  end
end
