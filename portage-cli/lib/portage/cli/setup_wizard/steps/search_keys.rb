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
            "EXA_API_KEY" => "Exa API key"
          }.freeze

          def title = "Search API keys"
          def default_yes? = true

          private

          def intro
            "Add one key here for good results. Without one, Portage searches only Shopify's catalogue, stores " \
              "it already knows and exact brand names, and can't look for used items (find --secondhand).\n\n  " \
              "Brave: https://api-dashboard.search.brave.com\n  " \
              "Exa:   https://exa.ai\n\n" \
              "One is enough. With both, Portage asks Exa first, and Brave if Exa finds nothing. Either may charge " \
              "per search. Keys aren't shown as you type; Enter keeps what's already set."
          end

          def unchanged_message = "Search keys unchanged. Run `portage setup` any time to add one."
          def secret?(_var) = true
        end
      end
    end
  end
end
