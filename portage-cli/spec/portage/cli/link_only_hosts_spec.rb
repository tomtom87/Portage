require "spec_helper"

# The invariant every command shares: a site Portage has no way to buy from is
# answered with a link and never gets a request.
RSpec.describe "link-only hosts" do
  hosts = %w[www.ebay.com www.ebay.co.uk www.walmart.com www.bestbuy.com www.etsy.com newyork.craigslist.org
             www.facebook.com www.depop.com www.vinted.co.uk www.vinted.fr www.mercari.com poshmark.com
             www.grailed.com www.discogs.com reverb.com]

  let(:cache) { instance_double(Portage::Cli::ProbeCache, fetch: nil, record: true) }

  before { allow(Portage::Ucp::Client).to receive(:discover).and_return(nil) }

  def expect_no_request
    expect(Portage::Ucp::Client).not_to have_received(:discover)
    expect(a_request(:any, /.*/)).not_to have_been_made
  end

  def find(**options)
    Portage::Cli::Find.new(query: "lamp", cache: cache, throttle: 0, offer_sources: [], **options)
  end

  hosts.each do |host|
    describe host do
      let(:url) { "https://#{host}/item/1" }

      it "is never requested by find, from a search result or with --store" do
        backend = instance_double(Portage::Cli::SearchBackends::Brave, name: "brave", search: [url])

        expect(find(backends: [backend]).call[:stores]).to contain_exactly(include(handoff_only: true))
        expect(find(backends: [], store: url).call[:message]).to include("never fetches it")
        expect_no_request
      end

      it "is never requested by buy, which hands over the exact page" do
        report = Portage::Cli::Buy.new(url: url, query: "lamp", auto_open: false).call

        expect(report).to include(outcome: "handoff_only", checkout_url: url)
        expect_no_request
      end

      it "is never requested by check, ask or compare" do
        expect(Portage::Cli::Check.new(url).call[:verdict]).to eq("handoff")
        expect(Portage::Cli::Ask.new(url: url, query: "In stock?").call[:outcome]).to eq("handoff_only")
        compare = Portage::Cli::Compare.new(origin_url: url, origin_product_id: "1",
                                            find_options: { backends: [], cache: cache, offer_sources: [] })
        expect(compare.call[:message]).to include("hand-off only")
        expect_no_request
      end

      it "is never requested by index build, refresh or a catalogue crawl" do
        stores = Portage::Cli::Index::Store.new
        source = double("Source", name: "s", candidates: [{ origin: "https://#{host}", title: "Lamp" }])
        builder = Portage::Cli::Index::Builder.new(stores: stores, sources: [source], cache: cache, throttle: 0,
                                                   out: nil)
        builder.build
        expect(stores.find("https://#{host}")).to include("handoff_only" => true)

        expect(builder.add("https://#{host}")[:message]).to include("never probed")
        stores.upsert("https://#{host}", last_verified: 0, handoff_only: false)
        builder.send(:reverify_stale, dry_run: false)
        Portage::Cli::Index::Sources::StorefrontProducts.new(stores: stores, sleeper: ->(_) {}).candidates
        expect_no_request
      end

      it "is never requested by browser import" do
        prober = instance_double(Portage::Cli::BrowserImport::Prober)
        importer = Portage::Cli::BrowserImport::Importer.new(prober: prober)

        expect(importer.send(:local_verdict, host.delete_prefix("www."))).to include(verdict: "handoff_only")
      end
    end
  end

  it "hands over the listing, not the site's homepage, for a saved offer" do
    url = "https://www.ebay.com/itm/1"
    Portage::Cli::History.new.record_search(query: "lamp", offer_count: 1, message: "", offers: [
                                              { offer_ref: "of_abc123", store: "https://www.ebay.com", url: url }
                                            ])

    expect { Portage::Cli.run(%w[buy --offer of_abc123 --dry-run --json]) }
      .to output(/"checkout_url": "#{Regexp.escape(url)}"/).to_stdout
    expect_no_request
  end

  it "leaves an Etsy shop owner's own shop alone" do
    with_env("ETSY_ACCESS_TOKEN" => "t", "ETSY_API_KEY" => "k", "ETSY_SHOP_ID" => "1") do
      expect(find(backends: [], store: "https://www.etsy.com").call[:candidates].first[:handoff_only]).to be false
    end
  end

  it "doesn't treat a resale site as Amazon" do
    expect(Portage::Cli::HandoffOnly.amazon?("www.depop.com")).to be false
  end

  it "adds meet-in-person advice for Craigslist and Facebook only" do
    message = ->(url) { Portage::Cli::Buy.new(url: url, query: "lamp", auto_open: false).call[:message] }

    expect(message.call("https://newyork.craigslist.org/1")).to include("public place", "never send a deposit")
    expect(message.call("https://www.facebook.com/marketplace/item/1")).to include("public place")
    expect(message.call("https://www.depop.com/products/1")).not_to include("public place")
  end
end
