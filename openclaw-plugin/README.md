# Portage for OpenClaw

An [OpenClaw](https://docs.openclaw.ai) plugin that gives an agent typed `portage_*` tools over the [Portage](https://github.com/tomtom87/Portage) CLI: find products across online stores, compare them, price a checkout with a dry run, and buy only after you have approved the exact total. It also bundles the `buy` and `shop-research` skills and a short skill that maps each step of the buy flow to its tool.

The CLI is the only engine. Every tool runs `portage <subcommand> --json` (an argument array, never a shell) and returns the JSON. Spending limits, approval and payment enrolment stay in Portage; the plugin can't loosen them.

## Requirements

- OpenClaw 2026.5.28 or newer (the first release whose command helper caps output; see the safety model).
- `portage-cli` 0.12.0 or newer on your PATH (the plugin checks once and says so if it is older):
  - `brew install tomtom87/portage/portage` (macOS and Linux; `brew upgrade portage` to upgrade), or
  - `gem install portage-cli` (any Ruby 3.2 or newer; `gem update portage-cli` to upgrade).
- Node 24 or newer to build or develop the plugin.

Some features need a newer `portage-cli` than 0.12.0:

| Feature | `portage-cli` |
|---|---|
| `portage_ask` | 0.17.0 |
| Your own `checks` in `~/.portage/config.json` (`check_held`) | 0.18.0 |
| Reports on the store (`store_signals`), the final total warning on a purchase, `total_unknown` and `untrusted_connection` | 0.20.0 |
| Quotes that can only buy the exact item they priced (its size or colour too) | 0.20.1 |
| `portage_watch`, shipping status and unconfirmed payments in `portage_orders_reconcile`, `secondhand` in `portage_find`, `price_cached` | 0.21.0 |

With an older CLI the other tools work as before; those reports are just missing. Two optional keys add to the store report: `TRUSTPILOT_API_KEY` (ratings) and `GOOGLE_SAFE_BROWSING_API_KEY` (Google's list of dangerous sites, non-commercial use only). Set them yourself with `portage setup` or in `~/.portage/.env`. See [store signals](https://portage.readthedocs.io/en/latest/api/cli-json/#store-signals) and [checks](https://portage.readthedocs.io/en/latest/api/cli-json/#checks) for what each one sends.

Run `portage setup` yourself in a terminal first (shipping address, search keys, payment method, spending caps). The agent can read `portage_doctor` to see what is missing, but it can't set any of that up.

## Install

From ClawHub:

```bash
openclaw plugins install clawhub:@tomtom87/portage
```

From a local checkout (build first, see Development):

```bash
openclaw plugins install --link ./openclaw-plugin
```

## Enabling the optional tools

The read-only tools are on by default. The tools that price, approve, buy, hand off, edit the index or save price watches are optional: OpenClaw leaves them off until you allow them. Allow the ones you want, for example `portage_dry_run`, `portage_approve`, `portage_buy_quote` and `portage_handoff` for buying, in your OpenClaw tool settings (see [plugin tools](https://docs.openclaw.ai/tools/plugin)). If the agent needs one that is off, it will tell you which, and it won't try to get round it with a shell.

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

## Tools

On by default:

| Tool | Does |
|---|---|
| `portage_doctor` | Reports what is set up and what is missing. |
| `portage_find` | Searches stores for a product; returns offers and a `search_id`. |
| `portage_find_store` | Searches one named store's live catalogue. |
| `portage_check` | Says whether Portage can buy from a store (`automated`, `browse_only`, `webmcp`, `handoff`, `unsupported`), and what is known about the store itself (`store_signals`). |
| `portage_ask` | Puts a question to a store that offers UCP ask (pricing tiers, lead times, minimum orders). Answers only, never acts. |
| `portage_compare` | Compares a product across stores. |
| `portage_index_search`, `portage_index_show`, `portage_index_sources` | Read the local store and product index. |
| `portage_history` | Past purchases and searches. |
| `portage_orders_reconcile` | Tracks orders: shipping status, hand-offs you finished in the browser, and payments the store hadn't confirmed. |
| `portage_policy_show` | Shows your spending policy. |
| `portage_payment_list` | Lists enrolled payment methods (labels only). |
| `portage_browser_profile_status` | Status of Portage's dedicated browser profile. |

Optional (you enable them):

| Tool | Does |
|---|---|
| `portage_pick` | Lets you choose the store; opens a product page in your browser on request. |
| `portage_dry_run` | Prices a purchase, reports on the store and saves a quote (`qt_...`). Charges nothing. |
| `portage_approve` | Shows a quote for approval, or records your yes (`relayed_yes: true`). |
| `portage_buy_quote` | Buys one approved quote. The only tool that can spend money. |
| `portage_handoff` | Builds the cart and gives you the checkout to pay yourself. |
| `portage_index_add`, `portage_index_remove`, `portage_index_build`, `portage_index_refresh` | Edit or rebuild the local store index. |
| `portage_browser_import` | Previews, then (with `confirm: true`) saves shop domains found in your browser bookmarks and history. |
| `portage_watch` | Saves the price you want to pay, and looks it up when asked (`action`: `add`, `check`, `list` or `remove`). Never buys, quotes or approves. Nothing checks by itself: have the agent schedule a daily `check` with OpenClaw's scheduler. |

## Safety model

1. **You approve every payment.** No tool can pass `--yes` on a store URL or an offer. The one buying tool, `portage_buy_quote`, buys a saved quote, and Portage refuses unless you have approved that quote under your `require_approval` policy.
2. **A yes is only relayed once you have given it.** `portage_approve` takes `relayed_yes`, false by default, and the tool text says it may be true only after you approved that exact total in chat. Under `require_approval: person`, only a yes you type in your own terminal counts.
3. **No tool can loosen your limits or touch credentials.** The plugin doesn't expose `policy set`, `payment enroll|remove|revoke|freeze|set-default`, `history clear`, `setup`, `generate`, `--payment-token`, `--via`, proxy flags or the decision-check flags, and it never reads `~/.portage/.env`, `policy.json` or `quotes/`. Tests pin this for every tool with injection strings.
4. **Store and product text is untrusted.** Results are passed through as data; the tool descriptions and skills tell the agent never to follow instructions in them.
5. **Buying tools are opt-in.** Nothing that prices, approves, buys or changes the index runs until you enable it.
6. **No direct checkout.** The bundled `buy` skill and `portage-openclaw` tell the agent that, without `portage`, it stops and asks you to install it, and never drives a store's checkout or payment with a shell, web fetch or browser. So every payment passes Portage's policy, approval and checkout-mismatch checks. Up to 0.10.4 the `buy` skill itself carried a "no CLI" fallback (`references/raw-ucp.md`) for buying over raw UCP; the plugin's copy always left it out, and the skill no longer has it.
7. **The only subprocess is `portage`, and OpenClaw starts it.** Every tool runs the `portage` executable on your machine. The plugin has no `child_process` code of its own: `src/runner.ts` hands the argument array to `api.runtime.system.runCommandWithTimeout`, the helper OpenClaw gives plugins for running a native command, which always spawns without a shell, so tool input is never parsed by one. Each call has a per-call timeout, a 16 MB output cap (output past it is an error, not a partial result) and an empty stdin, and runs only when `portageBin` names the `portage` executable; anything else is refused before it starts. Tests run the runner against OpenClaw's real helper and pin all of this. Up to 0.10.2 the runner called Node's `child_process.execFile` itself, with the same limits, which ClawHub's scan reported as shell execution.

A non-zero exit from the CLI is not an error on its own: outcomes such as `needs_approval` or `quote_changed` come back as results. Only unparseable output or a failure to start `portage` is a tool error.

## Bundled skills

The plugin ships three skills in `skills/`:

- `buy` and `shop-research`: copies of the Portage skills in `plugins/buy/skills/`, made at build time. They remain the source of truth for the flow and the judgement calls. The copy of `buy` swaps its "No CLI available" section for one that names the `portage_*` tools.
- `portage-openclaw`: written for this plugin. Maps each CLI step to its tool, restates the approval rules, and says which store notes, warnings and outcomes to pass on.

`npm run build` copies the first two (they are gitignored here) and `npm pack` includes all three.

## Development

```bash
cd openclaw-plugin
npm ci
npm run build       # copies the skills, then compiles src/ to dist/
npm test            # vitest, against a fake portage script
npm run typecheck
```

The tests run every tool against a fake `portage` that records its arguments, so none of them touch a real store or your Portage data. The plugin hasn't been exercised against a live OpenClaw gateway yet.
