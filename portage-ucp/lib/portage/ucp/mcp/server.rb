require "mcp"
require "securerandom"

module Portage
  module Ucp
    module Mcp
      # Builds an MCP::Server (from the `mcp` gem) whose tools are generated
      # from the CapabilityRegistry's advertised actions for a given adapter,
      # so tools/list and tools/call stay in sync with the Dispatcher/registry
      # instead of being hand-duplicated per capability.
      class Server
        # Collaborators shared by every generated tool, bundled so build_tool
        # doesn't need one keyword argument per collaborator.
        Context = Struct.new(:dispatcher, :authenticator, :rate_limiter, :logger, keyword_init: true)

        # Read-only actions that still go through authorize/rate_limit, which
        # otherwise run only for actions taking an idempotency_key. Listing
        # orders reads, but an open list would hand any caller every
        # customer's orders.
        AUTH_REQUIRED_READS = %w[list_orders].freeze

        # @param journal [#record_checkout, nil] forwarded straight to
        #   `Dispatcher.new` (see its own doc comment) — `nil` by default and
        #   never `require`d from core (§2), same as `Dispatcher` itself.
        #   Named here explicitly, rather than left to fall through
        #   `**server_opts`, so a consumer wiring a real journal through
        #   `Client.for_adapter`/`Loopback` (both already forward
        #   `**server_opts` here) has a documented seam to do it at (§37).
        def self.build(adapter:, registry: Portage::Ucp.configuration.registry,
                       authenticator: Portage::Ucp.configuration.authenticator,
                       rate_limiter: Portage::Ucp.configuration.rate_limiter,
                       logger: Portage::Ucp.configuration.logger, journal: nil,
                       instructions: ToolMetadata::INSTRUCTIONS, **server_opts)
          context = Context.new(
            dispatcher: Portage::Ucp::Dispatcher.new(adapter: adapter, registry: registry, logger: logger,
                                                     journal: journal),
            authenticator: authenticator, rate_limiter: rate_limiter, logger: logger
          )
          tools = registry.advertised(adapter).flat_map do |capability|
            capability.actions.map do |action_name, method_name|
              build_tool(adapter: adapter, capability: capability, action_name: action_name,
                         method_name: method_name, context: context)
            end
          end

          ::MCP::Server.new(name: "portage-ucp", tools: tools, instructions: instructions, **server_opts)
        end

        def self.build_tool(adapter:, capability:, action_name:, method_name:, context:)
          keyword_params = adapter.method(method_name).parameters.select { |type, _| %i[key keyreq].include?(type) }
          required = keyword_params.select { |type, _| type == :keyreq }.map { |_, name| name.to_s }
          metadata = ToolMetadata::TOOLS[action_name]
          properties = keyword_params.to_h { |_, name| [name.to_s, property_schema(name.to_s, metadata)] }
          guarded = guarded?(keyword_params, action_name)

          ::MCP::Tool.define(
            name: action_name,
            description: description_for(capability, action_name, metadata),
            input_schema: { type: "object", properties: properties, required: required },
            annotations: metadata && metadata[:annotations]
          ) do |**kwargs|
            Portage::Ucp::Mcp::Server.call_tool(context: context, capability: capability, action_name: action_name,
                                                guarded: guarded, kwargs: kwargs)
          end
        end

        # Whether authorize/rate_limit run for this tool: every mutating action
        # (it takes an idempotency_key) plus AUTH_REQUIRED_READS.
        def self.guarded?(keyword_params, action_name)
          keyword_params.any? { |_, name| name == :idempotency_key } || AUTH_REQUIRED_READS.include?(action_name)
        end

        # @return [String] the documented description from ToolMetadata, or
        #   (for an undocumented/extension action) the old namespaced
        #   fallback, e.g. "dev.ucp.shopping.catalog#get_product".
        def self.description_for(capability, action_name, metadata)
          metadata ? metadata[:description] : "#{capability.name}##{action_name}"
        end

        # @return [Hash] a property's JSON Schema entry: a description from
        #   ToolMetadata when the action has an entry (none for an
        #   undocumented/extension action — see `metadata&.fetch` above), plus
        #   a `type` where ToolMetadata::PARAM_TYPES pins one down for this
        #   param name.
        def self.property_schema(name, metadata)
          schema = {}
          schema[:description] = metadata[:params][name] if metadata && metadata[:params][name]
          schema[:type] = ToolMetadata::PARAM_TYPES[name] if ToolMetadata::PARAM_TYPES[name]
          schema
        end

        def self.call_tool(context:, capability:, action_name:, guarded:, kwargs:)
          server_context = kwargs.delete(:server_context)
          correlation_id = correlation_id_for(server_context)
          agent_profile = agent_profile_for(server_context)
          log_tool_event(context.logger, "tool_call_received", correlation_id, agent_profile,
                         capability: capability.name, action: action_name)

          rejection = authorize(context.authenticator, server_context, guarded: guarded) ||
                      rate_limit(context.rate_limiter, server_context, capability.name, guarded: guarded)
          return rejection if rejection

          log_tool_event(context.logger, "tool_called", correlation_id, agent_profile,
                         capability: capability.name, action: action_name, arguments: kwargs)

          result = context.dispatcher.call(capability: capability.name, action: action_name, arguments: kwargs,
                                           correlation_id: correlation_id)
          ::MCP::Tool::Response.new(result[:content], structured_content: result[:structuredContent])
        rescue Portage::Ucp::RequestTooLargeError => e
          # Any other error reaches the caller as a bare "Internal error"; this
          # one has to name the limit.
          raise ::MCP::Server::RequestHandlerError.new(e.message, nil, error_type: :invalid_params, error_code: -32_602)
        end

        def self.log_tool_event(logger, event, correlation_id, agent_profile, **fields)
          Portage::Ucp::Observability.log(logger, event, correlation_id: correlation_id, agent_profile: agent_profile,
                                                         **fields)
        end

        # Per-request correlation only (§23): `Context` above is built once per
        # process in `.build`, and mcp 0.25.0's Streamable HTTP transport is
        # explicitly stateful/multi-session, so memoizing an id there would
        # stamp every session in the process with the same value. Prefers the
        # inbound W3C `traceparent` the MCP spec passes through `_meta`
        # untouched (SEP-414, see `MCP::TraceContext`) so a caller that already
        # traces its own calls gets one trace across both sides; generates a
        # fallback only when absent.
        #
        # `traceparent` is unauthenticated input — reachable before
        # `authorize`/`rate_limit` run, same as the pre-auth event this
        # correlation id feeds. Validated against W3C Trace Context's own
        # format before use, which is spec-correct behavior (a malformed
        # traceparent MUST be treated as absent, restarting the trace), and
        # incidentally closes off unbounded-length log writes and non-String
        # values reaching Dispatcher/CheckoutState as a "correlation_id".
        TRACEPARENT_FORMAT = /\A[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}\z/

        def self.correlation_id_for(server_context)
          meta = server_context[:_meta] if server_context.respond_to?(:[])
          traceparent = meta && (meta[:traceparent] || meta["traceparent"])
          traceparent.is_a?(String) && TRACEPARENT_FORMAT.match?(traceparent) ? traceparent : SecureRandom.uuid
        end

        # Same `_meta` path as `traceparent` above, but for the caller-supplied
        # `ucp-agent.profile` hint — no format validation, since (unlike
        # traceparent) nothing here parses or trusts its shape, it's just
        # threaded through for observability/policy consumers to interpret.
        def self.agent_profile_for(server_context)
          meta = server_context[:_meta] if server_context.respond_to?(:[])
          meta && (meta["ucp-agent.profile"] || meta[:"ucp-agent.profile"])
        end

        def self.authorize(authenticator, server_context, guarded:)
          return unless guarded

          authenticator.call(server_context)
          nil
        rescue Portage::Ucp::AuthenticationError => e
          ::MCP::Tool::Response.new([{ type: "text", text: e.message }], error: true)
        end

        # @param key [Object] whatever the consumer's RateLimiter derives an
        #   identity from — the gem hands over the raw MCP server_context
        #   rather than inventing its own per-session/per-key extraction (§9).
        def self.rate_limit(rate_limiter, key, capability_name, guarded:)
          return unless guarded

          rate_limiter.check!(key, capability_name)
          nil
        rescue Portage::Ucp::RateLimitExceededError => e
          ::MCP::Tool::Response.new([{ type: "text", text: e.message }], error: true)
        end
      end
    end
  end
end
