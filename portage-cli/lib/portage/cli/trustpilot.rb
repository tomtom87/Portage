require "json"
require "net/http"
require "uri"
require "portage/ucp"
require_relative "user_agent"

module Portage
  module Cli
    # A store's Trustpilot score, from Trustpilot's own API with the user's
    # own key. Its pages refuse automated readers, so without a key there is
    # nothing to read and `status` says so.
    class Trustpilot
      ENDPOINT = "https://api.trustpilot.com/v1/business-units/find".freeze

      def initialize(api_key: ENV.fetch("TRUSTPILOT_API_KEY", nil))
        @api_key = api_key.to_s.scrub.strip
      end

      # @return [Hash] `status` (`found`, `none`, `not_configured`, `failed`);
      #   when found also `average` (out of 5), `count`, `one_star_percent`.
      def call(host)
        return { status: "not_configured" } if @api_key.empty?

        # Not shop.com or store.co.uk, where that word is the name.
        domain = host.sub(/\A(shop|store)\.(?!com?\.)(?=.+\.)/, "")
        response = request(domain)
        return { status: "none" } if response.is_a?(Net::HTTPNotFound)
        return { status: "failed" } unless response.is_a?(Net::HTTPSuccess)

        result(JSON.parse(response.body), domain)
      end

      private

      def request(domain)
        uri = URI(ENDPOINT)
        uri.query = URI.encode_www_form(name: domain)
        Portage::Ucp::Support::Connection.start(uri, route: :probe, open_timeout: 5, read_timeout: 5) do |http|
          http.get(uri.request_uri, UserAgent.headers.merge("apikey" => @api_key))
        end
      end

      def listed_as?(data, domain) = data.dig("name", "identifying").to_s.delete_prefix("www.") == domain

      # A name that isn't this store's would be someone else's score.
      def result(data, domain)
        count = data.dig("numberOfReviews", "total").to_i
        return { status: "none" } unless count.positive? && listed_as?(data, domain)

        average = data.dig("score", "trustScore")
        return { status: "failed" } unless average.is_a?(Numeric)

        { status: "found", average: average, count: count,
          one_star_percent: (data.dig("numberOfReviews", "oneStar").to_f / count * 100).round }
      end
    end
  end
end
