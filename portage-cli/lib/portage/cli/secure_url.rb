require "uri"
require "portage/ucp/client"

module Portage
  module Cli
    # Store addresses are always https. Over plain http nothing proves which
    # server answered, so anyone on the same network, or a poisoned DNS
    # record, could stand in for the store. A server on this machine or a
    # private network keeps http, for development.
    module SecureUrl
      def self.parse(raw)
        text = raw.to_s.strip
        upgrade(URI.parse(text.match?(%r{\Ahttps?://}i) ? text : "https://#{text}"))
      end

      def self.upgrade(uri)
        return uri unless Portage::Ucp::Client::PlainHttp.exposed?(uri)

        port = uri.port == 80 ? "" : ":#{uri.port}"
        URI.parse("https://#{uri.host}#{port}#{uri.request_uri unless uri.path.empty? && uri.query.nil?}")
      end
    end
  end
end
