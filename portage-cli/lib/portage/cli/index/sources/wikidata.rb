require "net/http"
require "uri"
require "json"
require "timeout"
require "portage/ucp/support/connection"

require_relative "../../user_agent"
require_relative "../../offer_sources"

module Portage
  module Cli
    module Index
      module Sources
        # Wikidata SPARQL for well-known shops' and brands' official websites
        # (CC0). Optional and **off by default** (Sources.default excludes
        # it): it asks up to LIMIT sites for `/.well-known/ucp`, which takes
        # minutes, and about one in ten answers.
        #
        # The published known-stores list is made from this. Being CC0, it may
        # be republished, which a store platform's catalog may not.
        class Wikidata
          ENDPOINT = "https://query.wikidata.org/sparql".freeze
          TIMEOUT = 40
          LIMIT = 500

          # Retail chains, department stores, fashion labels and brands that
          # still exist, best known first: by how many Wikimedia sites cover
          # them, at least 6.
          QUERY = <<~SPARQL
            SELECT ?item ?itemLabel ?links (SAMPLE(?w) AS ?website) WHERE {
              VALUES ?class { wd:Q507619 wd:Q1618899 wd:Q431289 wd:Q22687 wd:Q4382945 wd:Q783794 wd:Q18043413 wd:Q3661311 wd:Q1068842 }
              ?item wdt:P31 ?class ; wdt:P856 ?w ; wikibase:sitelinks ?links .
              FILTER(?links >= 6) FILTER NOT EXISTS { ?item wdt:P576 [] }
              { ?item wdt:P452 wd:Q126793 } UNION { ?item wdt:P31 wd:Q1618899 } UNION { ?item wdt:P31 wd:Q507619 } UNION { ?item wdt:P31 wd:Q4382945 } UNION { ?item wdt:P31 wd:Q431289 }
              SERVICE wikibase:label { bd:serviceParam wikibase:language "en". }
            } GROUP BY ?item ?itemLabel ?links ORDER BY DESC(?links) LIMIT #{LIMIT}
          SPARQL
                  .freeze

          def name = "wikidata"

          def description
            "Wikidata SPARQL for well-known shops' and brands' official websites (CC0). Off by default (slow) " \
              "— opt in with --sources wikidata."
          end

          def source_path = nil

          # `**` accepts (and ignores) the shared Source#candidates(queries:)
          # interface — this source runs one fixed SPARQL query, never the
          # caller's.
          def candidates(**)
            rows = Timeout.timeout(TIMEOUT) { fetch }
            rows.filter_map { |row| sighting_for(row) }
          rescue StandardError
            []
          end

          private

          def fetch
            uri = URI.parse(ENDPOINT)
            uri.query = URI.encode_www_form(query: QUERY)
            headers = UserAgent.headers.merge("Accept" => "application/sparql-results+json")
            response = Portage::Ucp::Support::Connection.start(
              uri, route: :search, open_timeout: 5, read_timeout: TIMEOUT
            ) { |http| http.get(uri.request_uri, headers) }
            return [] unless response.is_a?(Net::HTTPSuccess)

            Array(JSON.parse(response.body).dig("results", "bindings"))
          end

          def sighting_for(row)
            url = row.dig("website", "value").to_s.sub(/\Ahttp:/, "https:")
            origin = OfferSources.origin_of(url)
            return nil unless origin

            { origin: origin, url: url, title: nil, brand: row.dig("itemLabel", "value"), gtin: nil }
          end
        end
      end
    end
  end
end
