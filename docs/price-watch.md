# Watch a price

{% include-markdown "../portage-cli/README.md" start="<!-- price-watch-start -->" end="<!-- price-watch-end -->" %}

## Through an agent

Ask in plain words: "tell me when that mug drops under $20". The
[`shop-research` skill](skills/shop-research.md) adds the watch and sets up the daily
check on the agent's own scheduler, if it has one. If it doesn't, it gives you the
cron line. When the price is right you get a message, and buying it still takes
your yes through the [`buy` skill](skills/buy.md).

The JSON each command prints: [CLI JSON reference](api/cli-json.md#watch).
