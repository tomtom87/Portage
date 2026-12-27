import { definePluginEntry } from "openclaw/plugin-sdk/plugin-entry";
import { askBeforeBuying } from "./approval.js";
import { resolveConfig } from "./config.js";
import { runTool } from "./execute.js";
import { createRunner } from "./runner.js";
import { allTools } from "./tools/index.js";

export default definePluginEntry({
  id: "portage",
  name: "Portage",
  description:
    "Search, compare and buy from online stores through the Portage CLI, with spending policy and per-payment approval enforced by Portage itself.",
  register(api) {
    // api.runtime is read when a tool runs, not here: some registration modes don't provide it.
    const config = resolveConfig(api.pluginConfig);
    const runner = createRunner(config, (argv, options) =>
      api.runtime.system.runCommandWithTimeout(argv, options),
    );
    if (config.askBeforeBuying) {
      // First in line, because OpenClaw keeps only the first approval request when several plugins ask.
      // A hook that throws or times out blocks the call.
      api.on("before_tool_call", (event) => askBeforeBuying(runner, event.toolName, event.params), {
        priority: 1000,
        timeoutMs: 60_000,
      });
    }
    for (const spec of allTools) {
      api.registerTool(
        {
          name: spec.name,
          label: spec.name,
          description: spec.description,
          parameters: spec.parameters,
          ...(spec.outputSchema ? { outputSchema: spec.outputSchema } : {}),
          async execute(_toolCallId: string, params: unknown) {
            return runTool(runner, spec, params);
          },
        },
        { name: spec.name, optional: spec.optional === true },
      );
    }
  },
});
