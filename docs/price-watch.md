# Watch a price

{% include-markdown "../portage-cli/README.md" start="<!-- price-watch-start -->" end="<!-- price-watch-end -->" %}

## Through an agent

Ask in plain words: "tell me when that mug drops under $20". The
[`shop-research` skill](skills/shop-research.md) adds the watch and sets up the daily
check on the agent's own scheduler, if it has one. If it doesn't, it gives you the
cron line. When the price is right you get a message, and buying it still takes
your yes through the [`buy` skill](skills/buy.md).

An agent with no shell can use the [MCP server](cli-reference.md#mcp-server-portage-mcp)'s `watch_price`
tool, or `portage_watch` in the [OpenClaw plugin](skills/openclaw-plugin.md), which you
turn on first. Both do what `portage watch` does and need the same daily check.

The JSON each command prints: [CLI JSON reference](api/cli-json.md#watch).
