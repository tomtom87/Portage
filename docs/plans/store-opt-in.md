# A Store List That Portage Users Build Together

**Status:** Draft for approval, revised 2026-12-28. Nothing is built.

**Driver:** the published list (`portage-cli/known-stores/stores.json`) holds 41 brands from Wikidata, updated by hand. Tom wants a list that keeps itself current from what people's own Portage finds working or not working, and a way for stores to verify themselves.

**Decided by Tom, 2026-12-28:**

- Portage clients share results with each other, anonymously, over Nostr.
- Sharing is opt-in. Once on, it stays on, with no question per store.
- Reports say what works and what doesn't.
- A store doesn't need to do anything to be shared. A tag on its site is an optional upgrade to "verified".
- Portage shows the platform a store runs on, such as Shopify.

## How it works

1. A person turns sharing on once: `portage share on`, or yes in setup.
2. After a purchase attempt, Portage notes how far it got at that store. It sends that later as a small signed message to several public Nostr relays.
3. Other people's Portage reads recent messages about once a week and merges them into a local shared list.
4. When a search names one of those stores, `find` probes it live, as it does for any other candidate. **A report only says where to look. Portage's own check decides.**

Nostr is an open network of public relays. It needs no account and no server of ours.

**Build it in `portage-cli`, not in the OpenClaw plugin.** The plugin, the MCP server and the command line all run the CLI, so one version covers everyone. Buy results already pass through one method, `record_buy`. No background job is needed: a later `portage` command sends whatever is due.

## What a report says

| Field | Example |
|---|---|
| Store address | `https://shop.example` |
| Furthest step that worked | `quote`, `handoff` or `purchase` |
| Or what the store failed at | `no_checkout`, `store_error` or `unsupported` |
| How Portage connected | `native_ucp` or `webmcp` |
| Portage version | `0.24.0` |
| Day, and an expiry 90 days ahead | `2026-12-28` |

**Never sent:** what was bought or searched for, prices, order numbers, the exact time, or any name, account, address or installation ID.

**Never reported:**

- **Failures that are about the shopper:** a declined card, a spending limit, a missing payment token, a refused approval.
- **Stores that only appeared in search results.** Only a store where the person started a checkout, or where it failed, counts. This also keeps Shopify's catalogue results from being republished.
- **Stores known only from browser history or bookmarks,** and banks, webmail, local and private addresses. `BrowserImport::Filter` already recognises those.
- **The person's own store,** reached through their own adapter keys.
- **Any host on the person's "never share" list.** Setup points this out, because a store's name alone can be sensitive: health, adult or religious shops, for example.

## Privacy

"Anonymous" here means other users can't tell who sent a report. It isn't untraceable, and the setup text must say so.

- **A different key for each store,** worked out from a secret that stays on the person's machine. One person's reports about different stores can't be linked by key. A new report on the same store replaces the old one instead of adding to it.
- **Reports go out separately, at random times over the next few days.** Sent together, they would show one person's shopping.
- **A relay's operator can see the sender's IP address next to a store's name.** Reports must follow the person's Portage proxy settings, and stay unsent if they can't.
- **A small store might guess** which order a purchase report came from.
- `portage share status` shows what was sent and what is waiting. `portage share off` stops at once, drops what is waiting and asks relays to delete the rest. Relays may ignore that.

**Only a person turns it on.** An agent may explain the setting but not choose it. Setup's question:

> Help other Portage users find stores that work? Portage will share which stores you buy from and whether it worked. It never sends what you bought, what you paid or who you are. You can turn this off at any time.

## How far each signal can be trusted

`portage check`, `find` and the approval step already show warnings about a store (`StoreSignals`). These labels sit beside them.

| Label | Shown when | What it doesn't prove |
|---|---|---|
| **Known brand** | On the published Wikidata list | That today's site is safe |
| **You've bought here** | In the person's own history | |
| **Verified domain** | The store's tag is there when Portage looks | That the store is honest. A scam shop can verify its own domain. |
| **Reported working** | Recent reports say so | Anything on its own, because reports can be faked |
| **On Shopify** (or another platform) | Portage sees it on the store's own site | That the store is genuine. Anyone can open a Shopify shop. |

- **No label hides a warning,** skips an approval or counts as the person picking a store.
- **The number of purchases can't be proven.** One person can make thousands of keys, and hiding who reports also hides that. So say "reported working by other Portage users", never "500 purchases", and never "trusted" or "genuine".
- **The platform isn't sent.** Each Portage detects it from the store itself, so it can't be faked in a report. Platform detection exists (`Resolver.detect_platform`), but today it is skipped for stores that serve UCP themselves, so that needs a small change.

## Verified stores

A store can add this to its homepage `<head>`, naming its own host:

```html
<meta name="portage-store" content="shop.example">
```

- **It proves control of the domain.** Naming the host stops a copied theme from verifying a second site. The homepage must be `https`, and the tag's host must match the store's address exactly.
- **Nothing to submit.** Portage looks for the tag when it checks the store. Large stores can ignore it.
- `content="none"` asks to be left out. Portage then drops the store from the shared list and sends no reports about it. This matters because stores no longer agree before they are shared.
- **Why not a file under `/.well-known/`:** Shopify merchants reportedly [can't add files there](https://community.shopify.com/t/is-it-possible-to-edit-well-known-files-mobile-deeplinking-buy-sdk/417031) (a community answer, not Shopify's own docs), but they can edit their theme.
- On 2026-12-28 a test could read the homepage `<head>` of 40 of the 41 listed stores. `atari.com` answered 403.

