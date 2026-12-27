require "uri"
require "portage/ucp/client"
require_relative "adapter_session"
require_relative "agent_profile_url"
require_relative "completion"
require_relative "handoff_host"
require_relative "store_text"
require_relative "user_agent"

module Portage
  module Cli
    # The way back into a store from a saved record: its native UCP session,
    # else the configured adapter's. Shared by HandoffReconciler, OrderStatus
    # and PendingPayment, so all three keep the same promise that a hand-off
    # only host is never contacted.
    module StoreSession
      # No automated path back into the store: no native UCP manifest, and no
      # matching, configured platform adapter.
      class ReconnectError < StandardError; end
      class HandoffOnlyError < ReconnectError; end

      # HTTP statuses that say the store is having trouble, not that it
      # refused (Transports::Rest puts the status first in its message).
      TROUBLE = /\AHTTP (429|5\d\d)\b/
      REFUSED_TYPES = %i[bad_request unauthorized forbidden unprocessable_entity].freeze

      module_function

      # @return [Portage::Ucp::Client::Session]
      def connect(store_url, handoff_only: HandoffOnly.new)
        raise ReconnectError, "no store_url on this record" if store_url.to_s.empty?

        uri = URI.parse(store_url)
        raise HandoffOnlyError, "#{uri.host} is hand-off only — never contacted automatically" \
          if HandoffHost.restricted?(uri.host, handoff_only: handoff_only)

        native(uri) || AdapterSession.call(uri) ||
          raise(ReconnectError, "no automated path back into #{store_url}")
      end

      # Same `meta.ucp-agent.profile` Buy#agent_meta sends: a real UCP
      # server rejects any call without it, so leaving it off made every
      # native reconcile fail as "not found" (design-log §55).
      def agent_meta = { agent_profile: AgentProfileUrl.resolve }

      # Asks a store one read-only question, and says why when there is no
      # answer.
      # @yieldparam session [Portage::Ucp::Client::Session]
      # @return [Array(Object, nil, nil), Array(nil, String, String)] the
      #   answer, or an outcome (`not_found`, `store_refused`,
      #   `store_unreachable`, `handoff_only`) and the reason.
      def ask(store_url)
        answer = yield connect(store_url)
        return [nil, "not_found", nil] if answer.nil?
        return [answer, nil, nil] unless answer.is_a?(Hash) && Completion.error?(answer)

        failure(Portage::Ucp::Client::ServerError.new("no reason given", payload: answer))
      rescue StandardError => e
        failure(e)
      end

      def failure(error)
        outcome, reason =
          case error
          when HandoffOnlyError then ["handoff_only", error.message]
          when Portage::Ucp::Client::ServerError then [server_outcome(error), error.summary]
          when MCP::Client::ServerError then ["store_refused", error.message]
          when MCP::Client::RequestHandlerError
            [REFUSED_TYPES.include?(error.error_type) ? "store_refused" : "store_unreachable", error.message]
          else ["store_unreachable", error.message]
          end
        [nil, outcome, StoreText.line(reason)]
      end

      def server_outcome(error)
        return "store_unreachable" if error.message.match?(TROUBLE)

        codes = error.server_messages.map { |message| message[:code].to_s }
        missing = error.message.start_with?("HTTP 404") || codes.any? { |code| code.match?(/not_?found/i) }
        missing ? "not_found" : "store_refused"
      end

      def native(uri)
        Portage::Ucp::Client.discover(uri.to_s, headers: UserAgent.headers)
      rescue Portage::Ucp::Client::DiscoveryError
        nil
      end

      private_class_method :failure, :server_outcome, :native
    end
  end
end
