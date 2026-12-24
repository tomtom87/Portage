require_relative "config"
require_relative "handoff_agents"

module Portage
  module Cli
    # Third-party checks the shopper opted into: any executable that reads a
    # checkout summary and says whether to hold the purchase. Vendor-neutral
    # on purpose — a scam list, a conformity service or a house rule all plug
    # in the same way, and Portage ships none of them.
    #
    # Config shape (~/.portage/config.json), the same as `handoff_agents`:
    #   "checks": {
    #     "acme": { "command": ["acme-portage-check"], "approved": true }
    #   }
    #
    # Contract: one JSON object on stdin (ConfidenceState's allowlisted
    # summary plus `stage`, "dry_run" or "buy", and `quote_id` on a
    # `buy --quote` run). Exit 0 lets it through. Any other exit holds it,
    # with stderr (else stdout) as the reason. The process gets
    # HandoffAgents::Command's scrubbed environment and timeout.
    #
    # Additive only, and fails closed: Buy runs these after every gate of its
    # own, so a pass never allows what those would stop, and a check that
    # crashes, times out or can't start holds the purchase. Checks run in
    # config order and stop at the first hold, so later ones are sent nothing.
    class Checks
      CONFIG_KEY = "checks".freeze

      # @param config [Config, nil] nil loads the real one, on first use.
      def initialize(config: nil)
        @config = config
      end

      # @yieldreturn [Hash] the state to send, built only if a check will run.
      # @return [Hash, nil] nil when no approved check is configured.
      #   Otherwise `proceed:`, `reason:` (nil or "check_held"), `check:` (the
      #   one that held) and `error:` (what it said).
      def call
        approved = entries.select { |_name, entry| approved?(entry) }
        return nil if approved.empty?

        state = yield
        approved.each do |name, entry|
          error = HandoffAgents::Command.new(entry["command"], label: "check").call(state)
          return held(name, error) if error
        end
        { proceed: true, reason: nil, check: nil, error: nil }
      rescue StandardError => e
        # A real checkout exists by now, so an unreadable config must hold
        # it and still leave a report, not escape as a backtrace.
        held(nil, e.message)
      end

      # What `portage doctor` reports.
      # @return [String, nil]
      def configuration_problem
        unapproved = entries.reject { |_name, entry| approved?(entry) }.keys
        return "#{unapproved.join(', ')} won't run without \"approved\": true" if unapproved.any?

        empty = entries.select { |_name, entry| Array(entry["command"]).empty? }.keys
        "#{empty.join(', ')} has no \"command\", so every purchase is held" if empty.any?
      rescue StandardError => e
        e.message
      end

      private

      def entries
        raw = (@config ||= Config.load).get(CONFIG_KEY)
        return {} if raw.nil?
        raise ArgumentError, "config.json's \"#{CONFIG_KEY}\" must be an object" unless raw.is_a?(Hash)

        raw
      end

      def approved?(entry) = entry.is_a?(Hash) && entry["approved"] == true

      def held(name, error) = { proceed: false, reason: "check_held", check: name, error: error }
    end
  end
end
