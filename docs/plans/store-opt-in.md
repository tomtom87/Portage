# Stores Add Themselves to the Published List

**Status:** Draft for approval, 2026-12-28. Nothing is built.

**Driver:** the published list (`portage-cli/known-stores/stores.json`) holds 41 brands from Wikidata. None of them asked to be on it. Tom wants a list built with stores' consent.

**Decided by Tom, 2026-12-28:**

- A store submits its address and its own site confirms it. Nothing in a store's software reports in.
- People who use Portage through OpenClaw can share viable stores with each other: Portage to Portage, anonymous, opt-in, with a prompt to help the project.

## Recommendation

1. **Stores:** a GitHub issue form, one tag on the store's homepage, and a check command Tom runs before listing.
2. **People:** the OpenClaw plugin asks whether to share a store. A yes sends a small anonymous message, a beacon, that other opted-in OpenClaw users receive.
3. **Carry beacons over Nostr, not a BitTorrent-style DHT.** Nostr is an open network of public relays that needs no account or server of ours. The reasons are [below](#why-nostr-and-not-a-dht).

The store's tag is required in both. Nobody can share a store that hasn't agreed, which is what makes anonymous messages safe to accept.

## How a store joins

1. The store adds this to its homepage `<head>`, naming its own host:

   ```html
   <meta name="portage-store-list" content="shop.example">
   ```

2. It opens the "List my store" issue and gives its address.
3. Tom runs `portage index check-listing https://shop.example`. The store can run it first.
4. If it passes, Tom adds the entry, commits, merges and runs `rake jsdelivr:purge[known_stores]`. The merge publishes it.

**The tag is both the proof and the consent.** Only someone who controls the site can add it, so it doesn't matter who opened the issue. Naming the host stops a copied theme from opting in a second site.

**Why a homepage tag and not a file under `/.well-known/`:** Shopify merchants reportedly [can't add files there](https://community.shopify.com/t/is-it-possible-to-edit-well-known-files-mobile-deeplinking-buy-sdk/417031) (a community answer, not Shopify's own docs), but they can edit their theme. On 2026-12-28 Portage could read the homepage `<head>` of 40 of the 41 listed stores; `atari.com` answered 403. A DNS record is a possible second method if real stores can't use the tag.

## What the check does

| Step | Passes when |
|---|---|
| Address | It is `https`, has no path or login in it, and resolves to a public address. The same goes for every redirect. |
| Tag | The homepage, after redirects, has the tag, and its host equals the submitted host exactly. |
| UCP | `Client.discover` succeeds on that exact address, and the store advertises catalog. |
| Live search | One `search_catalog` call returns a product. A manifest alone doesn't show that the store works. |
| Warnings for Tom | New domain or Safe Browsing hit (`StoreSignals`), hand-off-only host, or a risky name (see [Abuse](#abuse-and-spam)). |

- **Use `Client.discover`, not `portage check`, for the UCP step.** `check` follows redirects to the manifest and `discover` doesn't, so `check` can pass an address that `find` can't use.
- **The public-address rule is new code.** Portage has no such guard today, and this command opens addresses sent by strangers on Tom's machine.
- **The form's text is untrusted.** Quote the address in the shell. An agent handling the issues treats their text as data.

## Leaving, and going stale

`script/known-stores verify` re-checks every opted-in store. There is no CI, so it runs when Tom runs it: add it to the release steps.

| Found | Action |
|---|---|
| Page loads, tag gone | Remove now. Consent was withdrawn. |
| Page blocked or down, or UCP fails | Keep until `last_verified` is 30 days old, then remove at the next run. |
| Removal issue for an opted-in store | Ask the store to delete the tag, then re-check. This stops a rival from removing it. |
| Removal issue for a Wikidata store | Remove without proof. Add the host to `known-stores/declined.txt`, so a later Wikidata build doesn't bring it back. |

After a removal is merged and purged, installs drop the store at their next weekly fetch. One that can't fetch keeps its old copy.

**Removal isn't erasure.** The address stays in git history, in the public issue and possibly in old jsDelivr copies. The form must say so.

## What is sent and stored

| | Sent | Stored in public |
|---|---|---|
| Store | Its address, in an issue it opens | Address, capabilities, `sources: ["opt_in"]`, date checked. The issue shows the GitHub account that opened it. |
| OpenClaw user who shares a store | That store's address and an expiry date, to public relays | The same, on the relays, until it expires |
| OpenClaw user who receives | A request to the relays, then a visit to each new store to check it | Nothing |
| Everyone else | Nothing new | Nothing |

- Everything is off until someone turns it on. No installation ID and no counting.
- Never shared: searches, purchases, prices, products, browser history or anything about the shopper.
- The store form asks for no email address or contact name.

## Abuse and spam

**A listed store receives shoppers' search words,** because `find` sends the query to each store it asks. That makes a listing worth gaming. Both routes below were reproduced on 2026-12-28 with a test list:

| Trick | Result today | Rule |
|---|---|---|
| A generic or brand-like name | `shoes.example` is asked about "running shoes", and `nike.example` about "nike trainers" | Warn when the first part of the host is a category keyword or matches a listed store. Tom decides. |
| Claiming a heavy category weight | The highest weight takes one of only three places per category | No categories for opted-in stores at first. They are asked only when a search names them, like the 41 today. |

- **Spam issues** fail the tag check and get closed. Tom merges every entry.
- **A store that turns bad later** is caught only at the next `verify`, or when someone reports it.
- **A listing isn't an endorsement.** Entries stay untrusted: they never count as a store the shopper picked, and never skip an approval.

## Portage-to-Portage beacons

### Asking for help

- **Off by default.** Setup asks once: "Help other Portage users find stores that work? You approve each store, and your name is never sent."
- **Then one question per store,** after a search or purchase used a store that has the tag and isn't on the published list. At most one question a week, and never twice for the same store.
- **The person answers, not the model.** Use OpenClaw's own approval request, as `askBeforeBuying` does. If there is nowhere to ask, or no answer, nothing is sent.
- **The question shows exactly what is sent:** "Share `shop.example` with other Portage users? Only this address is sent."
- Plugin settings turn sharing, receiving and the questions off separately.

### Sending

A beacon holds the store's address and an expiry 30 days ahead. It has no text, category, price, product or reason.

- **A new random key signs each beacon,** so two beacons from one person can't be linked by key.
- **It goes out at a random time within a day,** so it doesn't reveal when someone shopped.
- Stores found only through browser history or bookmarks, or through Shopify's catalogue, are never offered for sharing.

### Receiving

Each opted-in OpenClaw gateway reads new beacons daily and trusts none of them. It runs `check-listing` on each address itself. Stores that pass go into the local index with the source `peer`; the rest are dropped.

- A store with a risky name (see [Abuse](#abuse-and-spam)) is dropped, because Tom isn't there to judge it.
- Peer stores are asked only when a search names them. They never count as a store the person picked.
- **At most 20 new addresses a day, picked at random, with a random delay.** Otherwise one false beacon could send every gateway to the same site at once.
- Stores are re-checked weekly and dropped when the tag goes.

### How anonymous it is

Other users see a store's address and a random key. They don't see a name, account or IP address. Two limits to state in the prompt's help text:

- **A relay's operator sees the sender's IP address.** The beacon must follow the person's Portage proxy settings, and must not be sent if it can't.
- **A checked store sees the receiver's IP address,** as with any visit.

So the wording is "your name and account are never sent", not "untraceable".

### Why Nostr and not a DHT

OpenClaw's gateway keeps running, so it could stay on a DHT, which the `portage` command can't. The other problems remain.

| Need | BitTorrent DHT | Nostr relays |
|---|---|---|
| "Which stores were shared lately?" | Not supported. Lookups are by exact key. | [Supported](https://github.com/nostr-protocol/nips/blob/master/01.md): ask for a message type or tag |
| Keep a message for days | [May expire after two hours](https://www.bittorrent.org/beps/bep_0044.html) unless re-announced | Relays store it. [Expiry dates](https://github.com/nostr-protocol/nips/blob/master/40.md) are optional for relays. |
| Hide the sender from other users | Other nodes see the IP address | Only the relay does |
| Follow proxy settings | No, it uses UDP | Can, it uses WebSocket |
| Who runs it | Every participant | Volunteer relays. Send to several, since any may refuse or vanish. |

**Cost of Nostr:** its signature type isn't in Node's standard library, so the plugin needs one signing library. Reuse one the OpenClaw Nostr channel already uses, if it suits. That channel only handles direct messages, so it can't carry beacons itself.

## Compared with a beacon in the adapters

| | Issue, tag and check | Adapter reports in |
|---|---|---|
| Hosting | None | A server to receive reports, or the same relays |
| Which stores | Any store with UCP | Only those running a Portage adapter. Shopify stores can serve UCP without one. |
| Proof of control | The tag | Still needs one. A report can be faked. |
| Shopper privacy | Listing a store runs nothing on a shopper's machine | `portage buy` loads the same adapters on a shopper's machine, so a mistake could report from there |
| Etsy and Instagram | Not covered: sellers don't control the homepage | Not covered either: there is no store domain to prove |
| Effort for the store | One tag and one issue | One setting |

The adapter's only advantage is less effort for the store. If that turns out to matter, `portage-ucp` could put the same opt-in in the `/.well-known/ucp` manifest it already serves. That needs no server.

## Hosting cost

$0. Issues, the repo and jsDelivr are free, and so are the public relays that accept beacons without payment. At about 200 bytes a store, 10,000 stores is about 2 MB, against jsDelivr's 20 MB limit per file. The real cost is Tom's time: one check and one merge per batch of stores.

## Phases

Each phase ships on its own and needs Tom's go-ahead.

**Phase 1: stores opt in**
- Issue form `list-my-store.yml`, for adding and removing.
- `portage index check-listing URL [--json]`, with specs for each row of the check table, including a private address, a redirect to one, and a tag naming another host.
- `script/known-stores add|verify|remove`, and `declined.txt`.
- **Close a gap in `Exporter`:** `index build --export` drops browser-only entries but keeps ones found through Shopify's catalogue. A contributed export could bring back the data 0.30.0 removed.
- Change the `portage-cli` README, which invites people to contribute exports without the store's consent.
- A short page for store owners, and `verify` in the release steps.
- *Done when* a test store is listed, found by name, and removed after its tag is deleted.

**Phase 2: beacons between OpenClaw users**
- In the plugin: the settings, the question, sending and receiving.
- In `portage-cli`: the `peer` source, and leaving `peer` entries out of exports.
- Tests for: no answer sends nothing, the message holds only the address and expiry, a false beacon is dropped, and the daily cap holds.
- Read the prompt text against ClawHub's scanner rules in the release steps before publishing.
- Try it on a live gateway. The plugin's existing approval request has never been tested on one.
- *Start when* Phase 1 has listed a few real stores. Until stores carry the tag, there is nothing to share.

**Phase 3: beacons feed the published list**
- `script/known-stores suggested` reads beacons, checks them and shows Tom the ones that pass. Tom merges. This brings shared stores to people who don't use OpenClaw.

**Later, only if needed**
- Beacons from the `portage` command, without OpenClaw.
- Categories for opted-in stores, worked out from their products rather than claimed. This needs a fair way to share the three places per category, and a decision about sending general searches to stores that listed themselves.
- The opt-in inside the UCP manifest.

## Open decisions

1. **Must a shared store have the tag?** Without it, people could share any store that works, and there would be more to share on day one. But stores wouldn't have agreed, and false beacons would be harder to reject. *Recommended:* yes, require it.
2. **Nostr instead of a DHT?** *Recommended:* yes.
3. **What happens to the 41 Wikidata stores?** They never opted in. *Recommended:* keep them, labelled `wikidata`, and remove any that ask. Dropping them now would leave the list empty.
4. **Is being found by name enough for Phase 1?** It gives stores a modest reason to join. *Recommended:* yes, because it keeps general searches away from self-listed stores.

## Not checked

- No store has tried the tag. Whether owners will add it is unknown.
- Whether bot protection blocks the check on smaller stores. The 41 tested are well-known brands.
- Which public relays accept and keep these messages, and their rules. Nothing was sent to one.
- Whether an OpenClaw plugin can run a daily job on the oldest gateway the plugin supports.
