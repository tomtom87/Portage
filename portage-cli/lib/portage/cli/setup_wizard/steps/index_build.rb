module Portage
  module Cli
    class SetupWizard
      module Steps
        # Step 5 (docs/plans/buy-skill-and-local-browser.md Phase 4):
        # `portage index build` (Phases 2b-2c). Opt-in and off by default —
        # it sends a request to each store in stores.yml.
        # Delegates to Cli.run_index_build so the command's own sources,
        # probe cap and progress output are exactly what a direct
        # `portage index build` would give.
        class IndexBuild
          def initialize(prompt:) = @prompt = prompt

          def title = "Local store index"
          def default_yes? = false

          def call
            @prompt.say("Checks each store in your ~/.portage/stores.yml with a single /.well-known/ucp probe " \
                        "and saves the ones that answer to ~/.portage/index, for `find` to route by. Without " \
                        "a stores.yml there is nothing to build: add stores with `portage index add URL`.")
            return unless @prompt.confirm("Run `portage index build` now?", default: false)

            Portage::Cli.send(:run_index_build, [], refresh: false)
          end
        end
      end
    end
  end
end
