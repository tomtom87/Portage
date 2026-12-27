require_relative "env_keys_step"

module Portage
  module Cli
    class SetupWizard
      module Steps
        # Optional keys for StoreSignals, written to ~/.portage/.env. The
        # rest of that report needs no key.
        class StoreChecks < EnvKeysStep
          FIELDS = {
            "TRUSTPILOT_API_KEY" => "Trustpilot API key (store ratings)",
            "GOOGLE_SAFE_BROWSING_API_KEY" => "Google Safe Browsing API key (known dangerous sites)"
          }.freeze

          def title = "Store checks"
          def default_yes? = false

          private

          def intro
            "Before you pay a store, Portage already tells you how old its domain is, whether its " \
              "name looks like a store you use, and whether it has a returns policy. With your own " \
              "keys it can also look up the store on Trustpilot and on Google's list of dangerous " \
              "sites (free for non-commercial use). Each service is sent the store's domain and " \
              "nothing about you. Neither key is echoed back; Enter keeps whatever's already set."
          end

          def unchanged_message = "Left store check keys unchanged."
          def secret?(_var) = true
        end
      end
    end
  end
end
