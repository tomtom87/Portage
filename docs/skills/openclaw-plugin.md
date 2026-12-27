# OpenClaw plugin

A native [OpenClaw](https://docs.openclaw.ai) plugin that gives an agent typed `portage_*` tools over the `portage` CLI, in place of putting `portage` shell commands together from the [`buy`](buy.md) skill's text. It bundles the `buy` and [`shop-research`](shop-research.md) skills and adds a short third skill, `portage-openclaw`, that maps each step of the buy flow to its tool. It sits on top of the same CLI as every other agent route, so the CLI's spending policy and approval checks apply unchanged.

The plugin's own [README](https://github.com/tomtom87/Portage/blob/main/openclaw-plugin/README.md) has the full tool tables. This page covers what you need to install and run it.

## Install

You need OpenClaw 2026.5.28 or newer and `portage-cli` 0.12.0 or newer on your `PATH`. The plugin checks the CLI version once and says so if it is older.

```bash
brew install tomtom87/portage/portage   # macOS and Linux; brew upgrade portage to upgrade
# or
gem install portage-cli                 # any Ruby 3.2 or newer; gem update portage-cli to upgrade
```

Some features need a newer `portage-cli` than 0.12.0:

| Feature | `portage-cli` |
|---|---|
| `portage_ask` | 0.17.0 |
| Your own `checks` in `~/.portage/config.json` (`check_held`) | 0.18.0 |
| Reports on the store (`store_signals`), the final total warning on a purchase, `total_unknown` and `untrusted_connection` | 0.20.0 |
| Quotes that can only buy the exact item they priced (its size or colour too) | 0.20.1 |
| `portage_watch`, shipping status and unconfirmed payments in `portage_orders_reconcile`, `secondhand` in `portage_find`, `price_cached` | 0.21.0 |

With an older CLI the other tools work as before; those reports are just missing. Two optional keys add to the store report: `TRUSTPILOT_API_KEY` (ratings) and `GOOGLE_SAFE_BROWSING_API_KEY` (Google's list of dangerous sites, non-commercial use only). Set them yourself with `portage setup` or in `~/.portage/.env`. See [store signals](../api/cli-json.md#store-signals) and [checks](../api/cli-json.md#checks) for what each one sends.

Run `portage setup` yourself in a terminal first (shipping address, search keys, payment method, spending caps). The agent can read `portage_doctor` to see what is missing, but it can't set any of that up.

Then install the plugin from ClawHub:

```bash
openclaw plugins install clawhub:@tomtom87/portage
```

To install from a local checkout instead, build it first (`npm ci && npm run build` in `openclaw-plugin/`, Node 24 or newer) and use `openclaw plugins install --link ./openclaw-plugin`.

## Config

Set these under the plugin's config in OpenClaw:

| Key | Default | What it does |
|---|---|---|
| `portageBin` | `portage` | Path or name of the `portage` executable. It must be `portage` itself, or a path ending in `/portage`: the plugin refuses to start anything else. |
| `timeoutSeconds` | `120` | Per-call timeout. Index builds, `--wait` hand-offs and a check of every price watch get a longer fixed ceiling of their own. Raise it if you run several slow `checks` (each may take 30 seconds). |
| `askBeforeBuying` | `false` | Before every purchase, OpenClaw asks you to approve or deny it in your chat. See [below](#approve-or-deny-each-purchase-in-your-chat). |

## Approve or deny each purchase in your chat

By default the agent asks for your yes in the chat and passes it on. Turn on `askBeforeBuying` and OpenClaw also asks you itself, right before each purchase, so the last yes comes from you and not from the agent:

```bash
openclaw config set plugins.entries.portage.config.askBeforeBuying true
```

Restart the gateway if it doesn't pick the change up. The request shows the item, store, quantity and total from Portage's saved quote, never from what the agent says. If the quote can't be read, the purchase is blocked and you aren't asked. Your choices are allow once or deny. There is no "always allow": one yes covers one purchase. If you deny, or don't answer within 5 minutes, nothing is bought.

It is an extra step, not a replacement. Your spending policy and `require_approval` still apply, and tapping approve does not count as `require_approval: person`, which still needs a yes in your own terminal. It covers `portage_buy_quote` only, so it can't stop an agent with shell access from running `portage` directly.

Where you can answer, [according to OpenClaw](https://docs.openclaw.ai/tools/exec-approvals-advanced):

| Where | How |
|---|---|
| Discord, Slack, Telegram, QQ bot, Google Chat | Buttons, once the channel has approvers set |
| OpenClaw's Web UI and terminal UI | In the app |
| Matrix | Reactions |
| WhatsApp, Signal | Reactions, only when `approvals.plugin` sends requests there |
| Microsoft Teams and other chats | Type the `/approve` command shown in the request |

Leave the setting off if you have none of these. With nowhere to ask, OpenClaw blocks the purchase, and that includes scheduled runs and one-off command-line runs. To send requests to a particular chat, see [plugin permission requests](https://docs.openclaw.ai/plugins/plugin-permission-requests).

## Read-only and opt-in tools

The read-only tools are on by default: `portage_doctor`, `portage_find`, `portage_find_store`, `portage_check`, `portage_ask`, `portage_compare`, `portage_index_search`, `portage_index_show`, `portage_index_sources`, `portage_history`, `portage_orders_reconcile`, `portage_policy_show`, `portage_payment_list` and `portage_browser_profile_status`. They search and report; none of them prices a purchase, buys, or writes anything.

The tools that price, approve, buy, hand off, open a browser, change the index or save price watches are optional, and OpenClaw leaves them off until you allow them in its tool settings (see [plugin tools](https://docs.openclaw.ai/tools/plugin)): `portage_pick`, `portage_dry_run`, `portage_approve`, `portage_buy_quote`, `portage_handoff`, `portage_index_add`, `portage_index_remove`, `portage_index_build`, `portage_index_refresh`, `portage_browser_import` and `portage_watch`. To buy, you typically allow `portage_dry_run`, `portage_approve`, `portage_buy_quote` and `portage_handoff`.

To [watch a price](../price-watch.md), allow `portage_watch`. It saves a target, looks it up when called, and never buys. Nothing checks by itself, so have the agent schedule a daily `check` with OpenClaw's own scheduler.

The guardrails are the CLI's, and the plugin can't loosen them:

- No tool passes `--yes` on a store URL or an offer. The one buying tool, `portage_buy_quote`, buys a saved quote, and Portage refuses unless you have approved that quote under your `require_approval` policy.
- `portage_approve` only relays a yes (`relayed_yes: true`) after you approved that exact total in chat.
- Spending policy, payment enrolment, history clearing and setup are not exposed at all, and the plugin never reads `~/.portage/.env`, `policy.json` or `quotes/`.
- Store and product text is passed through as untrusted data.
- The only program the plugin runs is `portage`, and OpenClaw's own command helper starts it: an argument array, never a shell, with a timeout and an output cap.

See [You pick the store and approve the total](buy.md#you-pick-the-store-and-approve-the-total) for the flow, and the [security model](https://github.com/tomtom87/Portage/blob/main/openclaw-plugin/README.md#safety-model) in the plugin README for the pinned guardrails.

## Bundled skills

The plugin ships three skills:

- [`buy`](buy.md) and [`shop-research`](shop-research.md): copies of the Portage skills, made at build time, so the flow and the judgement calls stay in one place. The copy of `buy` swaps its "No CLI available" section for one that names the `portage_*` tools: without `portage`, the agent stops and asks the user to install it, and never creates or pays a checkout itself outside Portage's checks.
- `portage-openclaw`: written for this plugin. It maps each CLI step in the buy flow to its tool, tells the agent to prefer the tools over a shell, restates the approval rules, and says which store notes, warnings and outcomes to pass on.
