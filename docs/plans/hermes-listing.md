# Hermes plugin catalog listing

**Status:** ready to submit once `hermes-plugin/` is on `main`. Not tried in a live Hermes install. **The owner submits this from their personal account.**

Rules and schema: [`plugin-catalog/README.md`](https://github.com/NousResearch/hermes-agent/blob/main/plugin-catalog/README.md), read at `95e707d`. Check them again before submitting.

## The entry

`plugin-catalog/portage.yaml` in `NousResearch/hermes-agent`:

```yaml
name: portage
repo: https://github.com/tomtom87/Portage
sha: REPLACE_WITH_40_CHARACTER_COMMIT_SHA
subdir: hermes-plugin
description: Find and buy products from online stores through the portage CLI's MCP server, with spending caps and your approval on each purchase.
maintainer: tomtom87
tier: community
category: tools
version: "0.1.0"
docs_url: https://portage.readthedocs.io/en/latest/skills/hermes/
capabilities:
  provides_tools: []
  provides_hooks: []
  provides_middleware: []
  requires_env: []
```

The capability lists are empty because the package registers nothing itself; the tools come from the MCP server.

## Steps

1. Merge `hermes-plugin/` to `main`. Take the merge commit's full SHA (`git rev-parse origin/main`).
2. In a real Hermes install, at that commit: `hermes plugins validate /path/to/Portage/hermes-plugin --install-deps`. Fix every failure and read the warnings.
3. Try it: `hermes plugins install tomtom87/Portage/hermes-plugin --enable`, then ask Hermes to search for something. Portable packages install disabled unless enabled.
4. From your personal account, fork `NousResearch/hermes-agent` and add only `plugin-catalog/portage.yaml`, with the SHA filled in.
5. Open the PR. Use the description below. CI must pass, then a maintainer reviews and merges.

## PR description

> Portage: find and buy from online stores, with the shopper approving. A portable Agent Plugin holding one stdio MCP server declaration (`portage mcp`) and no code.
>
> Disclosure: needs the `portage-cli` gem (0.14.0 or newer), installed separately by the user; Portage does not install it. It runs as a long-lived local process, calls online stores and search services, can open the browser and run a browser subprocess for checkouts, reads and writes `~/.portage/` (settings, shipping address, API keys, spending policy, history), and can charge a payment method the user enrolled, within their spending policy and after approval.

## Rules it must meet

| Rule | How this entry meets it |
|---|---|
| Full 40-character commit SHA; a new PR for every bump | Fill in step 1. Keep the commit reachable. |
| Submitted by the owner or a major contributor | The owner's personal account. |
| File named after `name` | `portage.yaml`. |
| Manifest loads at the pin | `plugin.json` and `mcp.json` in `hermes-plugin/`. |
| `version` matches the pinned code | Same as `hermes-plugin/plugin.json`. |
| No self-updating code, binaries or core overrides | The package has no code. |
| Declared capabilities match | Empty; nothing is registered. |
| Install security scan | Run by step 2. A `dangerous` verdict fails; `caution` is read by the reviewer. |
| Credentials and approvals | Nothing reads Hermes's stores or turns off its approvals. Portage reads its own `~/.portage/.env`. |
| Risky behaviour disclosed | PR description and `hermes-plugin/README.md`. |
| `tier` | `community`; only Nous sets the others. |

## Why the skills aren't in the package

Hermes's portable package loader skips a `SKILL.md` whose `metadata` holds anything but string values, and ours holds OpenClaw's nested block. Users install the skills with `hermes skills install` (see the guide). The package is also outside `plugins/buy/` on purpose: dotagents treats a root `plugin.json` as the plugin's main manifest, which would change what `plugins/buy` installs elsewhere.
