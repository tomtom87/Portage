require "faraday"
require "openssl"

module Portage
  module Ucp
    module Client
      module Transports
        # Applies the process-wide Support::ProxyConfig (portage-cli's
        # `--proxy*`, PORTAGE_PROXY* and config.json) to a Faraday
        # connection, which on its own only knows the env's proxy. The route
        # is read per request: a call that carries a payment token is
        # :payment, everything else :store. A route nothing configured keeps
        # Faraday's env proxy.
        #
        # Faraday can dial one plain forward proxy. Anything else (a chain,
        # a gateway, CONNECT headers) is refused: going direct would quietly
        # bypass a proxy the user asked for.
        class ProxyRouting < Faraday::Middleware
          def self.route_for(tool_name)
            tool_name == "complete_checkout" || tool_name.to_s.include?("payment") ? :payment : :store
          end

          # An explicit `proxy:` (anything Faraday accepts) as the ProxyConfig
          # Support::Connection takes; else the process-wide one, which falls
          # back to the env's proxy.
          def self.config_for(proxy)
            options = proxy && Faraday::ProxyOptions.from(proxy)
            return Portage::Ucp::Support::ProxyConfig.current unless options&.uri

            uri = options.uri.dup
            uri.user = URI.encode_www_form_component(options.user) if options.user
            uri.password = URI.encode_www_form_component(options.password) if options.password
            Portage::Ucp::Support::ProxyConfig.new(routes: { "default" => { url: uri.to_s } })
          end

          # @param route [#call] the current request's route.
          def initialize(app, route:)
            super(app)
            @route = route
          end

          def call(env)
            config = Portage::Ucp::Support::ProxyConfig.current
            route = @route.call
            if config.configured?(route) || config.no_proxy_match?(env.url.host)
              apply(env, config.chain_for(route, host: env.url.host), route)
            end
            @app.call(env)
          end

          private

          def apply(env, chain, route)
            hop = chain.first
            return env.request.proxy = nil if chain.one? && hop.direct?

            unless chain.one? && hop.forward? && hop.proxy_headers.empty?
              raise UnsupportedProxyError,
                    "the proxy set for #{route} calls is a chain, a gateway or needs proxy headers, which UCP store " \
                    "calls don't support. Use a single forward proxy, or --proxy-route #{route}=direct"
            end
            env.request.proxy = Faraday::ProxyOptions.from(hop.url)
            trust(env, hop.ca_file) if hop.ca_file
          end

          def trust(env, ca_file)
            store = OpenSSL::X509::Store.new
            store.set_default_paths
            store.add_file(ca_file)
            env.ssl = env.ssl.dup.tap { |ssl| ssl.cert_store = store }
          end
        end
      end
    end
  end
end
