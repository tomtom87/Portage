require "uri"
require_relative "search_backends"

module Portage
  module Cli
    # Whether Google's Safe Browsing list has the store's address, with the
    # user's own key (free for non-commercial use, which is Google's rule).
    # Google asks that a match is worded as a possibility and credited.
    class SafeBrowsing
      ENDPOINT = "https://safebrowsing.googleapis.com/v5/urls:search".freeze

      def initialize(api_key: ENV.fetch("GOOGLE_SAFE_BROWSING_API_KEY", nil))
        @api_key = api_key.to_s.scrub.strip
      end

      # @return [String] `listed`, `not_listed`, `not_configured` or `failed`.
      def call(host)
        return "not_configured" if @api_key.empty?

        data = SearchBackends.get_json(URI(ENDPOINT), params: { urls: "https://#{host}/", alt: "json" },
                                                      headers: { "X-Goog-Api-Key" => @api_key })
        return "failed" if !data.is_a?(Hash) || data.key?("error")

        Array(data["threats"]).any? ? "listed" : "not_listed"
      end
    end
  end
end
