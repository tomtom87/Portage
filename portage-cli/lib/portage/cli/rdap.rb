require "date"
require "fileutils"
require "json"
require "net/http"
require "openssl"
require "uri"
require "portage/ucp"
require_relative "user_agent"

module Portage
  module Cli
    # When a domain was registered, from RDAP (whois's replacement): IANA's
    # list says which registry runs an ending, and that registry answers.
    # No third-party lookup service sits in between. Some endings (.io, .de,
    # .co, .eu) aren't on the list.
    class Rdap
      BOOTSTRAP_URL = "https://data.iana.org/rdap/dns.json".freeze
      CACHE_PATH = File.join(Dir.home, ".portage", "rdap-dns.json").freeze
      CACHE_SECONDS = 30 * 86_400
      TIMEOUT = 5
      MAX_REDIRECTS = 2
      # Anyone can open a shop under these, so their own age says nothing.
      # ponytail: the common ones by hand; use the public suffix list's
      # private section if shops on others turn up.
      SHARED_HOSTS = %w[myshopify.com square.site bigcartel.com ecwid.com company.site mybigcommerce.com wixsite.com
                        wixstudio.com weebly.com webflow.io squarespace.com wordpress.com blogspot.com storenvy.com
                        gumroad.com myshopline.com myshoplaza.com shoplazza.com godaddysites.com netlify.app vercel.app
                        pages.dev web.app firebaseapp.com herokuapp.com github.io uk.com us.com eu.com de.com
                        gb.net co.com].freeze

      def initialize(cache_path: CACHE_PATH, now: Time.now)
        @cache_path = cache_path
        @now = now
      end

      # @return [Array(String, Date|nil)] `["confirmed", date]`,
      #   `["shared_host", nil]`, `["not_published", nil]` or `["failed", nil]`.
      def registered_on(host)
        return ["shared_host", nil] if host.end_with?(*SHARED_HOSTS.map { |shared| ".#{shared}" })

        base = service_for(host.split(".").last)
        return ["not_published", nil] unless base

        date = candidates(host).lazy.filter_map { |domain| lookup(base, domain) }.first
        date ? ["confirmed", date] : ["failed", nil]
      rescue StandardError
        ["failed", nil]
      end

      private

      # shop.brand.co.uk, then brand.co.uk: the first one the registry
      # knows is the registered domain. It must never get as far as co.uk,
      # which has a (2017) registration of its own that would make a new
      # shop look old.
      # ponytail: a short second label under a country ending counts as a
      # shared suffix. A real ab.uk then reads "failed", never a wrong date;
      # use the public suffix list if that matters.
      def candidates(host)
        labels = host.split(".")
        shared = labels.last.length == 2 && labels[-2].to_s.length <= 3
        (0..(labels.length - (shared ? 3 : 2))).map { |skip| labels.drop(skip).join(".") }.last(3)
      end

      def lookup(base, domain)
        body = get(URI("#{base.chomp('/')}/domain/#{domain}"))
        event = body && Array(body["events"]).find { |e| e["eventAction"] == "registration" }
        event && Date.parse(event["eventDate"])
      rescue OpenSSL::SSL::SSLError
        nil # Verisign cuts the connection on its 404s; try the parent domain.
      end

      def service_for(ending)
        entry = bootstrap.fetch("services").find { |endings, _urls| endings.include?(ending) }
        entry && entry[1].find { |url| url.start_with?("https://") }
      end

      def bootstrap
        cached || get(URI(BOOTSTRAP_URL)).tap { |list| save(list) if list.is_a?(Hash) }
      end

      def cached
        return unless File.exist?(@cache_path) && @now - File.mtime(@cache_path) < CACHE_SECONDS

        list = JSON.parse(File.read(@cache_path))
        list if list.is_a?(Hash) && list["services"].is_a?(Array)
      rescue JSON::ParserError
        nil
      end

      def save(list)
        FileUtils.mkdir_p(File.dirname(@cache_path))
        File.write("#{@cache_path}.#{Process.pid}", JSON.generate(list))
        File.rename("#{@cache_path}.#{Process.pid}", @cache_path)
      rescue SystemCallError
        nil
      end

      # @return [Hash, nil] nil when the registry doesn't know the domain.
      def get(uri, redirects = MAX_REDIRECTS)
        response = Portage::Ucp::Support::Connection.start(uri, route: :probe, open_timeout: TIMEOUT,
                                                                read_timeout: TIMEOUT) do |http|
          http.request(Net::HTTP::Get.new(uri, UserAgent.headers.merge("Accept" => "application/rdap+json")))
        end
        case response
        when Net::HTTPSuccess then JSON.parse(response.body)
        when Net::HTTPNotFound, Net::HTTPBadRequest then nil
        when Net::HTTPRedirection then follow(uri, response, redirects)
        else raise "#{uri.host} answered #{response.code}"
        end
      end

      def follow(uri, response, redirects)
        target = URI.join(uri, response["location"].to_s)
        raise "bad redirect from #{uri.host}" unless target.scheme == "https" && redirects.positive?

        get(target, redirects - 1)
      end
    end
  end
end
