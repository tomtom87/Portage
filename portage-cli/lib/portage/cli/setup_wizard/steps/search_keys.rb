require_relative "env_keys_step"

module Portage
  module Cli
    class SetupWizard
      module Steps
        # Step 2 (docs/plans/buy-skill-and-local-browser.md Phase 4): Brave
        # and Exa search keys, written to ~/.portage/.env. See
        # Doctor#search_backend_finding — with neither set, `find`/`buy`
        # with no URL only ever resolves DuckDuckGo's Instant Answer API,
        # which is keyless but only ever matches a specific brand/product
        # name, not an open-ended query ("coffee", "hiking boots").
        class SearchKeys < EnvKeysStep
          FIELDS = {
            "BRAVE_SEARCH_API_KEY" => "Brave Search API key",
            "EXA_API_KEY" => "Exa API key (optional, used first when set)"
          }.freeze

          def title = "Search API keys"
          def default_yes? = true

          private

          def intro
            "DuckDuckGo's free API is already active and needs no key, but only resolves a " \
              "specific brand/product name. Set Brave's key for real open-ended search, and to find " \
              "used items on resale sites (find --secondhand). If you set Exa's, Portage asks Exa first " \
              "and Brave only when Exa finds nothing. Google is ending its search API on 2027-01-01, so " \
              "it's no longer offered here. No key is echoed back; Enter keeps whatever's already set."
          end

          def unchanged_message = "Left search API keys unchanged."
          def secret?(_var) = true
        end
      end
    end
  end
end
