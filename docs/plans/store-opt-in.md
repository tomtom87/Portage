# A Store List That Portage Users Build Together

**Status:** Draft for approval, revised 2026-12-28. Nothing is built.

**Driver:** the published list (`portage-cli/known-stores/stores.json`) holds 41 brands from Wikidata, updated by hand. Tom wants a list that keeps itself current from what people's own Portage finds working or not working, and a way for stores to verify themselves.

**Decided by Tom, 2026-12-28:**

- Portage clients share results with each other, anonymously, over Nostr.
- Sharing is opt-in. Once on, it stays on, with no question per store.
- Reports say what works and what doesn't.
- A store doesn't need to do anything to be shared. A tag on its site is an optional upgrade to "verified".
- Portage shows the platform a store runs on, such as Shopify.
- People can import their browser history to fill their index, and share those stores as potentials that nobody has bought from yet.
- Portage works through the potentials in the background, running its store checks on them.

## How it works

1. A person turns sharing on once: `portage share on`, or yes in setup.
2. After a purchase attempt, Portage notes how far it got at that store. Stores can also come from an [import or a background check](#potential-stores). It sends each result later as a small signed message to several public Nostr relays.
3. Other people's Portage reads recent messages about once a week and merges them into a local shared list.
4. When a search names one of those stores, `find` probes it live, as it does for any other candidate. **A report only says where to look. Portage's own check decides.**

Nostr is an open network of public relays. It needs no account and no server of ours.

**Build it in `portage-cli`, not in the OpenClaw plugin.** The plugin, the MCP server and the command line all run the CLI, so one version covers everyone. Buy results already pass through one method, `record_buy`. No background job is needed: a later `portage` command sends whatever is due.

## What a report says

| Field | Example |
|---|---|
| Store address | `https://shop.example` |
| Furthest step that worked | `answers` (the store replied to Portage, nothing tried yet), `quote`, `handoff` or `purchase` |
| Or what the store failed at | `no_checkout`, `store_error` or `unsupported` |
| How Portage connected | `native_ucp` or `webmcp` |
| Portage version | `0.24.0` |
| Day, and an expiry 90 days ahead | `2026-12-28` |

**Never sent:** what was bought or searched for, prices, order numbers, the exact time, or any name, account, address or installation ID.

**Never reported:**

- **Failures that are about the shopper:** a declined card, a spending limit, a missing payment token, a refused approval.
- **Stores that only appeared in search results.** A store counts when the person tried to buy there, chose to share it from an import, or their Portage checked it in the background. This also keeps Shopify's catalogue results from being republished.
- **Imported stores the person hasn't agreed to share.** See [Potential stores](#potential-stores).
- **Banks, webmail, local and private addresses.** `BrowserImport::Filter` already recognises those.
- **The person's own store,** reached through their own adapter keys.
- **Any host on the person's "never share" list.** Setup points this out, because a store's name alone can be sensitive: health, adult or religious shops, for example.

## Potential stores

A potential is a store that answers Portage but that nobody has reported buying from. Potentials give the list something to grow from.

### Filling the list from browser history

`portage browser import` already does the first half. It reads history and bookmarks on the person's machine, drops banks, webmail and other non-shops, checks which sites answer `/.well-known/ucp`, and saves nothing until the person approves the list. Two steps are new:

1. **A second, separate question:** "Also share these 14 stores with other Portage users?" It lists every store, and the person can remove any. Saving to their own index doesn't imply sharing.
2. **The approved stores go out as `answers` reports,** a few a day at random times.

**This question is asked for each import, even with sharing turned on.** Turning sharing on covers stores a person buys from through Portage. Browser history covers everything they looked at, and could show their health, beliefs or home town. An import is something people run by hand now and then, so asking costs little.

- **The store's address is the only thing taken from history.** Pages, titles, visit counts and visit dates never leave the machine, nor does the fact that the store came from history.
- **An imported store looks the same as one found by a background check,** because both send `answers`. Other users can't tell who has visited a store. That cover is thin until enough people run background checks.
- Only stores that answered `/.well-known/ucp` are offered. Hand-off-only stores aren't.
- `index build --export` still leaves imported stores out.

### Checking in the background

`portage share check` takes the next few potentials and runs the checks Portage already has:

| Check | Needs |
|---|---|
| Answers `/.well-known/ucp`, and offers cart and checkout | Nothing |
| Platform, and from Phase 4 the verified tag, from the homepage | Nothing |
| Domain age, returns page, outdated software | Nothing |
| Google Safe Browsing, Trustpilot | The person's own keys, if set |

- **Portage has no background process.** An agent such as OpenClaw runs the command on its own scheduler, or the person adds a cron line. Price watches already work this way.
- **Its own setting, off by default,** because it visits stores from the person's connection and uses their API allowance.
- **At most 20 stores a day, picked at random,** so different people cover different parts of the list. A store checked recently by several others goes to the back. One that fails isn't tried again for 30 days.
- **Only Portage's own result is shared:** `answers`, or what failed. Google's and Trustpilot's answers stay on the machine. They are those services' data, and a shared "safe" result could be faked.
- **Background results never replace the check before paying.** They save time by dropping dead stores early. Google's terms also require [warnings to use data under 30 minutes old](https://developers.google.com/safe-browsing/terms), and its free service is for non-commercial use only.

**Vendor checks aren't included yet.** The `checks` hook that conformity and scam-list services use reads a checkout, and a potential store has none. Running those services over the list needs a new "store only" stage that sends them just the address. Vendors would have to support it.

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
| **Potential** | It answers Portage, but nobody has reported buying there | That buying works |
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
| Sending every client to one victim's site | Reading the list contacts no store. Only a search that names it, or a background check, does. Those checks are capped, random, and stop for 30 days after a failure. |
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

**Phase 3: potentials and background checks**
- The sharing question after `portage browser import`, and `portage share check` with its setting, daily cap and scheduler instructions.
- *Done when* an imported store reaches another machine only after its owner agrees, and tests show that no page, title, visit count or source label leaves the machine.

**Phase 4: verified stores**
- The tag in the store check, the "Verified domain" label, the `none` opt-out and a short page for store owners.

**Later, only if needed**
- `script/known-stores suggested`: well-reported stores that Tom can review and add to the published list.
- General searches for verified stores.
- A "store only" stage for vendor checks.

## Open decisions

1. **Should purchases be reported, or only that checkout works?** A purchase is the strongest sign, but it tells a relay's operator that someone at that IP address bought from that store. *Recommended:* include purchases, as Tom asked, and say so plainly in the setup question.
2. **What happens to the 41 Wikidata stores?** *Recommended:* keep them as "Known brand". They also give new installs something before any reports arrive.
3. **May sharing imported history be left permanently on too?** *Recommended:* no. Ask for each import, because history says far more about a person than purchases do.
4. **Should vendor checks run over potentials?** *Recommended:* later, once a vendor offers a check that needs only an address.
5. **Which relays?** *Recommended:* choose three to five in Phase 2, after reading their rules, and let people change them.

## Not checked

- No message was sent to a relay. Which ones accept and keep these messages is unknown.
- `bip-schnorr` was looked up, not tried.
- Trustpilot's limits on automated lookups. Read them before Phase 3.
- Whether Shopify objects to people sharing which Shopify stores worked for them. The plan shares people's own results, not catalogue data, but nobody has asked.
- Whether store owners will add the tag.
