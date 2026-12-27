# Hermes Agent

Use Portage from [Hermes Agent](https://github.com/NousResearch/hermes-agent) by Nous Research, as an MCP server (recommended) or as skills.

This page is written from Hermes's documentation and source. It hasn't been tried in a live Hermes install.

## Install the CLI first

On the machine that runs Hermes, as the same user:

```bash
brew install tomtom87/portage/portage   # macOS and Linux
# or
gem install portage-cli                 # any Ruby 3.2 or newer
portage setup                           # run this yourself, in a terminal
```

The MCP server needs `portage-cli` 0.14.0 or newer.

## MCP server (recommended)

```bash
hermes mcp add portage --command portage --args mcp
```

`--args` has to come last. Hermes connects, lists the tools and asks which to enable.

Start with this route: it is one command, the agent gets typed tools, and there is no skill scan to get past. Every purchase still goes through Portage's spending policy and approval.

**Keys go in `~/.portage/.env`.** Hermes starts a stdio server with only a short list of your environment variables, `PATH` and `HOME` among them. A search key or `PORTAGE_*` setting exported only in your shell doesn't reach Portage. `portage setup` writes to `~/.portage/.env`, which Portage reads through `HOME`.

If Hermes can't find `portage`, give the full path from `which portage` after `--command`.

## Skills

The `buy` and `shop-research` skills teach the agent the flow and run `portage` in Hermes's terminal:

```bash
hermes skills install tomtom87/Portage/plugins/buy/skills/buy
hermes skills install tomtom87/Portage/plugins/buy/skills/shop-research
```

Each command takes the whole skill folder, including the files `buy` links to. Keep Hermes's terminal on the local backend (the default): in a container or over SSH, `portage` and your `~/.portage` aren't there.

Hermes scans a skill from GitHub before installing it and may refuse. Read what it reports before deciding; `--force` overrides a caution.

Hermes no longer installs from ClawHub, so use the GitHub paths above, not the `portage-buy` listing.

## Approvals

Portage decides what may be bought. By default (`require_approval: any`) the agent passes your yes on to it. To make a purchase wait until you type yes in your own terminal:

```bash
portage policy set --require-approval person
```

Hermes can also ask you before every call to the MCP server, searches included:

```bash
hermes config set mcp_servers.portage.trust untrusted
```

YOLO mode and `approvals.mode: off` skip that Hermes prompt. They don't change Portage's policy.

## Scheduled tasks

A Hermes cron job runs with nobody there to say yes. Keep scheduled jobs to searches, order status and price watches (`portage watch check --json`, or the MCP server's `watch_price` tool with `action: check`, which never buy: see [Watch a price](../price-watch.md)), and set `require_approval` to `person` first so that a job can't approve a purchase for you.
