require "cgi"
require "json"
require "uri"
require_relative "homepage_fetch"
require_relative "search_backends"
require_relative "secure_url"

module Portage
  module Cli
    # What a store's homepage says about itself: a returns page, payment
    # services with buyer protection, and software versions it announces.
    # One ordinary page load. It reads what every visitor is sent and never
    # probes for anything (no guessing at admin pages or config files).
    class StorePage
      PROTECTED_PAYMENTS = ["PayPal", "Klarna", "Amazon Pay"].freeze
      PHP_BRANCHES_URL = "https://www.php.net/releases/branches.php".freeze
      WORDPRESS_VERSIONS_URL = "https://api.wordpress.org/core/stable-check/1.0/".freeze

      def initialize(url, now: Time.now)
        @root = URI.join(SecureUrl.parse(url).to_s, "/")
        @now = now
      end

      # @return [Hash] `homepage` (`read`, `failed` or `untrusted`), `returns_url`,
      #   `buyer_protection` and `outdated_software`.
      def call
        body, @headers = HomepageFetch.call(@root)
        return self.class.unread(certificate_refused? ? "untrusted" : "failed") if body.to_s.empty?

        @html = body.dup.force_encoding(Encoding::UTF_8).scrub
        { homepage: "read", returns_url: returns_url, buyer_protection: buyer_protection,
          outdated_software: [outdated_php, outdated_wordpress].compact }
      end

      def self.unread(status) = { homepage: status, returns_url: nil, buyer_protection: [], outdated_software: [] }

      private

      # HomepageFetch keeps quiet about why it failed, so ask again.
      def certificate_refused?
        Portage::Ucp::Support::Connection.start(@root, route: :store, open_timeout: 5, read_timeout: 5) do |http|
          http.head("/", UserAgent.headers)
        end
        false
      rescue OpenSSL::SSL::SSLError => e
        e.message.include?("certificate verify failed")
      rescue StandardError
        false
      end

      def returns_url
        links = @html.scan(%r{<a\b[^>]*?href=["']([^"']+)["'][^>]*>(.*?)</a>}mi)
        href, = links.find { |link, text| "#{link} #{text.gsub(/<[^>]*>/, ' ')}".match?(/\breturns?\b|\brefunds?\b/i) }
        return absolute(CGI.unescapeHTML(href)) if href

        # Every Shopify store that wrote a refund policy has it here, whether
        # or not the homepage links to it.
        policy = URI.join(@root, "/policies/refund-policy")
        policy.to_s if @html.include?("cdn.shopify.com") && HomepageFetch.call(policy).first
      end

      def absolute(href)
        uri = URI.join(@root, href)
        uri.to_s if uri.is_a?(URI::HTTP)
      rescue URI::Error
        nil
      end

      # Named on a payment icon or button. Many stores only show these at
      # checkout, so an empty list says nothing.
      def buyer_protection
        labels = @html.scan(/(?:alt|aria-label|title)=["']([^"']{1,60})["']|<title[^>]*>([^<]{1,60})</i).flatten.compact
        PROTECTED_PAYMENTS.select { |name| labels.any? { |label| label.match?(/\b#{Regexp.escape(name)}\b/i) } }
      end

      def outdated_php
        version = Array(@headers["x-powered-by"]).join(" ")[%r{PHP/(\d+\.\d+)}i, 1]
        return unless version

        branches = Array(SearchBackends.get_json(URI(PHP_BRANCHES_URL)))
        support_end = branches.find { |entry| entry["branch"] == version }&.fetch("security_support_end", nil)
        "PHP #{version}" if support_end && Time.parse(support_end) < @now
      end

      def outdated_wordpress
        version = @html[/<meta[^>]*content=["']WordPress (\d+(?:\.\d+)+)["']/i, 1]
        return unless version

        "WordPress #{version}" if SearchBackends.get_json(URI(WORDPRESS_VERSIONS_URL))&.fetch(version,
                                                                                              nil) == "insecure"
      end
    end
  end
end
