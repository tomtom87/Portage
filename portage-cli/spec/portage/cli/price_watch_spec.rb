require "spec_helper"

RSpec.describe Portage::Cli::PriceWatch do
  let(:dir) { Dir.mktmpdir }
  let(:path) { File.join(dir, "watches.json") }
  let(:watches) { Portage::Cli::Watches.new(path: path) }
  let(:history) { Portage::Cli::History.new(path: File.join(dir, "history.json")) }
  let(:webhook) { instance_double(Portage::Cli::Notifier, call: nil) }
  let(:macos) { instance_double(Portage::Cli::MacosNotifier, call: true) }
  let(:item) { { query: "Mug", target: "20", currency: "USD", store: "https://shop.example", product_id: "p1" } }

  after { FileUtils.remove_entry(dir) }

  def offer(**overrides)
    { offer_ref: "of_abc123", store: "https://shop.example", source: "store", checkout: true, product_id: "p1",
      title: "Mug", amount: 1800, currency: "USD", url: "https://shop.example/mug" }.merge(overrides)
  end

  def variant(id, amount, available: true)
    { "id" => id, "price" => { "amount" => amount, "currency" => "USD" },
      "availability" => { "available" => available } }
  end

  def check(id = nil, offers: [offer], stores: [{ origin: "https://shop.example" }], now: Time.now,
            channels: ["webhook"])
    search = lambda do |**query|
      @asked = query
      { offers: offers, stores: stores, message: "from the search" }
    end
    described_class.new(watches: watches, history: history, webhook: webhook, macos: macos, channels: channels,
                        now: now, throttle: 0, search: search).call(id)
  end

  it "reports a price at the target once, tells the shopper, and ends the watch" do
    watches.add(**item, target: "18")

    expect(check.first).to include(outcome: "hit", amount: 1800, target: 1800, title: "Mug", misses: 0,
                                   url: "https://shop.example/mug", offer_ref: "of_abc123")
    expect(webhook).to have_received(:call).once.with(hash_including(event: "price_watch_hit", amount: 1800))
    expect(watches.all.first).to include("status" => "hit")
    expect(check).to eq([])
  end

  it "saves the offer it found, so buy --offer works on it" do
    watches.add(**item)
    check

    expect(history.offer("of_abc123")).to include("product_id" => "p1", "amount" => 1800, "query" => "Mug")
  end

  it "keeps the watch on when the webhook fails, so the next run tries again" do
    allow(webhook).to receive(:call).and_return("webhook answered 500: ")
    watches.add(**item)

    expect(check.first).to include(outcome: "hit", notify_error: /500/)
    expect(watches.all.first["status"]).to eq("active")
  end

  it "uses only the channels that are turned on" do
    watches.add(**item)
    check(channels: ["macos"])

    expect(macos).to have_received(:call).with(title: "Portage price watch",
                                               message: "Mug at https://shop.example is 18.00 USD (target 20.00 USD)")
    expect(webhook).not_to have_received(:call)
  end

  { "above the target" => [{ amount: 2001 }, "above_target"],
    "in another currency" => [{ currency: "EUR" }, "other_currency"],
    "with no price" => [{ amount: nil }, "no_price"],
    "priced at zero, as some stores do for \"ask us\"" => [{ amount: 0 }, "no_price"],
    "that is another product" => [{ product_id: "p2" }, "not_found"],
    "sold out" => [{ product: { "variants" => [{ "id" => "v1", "availability" => { "available" => false } }] } },
                   "out_of_stock"] }.each do |what, (changes, outcome)|
    it "says nothing about an offer #{what}" do
      watches.add(**item)

      expect(check(offers: [offer(**changes)]).first[:outcome]).to eq(outcome)
      expect(webhook).not_to have_received(:call)
      expect(watches.all.first["status"]).to eq("active")
    end
  end

  it "reads the price of the one size being watched, not the cheapest" do
    watches.add(**item, product_id: "large")
    product = { "variants" => [variant("small", 1000), variant("large", 2500)] }

    expect(check(offers: [offer(amount: 1000,
                                product: product)]).first).to include(
                                  outcome: "above_target", amount: 2500
                                )
  end

  it "takes the cheapest in-stock offer from any store in an open search" do
    watches.add(query: "mug", target: "20", currency: "USD")
    offers = [offer(amount: 1900), offer(amount: 1500, store: "https://b.example"),
              offer(amount: 900, product: { "variants" => [variant("v", 900, available: false)] })]

    expect(check(offers: offers).first).to include(outcome: "hit", store: "https://b.example", amount: 1500)
    expect(@asked).to eq(query: "mug")
  end

  it "never alerts on a cheap product that isn't what an open search asked for" do
    watches.add(query: "aa batteries", target: "20", currency: "USD")
    ipod = offer(title: "Battery for Apple iPod Shuffle", amount: 699)
    real = offer(title: "Energizer AA Battery 24 Pack", amount: 1095)

    expect(check(offers: [ipod]).first).to include(outcome: "not_found", message: /every word/)
    expect(check(watches.all.first["id"], offers: [ipod, real]).first).to include(outcome: "hit", amount: 1095)
  end

  it "counts misses in a row, and says when the store didn't answer" do
    watches.add(**item)
    id = watches.all.first["id"]

    expect(check(id, offers: [], stores: []).first).to include(outcome: "store_unavailable", misses: 1)
    expect(check(id, offers: []).first).to include(outcome: "not_found", misses: 2, message: "from the search")
    expect(check(id, offers: [offer(amount: 9999)]).first).to include(misses: 0)
  end

  it "asks a named store afresh, whatever the probe cache remembers" do
    Portage::Cli::ProbeCache.new.record("https://shop.example", false)
    watches.add(**item)
    check

    expect(@asked[:cache].fetch("https://shop.example")).to be_nil
  end

  it "skips a watch checked within the hour unless it is named" do
    watch = watches.add(**item, target: "1")
    check
    expect(check.first).to include(outcome: "checked_recently", amount: 1800)
    expect(check(watch["id"]).first).to include(outcome: "above_target")
    expect(check(now: Time.now + 3601).first).to include(outcome: "above_target")
  end

  it "carries on to the next watch when one search breaks" do
    watches.add(**item)
    watches.add(**item, query: "Bowl")
    calls = 0
    search = lambda do |**|
      raise "boom\e[2J" if (calls += 1) == 1

      { offers: [offer], stores: [], message: nil }
    end
    results = described_class.new(watches: watches, history: history, webhook: webhook, channels: ["webhook"],
                                  throttle: 0, search: search).call

    expect(results.map { |r| r[:outcome] }).to eq(%w[failed hit])
    expect(results.first[:message]).to eq("boom [2J")
  end

  it "doesn't bring back a watch removed while the store was being asked" do
    watch = watches.add(**item)
    search = lambda do |**|
      watches.remove(watch["id"])
      { offers: [offer(amount: 9999)], stores: [], message: nil }
    end
    described_class.new(watches: watches, history: history, webhook: webhook, throttle: 0, search: search).call

    expect(watches.all).to eq([])
  end

  describe Portage::Cli::Watches do
    it "saves the target in the currency's own minor units, in a file only the owner can read" do
      expect(watches.add(**item, target: "5000", currency: "jpy")).to include("target" => 5000, "currency" => "JPY")
      expect(watches.add(**item, target: "1.25", currency: "KWD")["target"]).to eq(1250)
      expect(File.stat(path).mode & 0o777).to eq(0o600)
    end

    { "a target that isn't a price" => { target: "1e999999999" }, "a negative target" => { target: "-5" },
      "a target of zero" => { target: "0.001" }, "a missing target" => { target: nil },
      "a currency that isn't a code" => { currency: "dollars" }, "a blank query" => { query: " " },
      "a store that isn't a URL" => { store: "ftp://shop.example" },
      "a site Portage never contacts" => { store: "https://www.ebay.com" },
      "a product id with no store" => { store: nil } }.each do |what, change|
      it "refuses #{what}" do
        expect { watches.add(**item, **change) }.to raise_error(described_class::Error)
        expect(watches.all).to eq([])
      end
    end

    it "leaves a damaged file alone rather than losing the watches in it" do
      watches.add(**item)
      damaged_number = File.read(path).sub(/"created_at": \d+/, '"created_at": 1e999')
      ["{", "[]", "null", '{"watches":[{"id":1}]}', damaged_number, "\xFF"].each do |damaged|
        File.binwrite(path, damaged)

        expect { watches.add(**item) }.to raise_error(described_class::Error, /damaged/)
        expect(File.binread(path)).to eq(damaged.b)
      end
    end

    it "keeps every watch when several are added at once" do
      Array.new(8) { Thread.new { described_class.new(path: path).add(**item) } }.each(&:join)

      expect(watches.all.length).to eq(8)
    end

    it "stops at #{described_class::MAX_WATCHES} watches" do
      described_class::MAX_WATCHES.times { watches.add(**item) }

      expect { watches.add(**item) }.to raise_error(described_class::Error, /Remove one/)
    end
  end

  describe "portage watch" do
    def portage(*argv)
      out = StringIO.new
      $stdout = out
      status = Portage::Cli.run(["watch", *argv])
      [status, out.string]
    ensure
      $stdout = STDOUT
    end

    before do
      stub_const("Portage::Cli::Watches::PATH", path)
      allow(Portage::Cli::Watches).to(receive(:new).and_wrap_original { |new, **args| new.call(path: path, **args) })
      allow(Portage::Cli::History).to receive(:new).and_return(history)
    end

    def stub_store(amount)
      report = { offers: [offer(amount: amount)], stores: [{ origin: "https://shop.example" }], message: "ok" }
      allow(Portage::Cli::Find).to receive(:new).and_return(instance_double(Portage::Cli::Find, call: report))
    end

    it "watches a saved offer with only a target, then checks, lists and removes it" do
      history.record_search(query: "mug", offer_count: 1, message: "", offers: [offer])
      status, out = portage("add", "--offer", "of_abc123", "--target", "15")
      expect([status, out]).to match([0, %r{Mug at https://shop.example for 15.00 USD or less.*portage watch check}m])

      stub_store(1600)
      expect(portage("check")).to match([0, /\[above_target\] Mug — 16.00 USD — target 15.00 USD/])
      expect(portage("list")).to match([0, /\[active, last seen 16.00 USD, above_target\]/])

      id = JSON.parse(portage("list", "--json").last)["watches"].first["id"]
      stub_store(1500)
      expect(portage("check", id)).to match([0, /15.00 USD \(target 15.00 USD\), before shipping.*--offer of_abc123/m])
      expect(portage("remove", id)).to match([0, /Removed/])
      expect(portage("list")).to eq([0, "(no watches)\n"])
    end

    it "counts hits in JSON" do
      portage("add", "--query", "Mug", "--store", "shop.example", "--product-id", "p1", "--target", "20",
              "--currency", "usd")
      stub_store(1500)

      expect(JSON.parse(portage("check", "--json").last)).to include("hits" => 1,
                                                                     "watches" => [include("outcome" => "hit")])
    end

    [[], ["frob"], ["add"], ["add", "--query", "x"], ["add", "stray", "--query", "x", "--target", "1"], ["remove"],
     ["remove", "w_none"], ["check", "w_none"], ["check", "a", "b"], ["list", "--target", "1"],
     ["add", "--offer", "of_none", "--target", "1"]].each do |argv|
      it "exits 1 with a reason for `watch #{argv.join(' ')}`" do
        status = nil
        expect { status, = portage(*argv) }.to output(/\S/).to_stderr
        expect(status).to eq(1)
      end
    end
  end
end
