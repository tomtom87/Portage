# A Store List That Portage Users Build Together

**Status:** Draft for approval, revised 2026-12-28. Nothing is built.

**Driver:** the published list (`portage-cli/known-stores/stores.json`) holds 41 brands from Wikidata, updated by hand. Tom wants a list that keeps itself current from what people's own Portage finds working or not working, and a way for stores to verify themselves.

**Decided by Tom, 2026-12-28:**

- Portage clients share results with each other, anonymously, over Nostr.
- Sharing is opt-in. Once on, it stays on, with no question per store.
- Reports say what works and what doesn't.
- A store doesn't need to do anything to be shared. A tag on its site is an optional upgrade to "verified".
- Portage shows the platform a store runs on, such as Shopify.
- People can import their browser history to fill their index, and share those stores as potentials. Portage asks at each import, then asks again whether anything should be left out. People can also keep an allow list and a "never share" list.
- Stores get a grade. The top grade needs the tag, passed checks and purchases, not the tag alone.
- Stores don't expire. Each shows when it was last seen working.
- Vendor checks, once a person sets one up, run on every store.
- UCP Checker is a source of stores alongside Wikidata.
- People can host their own relay.
- Portage gets a background process, its first. Subscriptions will build on it later.

## How it works

1. A person turns sharing on once: `portage share on`, or yes in setup.
2. After a purchase attempt, Portage notes how far it got at that store. Stores can also come from an [import or a background check](#potential-stores). It sends each result later as a small signed message to several public Nostr relays.
3. Other people's Portage reads recent messages about once a day and merges them into a local shared list.
4. When a search names one of those stores, `find` probes it live, as it does for any other candidate. **A report only says where to look. Portage's own check decides.**

**A relay is a server that passes messages on,** a bit like a mail server. Portage hands a report to a few relays, and other people's Portage collects it from them. The network is called Nostr. It is open, needs no account, and anyone can run a relay.

**Build it in `portage-cli`, not in the OpenClaw plugin.** The plugin, the MCP server and the command line all run the CLI, so one version covers everyone. Buy results already pass through one method, `record_buy`.

## What a report says

| Field | Example |
|---|---|
| Store address | `https://shop.example` |
| Furthest step that worked, and the day | `answers` (the store replied, nothing tried yet), `quote`, `handoff` or `purchase` |
| Last failure, and the day | `no_checkout`, `store_error` or `unsupported` |
| How Portage connected | `native_ucp` or `webmcp` |
| Portage version | `0.24.0` |

The two days are separate because a newer report replaces the older one. Otherwise a routine background check would wipe out an earlier purchase.

**Never sent:** what was bought or searched for, prices, order numbers, the exact time, or any name, account, address or installation ID.

**Never reported:**

- **Failures that are about the shopper:** a declined card, a spending limit, a missing payment token, a refused approval.
- **Stores that only appeared in search results.** A store counts when the person tried to buy there, agreed to share it from an import, or their Portage checked it in the background. This also keeps Shopify's catalogue results from being republished.
- **Imported stores the person hasn't agreed to share.** See [Potential stores](#potential-stores).
- **Banks, webmail, local and private addresses.** `BrowserImport::Filter` already recognises those.
- **The person's own store,** reached through their own adapter keys.
- **Any store on the person's "never share" list.** It beats every other setting, for purchases too. Setup points this out, because a store's name alone can be sensitive.

## Potential stores

A potential is a store that answers Portage but that nobody has reported buying from. Potentials give the list something to grow from.

### Filling the list from browser history

`portage browser import` already does the first half. It reads history and bookmarks on the person's machine, drops banks, webmail and other non-shops, checks which sites answer `/.well-known/ucp`, and saves nothing until the person approves the list. Two steps are new:

1. **Choose:** "Share any of these 14 stores with other Portage users?" The person picks all, some or none. Saving to their own index doesn't imply sharing.
2. **Double check:** "Is there anything here you'd rather not share?" It shows the final list, with sensitive kinds of shop first: health care, religious, adult, weapons and tobacco. Portage's categories can spot these, but not every time. Anything taken out can go on the "never share" list.

Approved stores go out as `answers` reports, a few a day at random times.

**The two lists make this quicker:** stores on the allow list start ticked, and stores on the "never share" list aren't offered. Both questions are still asked at every import, even with sharing on, because browser history says far more about a person than purchases do.

- **The store's address is the only thing taken from history.** Pages, titles, visit counts and visit dates never leave the machine, nor does the fact that the store came from history.
- **An imported store looks the same as one found by a background check,** because both send `answers`. Other users can't tell who has visited a store. That cover is thin until enough people run background checks.
- Only stores that answered `/.well-known/ucp` are offered. Hand-off-only stores aren't.
- **The background process never reads the browser.** An import is always started by hand.
- `index build --export` still leaves imported stores out.

### Starting with UCP Checker's list

[UCP Checker](https://ucpchecker.com) tracks which stores answer `/.well-known/ucp`. Its [terms](https://ucpchecker.com/terms) treat its data in two ways:

| Data | May Portage use it? | Use |
|---|---|---|
| [Open dataset](https://huggingface.co/datasets/UCPChecker/ucp-merchants), a snapshot from April 2026 that is no longer updated | Yes, under CC BY 4.0, with credit | Starting list. It has 3,468 sites, including ones where no UCP file was found. |
| Live directory | Not in bulk without written permission | None, unless they agree |
| Live status of one store, by free API with no key | Meant for programs, within rate limits | One more store check |

- **Add it as `index build --sources ucpchecker`,** next to `wikidata`. Tom runs it, Portage probes each store again, and the ones that still answer go into the published list, labelled `ucpchecker` with the credit.
- **They start at D, Potential.** Being in the dataset shows a store served a UCP file in April. It says nothing about the shop, so "known brand" stays for Wikidata stores only.
- **The name rule under [Abuse](#abuse-and-spam) must cover the published list too** before these are added. Many more stores means many more names that match ordinary words.
- **Ask UCP Checker before shipping the live check.** Its terms ask for permission to use its data in a product, and it isn't clear whether looking up one store at a time counts. Ask about the live directory in the same message.

### Checking in the background

`portage share check` takes the next few stores and runs every check available:

| Check | Needs |
|---|---|
| Answers `/.well-known/ucp`, and offers cart and checkout | Nothing |
| Platform and tag, from the homepage | Nothing |
| Domain age, returns page, outdated software | Nothing |
| Google Safe Browsing, Trustpilot | The person's own keys, if set |
| UCP Checker's last result for the store | Their agreement, see above |
| Vendor checks, such as conformity or scam-list services | A service the person has set up and approved |

- **Its own setting, off by default,** because it visits stores from the person's connection and uses their API allowance.
- **At most 20 stores a day, picked at random,** so different people cover different parts of the list. A store checked recently by several others goes to the back. One that fails isn't tried again for 30 days.
- **Only Portage's own result is shared:** `answers`, or what failed. Answers from Google, Trustpilot, UCP Checker and vendors stay on the machine. They are those services' data, and a shared "safe" result could be faked.
- **Background results never replace the checks before paying.** They save time by dropping dead stores early. Google's terms also require [warnings to use data under 30 minutes old](https://developers.google.com/safe-browsing/terms), and its free service is for non-commercial use only.

**Vendor checks need a new "store" stage.** Today the `checks` hook runs only on a checkout. The new stage sends a vendor just the store's address, in the background and again before a purchase. A vendor's command has to say it supports the stage, because one that doesn't would fail and mark good stores as bad. The existing checkout stage stays as it is. Portage still ships no vendor of its own.

## The background process

`portage background on` makes the computer run `portage background run` every hour. That command does whatever is due, then exits.

| Job | How often | Runs only if |
|---|---|---|
| Send waiting reports | Hourly, one or two at a time | Sharing is on |
| Read new reports | Daily | Receiving is on |
| Check stores | Daily, up to 20 | Background checks are on |
| Check price watches | Daily | There are watches |
| Refresh unfinished orders | Daily | There are any |

- **The operating system does the scheduling.** Homebrew can run a command at an interval (`brew services`, using launchd or systemd), so the formula needs a few lines. For other installs, `background on` prints a cron line. Nothing stays in memory, and there is no crashed process to restart.
- **It replaces an earlier decision.** Design log §82 chose no background process because of the cost of installing and supervising one on every platform. Letting Homebrew do that removes most of the cost. Record the change there.
- **Off by default.** `portage background status` shows each job's last run and result, and `off` removes it.
- **One run at a time, with a time limit on each job.** A job that fails doesn't stop the others.
- **It never buys, approves or accepts anything.**
- Agents with their own scheduler, and Docker installs, can call `portage background run` instead.

### Subscriptions, later

The background process gives subscriptions somewhere to run, but it isn't enough to pay for them. Design log §22 found that a payment token works once, so nothing can be stored and charged next month. That needs a payment method the person saves with a payment provider, plus rules for changed prices and items that are out of stock.

A useful first version doesn't need any of that: when a repeat order is due, Portage prices it and asks. The person approves and pays as they do now. It needs its own plan.

## Privacy

"Anonymous" here means other users can't tell who sent a report. It isn't untraceable, and the setup text must say so.

- **A different key for each store,** worked out from a secret that stays on the person's machine. One person's reports about different stores can't be linked by key. A new report on the same store replaces the old one instead of adding to it.
- **Reports go out separately, at random times over the next few days.** Sent together, they would show one person's shopping.
- **Whoever runs a relay can see the sender's IP address next to a store's name.** That is the person's choice to make, so setup says it plainly. Reports follow Portage's proxy settings, and stay unsent if they can't. Someone who minds can use a proxy or [their own relay](#hosting-a-relay).
- **A small store might guess** which order a purchase report came from.
- `portage share status` shows what was sent and what is waiting. `portage share off` stops at once, drops what is waiting and asks relays to delete the rest. Relays may ignore that, and without an expiry date a report can stay there indefinitely.

**Only a person turns it on.** An agent may explain the setting but not choose it. Setup's question:

> Help other Portage users find stores that work? Portage will share which stores you buy from and whether it worked. It never sends what you bought, what you paid or your name. The servers that pass this on can see your IP address. You can turn this off at any time.

## Grades

Each Portage works out the grade itself, from what it has checked and what others report.

| Grade | Name | Needs |
|---|---|---|
| **A** | Fully verified | Everything for B, plus the store's tag. A known brand doesn't need the tag. |
| **B** | Proven | Everything for C, plus a purchase: the person's own, or reported by others |
| **C** | Checked | This Portage's checks passed in the last 30 days |
| **D** | Potential | Someone reported it. This Portage hasn't checked it yet. |
| **Caution** | | Any serious warning. It replaces the grade, whatever else is true. |

**Serious warnings:** listed by Safe Browsing, a failed certificate, a changed payee, a name that imitates a store the person uses, a domain under 90 days old, mostly bad reviews, software with known holes, or a vendor check that says no.

The grade always comes with its reasons:

> **B, Proven.** On Shopify. 7 of 10 checks run, all passed. Purchases reported by others. Last seen working 3 days ago.

- **A check that couldn't run is counted, not passed.** Someone without a Trustpilot key sees "7 of 10".
- **Last seen working** is the newest day anyone, including this Portage, reports success. Stores stay on the list however old that is. After six months without a success, A and B drop to C. If the last checks fail, the grade is replaced by "Not working since" and the date.
- **Known brand** means it is one of the published Wikidata stores. The 41 stay on the list.
- **The platform isn't sent.** Each Portage detects it from the store itself. Platform detection exists (`Resolver.detect_platform`), but today it is skipped for stores that serve UCP themselves, so that needs a small change.

**What a grade can't promise:**

- **Purchase reports can be faked.** One person can make thousands of keys, and hiding who reports also hides that. To slow this down, reported purchases count only once this Portage has been seeing them for 30 days. A patient scammer could still reach A.
- So a grade measures evidence, not honesty. It never hides a warning, skips an approval or counts as the person picking a store. Don't show a number of purchases, and don't use the words "safe", "trusted" or "genuine".

## Verified stores

A store can add this to its homepage `<head>`, naming its own host:

```html
<meta name="portage-store" content="shop.example">
```

- **It proves control of the domain,** and nothing more. That is why the tag alone doesn't earn an A. Naming the host stops a copied theme from verifying a second site. The homepage must be `https`, and the tag's host must match the store's address exactly.
- **Nothing to submit.** Portage looks for the tag when it checks the store. Large stores can ignore it.
- `content="none"` asks to be left out. Portage then drops the store from the shared list and sends no reports about it. This matters because stores no longer agree before they are shared.
- **Why not a file under `/.well-known/`:** Shopify merchants reportedly [can't add files there](https://community.shopify.com/t/is-it-possible-to-edit-well-known-files-mobile-deeplinking-buy-sdk/417031) (a community answer, not Shopify's own docs), but they can edit their theme.
- On 2026-12-28 a test could read the homepage `<head>` of 40 of the 41 listed stores. `atari.com` answered 403.

## Abuse and spam

Anyone can send reports, so each rule below assumes some are false.

| Attack | Rule |
|---|---|
| "Doesn't work" reports against a rival | They never hide or remove a store. The live probe decides. |
| "Works" reports for a scam shop | They can raise the grade, but slowly, and any warning replaces it. Approvals still apply. |
| A generic or brand-like name. In a test on 2026-12-28, a listed `shoes.example` was asked about "running shoes", and `nike.example` about "nike trainers". | A shared store is asked only when the search contains its full address or a distinctive name. A category word, or a name matching a listed brand, needs the full address. |
| Sending every client to one victim's site | Reading the list contacts no store. Only a search that names it, or a background check, does. Those checks are capped, random, and stop for 30 days after a failure. |
| Pointing clients at private addresses | Accept `https` hosts with no path, and refuse any that resolve to a private address. Portage has no such guard today. |
| Flooding the relays | Cap how many reports are read and kept, dropping the lowest grades and oldest dates first. If that isn't enough, require [proof of work](https://github.com/nostr-protocol/nips/blob/master/13.md) on each report. |
| Harmful text in a report | There is no free text. Unknown fields and values are dropped. |
| Dates in the future, to look fresh | Ignored. |
| A relay that hides reports | Read from several. Reports are signed, so a relay can drop one but not change it. |

**Shared stores don't join general searches.** A search like "running shoes" sends the shopper's words to each store asked, and only three stores per category are asked. Opening those places to anonymous reports would invite gaming.

## Why Nostr and not a DHT

| Need | BitTorrent DHT | Nostr relays |
|---|---|---|
| "Which stores were reported lately?" | Not supported. Lookups are by exact key. | [Supported](https://github.com/nostr-protocol/nips/blob/master/01.md): ask by message type |
| One current report per sender and store | Needs our own design | Built in: a newer message replaces the older one |
| Keep a report for weeks | [May expire after two hours](https://www.bittorrent.org/beps/bep_0044.html) unless re-announced | Relays store it, though each sets its own limits |
| Hide the sender from other users | Other nodes see the IP address | Only the relay does |
| Work with a command that runs and exits | No, someone has to stay online | Yes |

**What it adds to the code:** a signing library and a secure WebSocket connection. For signing, the `bip-schnorr` gem is MIT and was updated in November 2026. The older `nostr` gem dates from April 2024 and brings more dependencies. Portage's own WebSocket code only talks to a local browser, so it needs extending or replacing.

## Hosting a relay

Anyone can run a relay, and Portage lets people choose which ones they use:

- `portage share relays list|add|remove`.
- **Don't write a relay.** [`nostr-rs-relay`](https://github.com/scsibug/nostr-rs-relay) is MIT-licensed and active, and one setting limits it to Portage's kind of message. [`strfry`](https://github.com/hoytech/strfry) can also copy reports between relays. Portage adds a short guide and a sample config.
- **To help the network,** a relay needs a public address with `wss://` and has to stay on. A host can ask to be added to `known-stores/relays.json`, which Tom reviews like any other change. Portage picks a few from that list.
- **To keep it private,** a household or company can use only its own relay and share among themselves.
- Hosts see the IP addresses of people who use their relay. The guide should say so, and suggest keeping no logs.

Phase 3 can be tested on a relay running on one's own machine, so nothing has to be posted publicly first.

## Compared with a beacon in the store adapters

Store adapters such as `portage-ucp-shopify` could report instead. That would cover only stores running an adapter, and would show that it is installed, not that buying works. `portage buy` also loads these adapters on shoppers' machines, so a mistake could report from there. Not worth building now.

## Cost

$0 for Tom, using relays that accept messages without payment. Volunteers run them, so send to several and expect some to refuse or disappear. People who host a relay pay for their own. The published list stays on GitHub and jsDelivr as the fallback.

## Phases

Each phase ships on its own and needs Tom's go-ahead.

**Phase 1: record and preview, nothing sent**
- `portage share on|off|status|preview`, the setup question and the "never share" list.
- Save the outcome of a buy that fails before checkout. History keeps only its message today.
- **Fix a gap in `Exporter`:** `index build --export` keeps stores found through Shopify's catalogue, so a contributed export could bring back the data 0.30.0 removed.
- *Done when* `preview` shows exactly what would be sent, and tests show that no shopper-side failure, product, price or excluded host can appear in it.

**Phase 2: the background process**
- `portage background on|off|status|run`, the Homebrew formula lines, and the cron line for other installs.
- Move price watches and unfinished orders onto it, and update their docs.
- *Done when* it survives a restart on macOS and Linux, a failing job doesn't stop the rest, and tests show no job can reach the buying code.

**Phase 3: send and receive over Nostr**
- Signing, sending, reading, the local shared list, the relay settings and the hosting guide.
- The private-address guard and the name rule.
- Matching settings text for the OpenClaw plugin and MCP server. Read it against ClawHub's scanner rules in the release steps.
- *Done when* two machines share a store, first through our own relay and then a public one.

**Phase 4: checks and grades**
- `portage share check`, the "store" stage for vendor checks, the grades and "last seen working" in `check` and `find`.
- The store tag, the `none` opt-out and a short page for store owners.
- The `ucpchecker` source, and the live check if they agree.
- *Done when* each grade and each serious warning has a test, and faked reports alone can't move a store past D.

**Phase 5: stores from browser history**
- The two questions after `portage browser import`, and the allow list.
- *Done when* an imported store reaches another machine only after its owner agrees, and tests show that no page, title, visit count or source label leaves the machine.

**Later, only if needed**
- `script/known-stores suggested`: well-reported stores that Tom can review and add to the published list.
- General searches for verified stores.
- Subscriptions, in their own plan.

## Open decisions

1. **May I draft a message to UCP Checker for Tom to send?** It would ask about single-store lookups inside Portage, and whether a fresher list could be shared.
2. **Which public relays to start with?** *Recommended:* choose three to five in Phase 3, after reading their rules. Tom could host one too.
3. **Are these the right grade rules?** The 30-day and six-month limits are first guesses. *Recommended:* start with them and adjust once there are real reports.

## Not checked

- No message was sent to a relay. Which ones accept and keep these messages is unknown.
- `bip-schnorr` was looked up, not tried.
- Trustpilot's limits on automated lookups. Read them before Phase 4.
- `brew services` on Linux, and whether the background run finds the person's settings and keys.
- Whether any vendor supports a check on an address alone.
- Whether Shopify objects to people sharing which Shopify stores worked for them. The plan shares people's own results, not catalogue data, but nobody has asked.
- How many of the 3,468 sites had UCP in April, or still do.
- Whether store owners will add the tag.