## Abuse and spam

Anyone can send reports, so each rule below assumes some are false.

| Attack | Rule |
|---|---|
| "Doesn't work" reports against a rival | They never hide or remove a store. The live probe decides. |
| "Works" reports for a scam shop | It gets a label at most. The existing warnings and approvals still apply. |
| A generic or brand-like name. In a test on 2026-12-28, a listed `shoes.example` was asked about "running shoes", and `nike.example` about "nike trainers". | A shared store is asked only when the search contains its full address or a distinctive name. A category word, or a name matching a listed brand, needs the full address. |
| Sending every client to one victim's site | Reading the list contacts no store. Only a search that names a store does. |
| Pointing clients at private addresses | Accept `https` hosts with no path, and refuse any that resolve to a private address. Portage has no such guard today. |
| Flooding the relays | Cap how many reports are read and kept. If that isn't enough, require [proof of work](https://github.com/nostr-protocol/nips/blob/master/13.md) on each report. |
| Harmful text in a report | There is no free text. Unknown fields and values are dropped. |

**Shared stores don't join general searches.** A search like "running shoes" sends the shopper's words to each store asked, and only three stores per category are asked. Opening those places to anonymous reports would invite gaming.

A shared store drops off when its reports expire after 90 days.

## Why Nostr and not a DHT

| Need | BitTorrent DHT | Nostr relays |
|---|---|---|
| "Which stores were reported lately?" | Not supported. Lookups are by exact key. | [Supported](https://github.com/nostr-protocol/nips/blob/master/01.md): ask by message type |
| One current report per sender and store | Needs our own design | Built in: a newer message replaces the older one |
| Keep a report for weeks | [May expire after two hours](https://www.bittorrent.org/beps/bep_0044.html) unless re-announced | Relays store it. [Expiry dates](https://github.com/nostr-protocol/nips/blob/master/40.md) are optional for relays, so Portage also ignores old reports. |
| Hide the sender from other users | Other nodes see the IP address | Only the relay does |
| Work with a command that runs and exits | No, someone has to stay online | Yes |

**What it adds to the code:** a signing library and a secure WebSocket connection. For signing, the `bip-schnorr` gem is MIT and was updated in November 2026. The older `nostr` gem dates from April 2024 and brings more dependencies. Portage's own WebSocket code only talks to a local browser, so it needs extending or replacing.

## Compared with a beacon in the store adapters

| | Portage users report | Store adapter reports |
|---|---|---|
| Which stores | Any store someone tries to buy from | Only those running a Portage adapter |
| What it shows | Whether buying worked | Only that the adapter is installed |
| Store's effort | None | Install and turn on |
| Risk | Fake reports | Fake reports too. `portage buy` also loads these adapters on shoppers' machines, so a mistake could report from there. |

Not worth building now. The tag already gives stores a way to speak for themselves.

## Cost

$0, using public relays that accept messages without payment. They are run by volunteers, so send to several and expect some to refuse or disappear. The published list stays on GitHub and jsDelivr as the fallback.

## Phases

Each phase ships on its own and needs Tom's go-ahead.

**Phase 1: record and preview, nothing sent**
- `portage share on|off|status|preview`, the setup question and the "never share" list.
- Save the outcome of a buy that fails before checkout. History keeps only its message today.
- **Fix a gap in `Exporter`:** `index build --export` keeps stores found through Shopify's catalogue, so a contributed export could bring back the data 0.30.0 removed.
- *Done when* `preview` shows exactly what would be sent, and tests show that no shopper-side failure, product, price or excluded host can appear in it.

**Phase 2: send and receive over Nostr**
- Signing, relays, delayed sending, weekly reading, the local shared list, and the labels in `check` and `find`.
- The private-address guard and the name rule.
- Matching settings text for the OpenClaw plugin and MCP server. Read it against ClawHub's scanner rules in the release steps.
- *Done when* two separate machines share a store through a public relay, and false reports change nothing but a label.

**Phase 3: verified stores**
- The tag check, the "Verified domain" label, the `none` opt-out and a short page for store owners.

**Later, only if needed**
- `script/known-stores suggested`: well-reported stores that Tom can review and add to the published list.
- General searches for verified stores.

## Open decisions

1. **Should purchases be reported, or only that checkout works?** A purchase is the strongest sign, but it tells a relay's operator that someone at that IP address bought from that store. *Recommended:* include purchases, as Tom asked, and say so plainly in the setup question.
2. **What happens to the 41 Wikidata stores?** *Recommended:* keep them as "Known brand". They also give new installs something before any reports arrive.
3. **Which relays?** *Recommended:* choose three to five in Phase 2, after reading their rules, and let people change them.

## Not checked

- No message was sent to a relay. Which ones accept and keep these messages is unknown.
- `bip-schnorr` was looked up, not tried.
- Whether Shopify objects to people sharing which Shopify stores worked for them. The plan shares people's own results, not catalogue data, but nobody has asked.
- Whether store owners will add the tag.
