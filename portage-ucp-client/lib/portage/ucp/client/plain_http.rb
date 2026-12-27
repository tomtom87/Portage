require "ipaddr"
require "uri"

module Portage
  module Ucp
    module Client
      # Over plain http nothing proves which server answered, so anyone on
      # the network, or a poisoned DNS record, could stand in for a store.
      # Only this machine and private networks may use it, for development.
      module PlainHttp
        # A bare machine name such as `web`. Not an IPv6 or a decimal IPv4
        # address, which have no dots either.
        LOCAL_NAME = /\A[a-z][a-z0-9_-]*\z/i

        def self.exposed?(uri)
          host = uri.host.to_s
          return false if uri.scheme != "http" || host.match?(LOCAL_NAME) || host.end_with?(".localhost", ".test")

          address = IPAddr.new(host.delete("[]"))
          !(address.loopback? || address.private?)
        rescue IPAddr::Error
          true
        end

        # @return [URI] the same address over https if it was exposed.
        def self.upgrade(uri)
          return uri unless exposed?(uri)

          URI.parse(uri.to_s.sub(/\Ahttp:/i, "https:").sub(/\A(https:[^:]*):80(?=[^0-9]|\z)/, '\\1'))
        end
      end
    end
  end
end
