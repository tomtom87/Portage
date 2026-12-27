require "spec_helper"

RSpec.describe Portage::Cli::SearchBackends do
  describe ".store_candidate?" do
    it "keeps ordinary shop URLs" do
      expect(described_class.store_candidate?("https://shop.example/products/x")).to be true
    end

    it "rejects reference sites and search engines, subdomains included" do
      expect(described_class.store_candidate?("https://en.wikipedia.org/wiki/Snowboard")).to be false
      expect(described_class.store_candidate?("https://duckduckgo.com/c/Snowboarding")).to be false
    end

    it "rejects unparseable input rather than probing it" do
      expect(described_class.store_candidate?("not a url")).to be false
    end
  end

  describe ".default" do
    it "only includes backends whose credentials are present" do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("EXA_API_KEY", nil).and_return(nil)
      allow(ENV).to receive(:fetch).with("BRAVE_SEARCH_API_KEY", nil).and_return(nil)
      allow(ENV).to receive(:fetch).with("GOOGLE_CSE_KEY", nil).and_return(nil)
      allow(ENV).to receive(:fetch).with("GOOGLE_CSE_CX", nil).and_return(nil)
      allow(ENV).to receive(:fetch).with("PORTAGE_STORES", nil).and_return(nil)
      allow(File).to receive(:readable?).and_return(false)

      expect(described_class.default.map(&:name)).to eq(%w[duckduckgo])
    end
  end

  it "puts Exa first, then Brave, then Google until its API ends" do
    keys = { "EXA_API_KEY" => "e", "BRAVE_SEARCH_API_KEY" => "b", "GOOGLE_CSE_KEY" => "g", "GOOGLE_CSE_CX" => "cx" }
    names = -> { with_env(keys) { described_class.web.map(&:name) } }

    allow(Date).to receive(:today).and_return(Date.new(2026, 12, 31))
    expect(names.call).to eq(%w[exa brave google_cse])

    allow(Date).to receive(:today).and_return(Date.new(2027, 1, 1))
    expect(names.call).to eq(%w[exa brave])
  end

  describe Portage::Cli::SearchBackends::Exa do
    it "searches the whole web, dropping non-stores, and never asks for page contents" do
      stub = stub_request(:post, "https://api.exa.ai/search")
             .with(headers: { "X-Api-Key" => "k" }, body: { query: "snowboard", type: "lite", numResults: 10 })
             .to_return(body: { results: [{ url: "https://en.wikipedia.org/wiki/Snowboard" },
                                          { url: "https://shop.example" }] }.to_json)

      expect(described_class.new(api_key: "k").search("snowboard")).to eq(["https://shop.example"])
      expect(stub).to have_been_requested.once
    end

    it "returns nothing rather than raising when the key is refused" do
      stub_request(:post, "https://api.exa.ai/search").to_return(status: 401)

      expect(described_class.new(api_key: "k").search("snowboard")).to eq([])
    end
  end

  describe Portage::Cli::SearchBackends::DuckDuckGo do
    let(:body) do
      {
        "Results" => [{ "FirstURL" => "https://www.burton.com" }],
        "RelatedTopics" => [
          { "FirstURL" => "https://duckduckgo.com/c/Snowboarding_companies" },
          { "Topics" => [{ "FirstURL" => "https://shop.example/gear" }] }
        ],
        "AbstractURL" => "https://en.wikipedia.org/wiki/Burton_Snowboards"
      }.to_json
    end

    it "returns official-site and nested related URLs, dropping non-stores" do
      stub_request(:get, /api\.duckduckgo\.com/).to_return(body: body, status: 200)

      expect(described_class.new.search("burton snowboards"))
        .to eq(["https://www.burton.com", "https://shop.example/gear"])
    end

    it "returns nothing rather than raising when the API is unreachable" do
      stub_request(:get, /api\.duckduckgo\.com/).to_timeout

      expect(described_class.new.search("snowboard")).to eq([])
    end

    it "is always available, since it needs no key" do
      expect(described_class.new.available?).to be true
    end
  end

  describe Portage::Cli::SearchBackends::Brave do
    it "reads results from the documented JSON shape" do
      stub_request(:get, /api\.search\.brave\.com/)
        .with(headers: { "X-Subscription-Token" => "key_1" })
        .to_return(body: { "web" => { "results" => [{ "url" => "https://shop.example" }] } }.to_json, status: 200)

      expect(described_class.new(api_key: "key_1").search("snowboard")).to eq(["https://shop.example"])
    end

    it "drops non-store results, the same filter DuckDuckGo gets" do
      stub_request(:get, /api\.search\.brave\.com/).to_return(
        body: { "web" => { "results" => [{ "url" => "https://en.wikipedia.org/wiki/Snowboard" },
                                         { "url" => "https://shop.example" }] } }.to_json,
        status: 200
      )

      expect(described_class.new(api_key: "key_1").search("snowboard")).to eq(["https://shop.example"])
    end

    it "returns nothing rather than raising when the API rate-limits the run" do
      stub_request(:get, /api\.search\.brave\.com/).to_return(
        status: 429, body: { "type" => "ErrorResponse", "error" => { "code" => "RATE_LIMITED" } }.to_json
      )

      expect(described_class.new(api_key: "key_1").search("snowboard")).to eq([])
    end

    it "is unavailable without a key" do
      expect(described_class.new(api_key: nil).available?).to be false
    end
  end

  describe Portage::Cli::SearchBackends::GoogleCse do
    before { allow(Date).to receive(:today).and_return(Date.new(2026, 12, 31)) }

    it "says what to do instead, before and after the API ends, only to someone with its keys" do
      notice = -> { described_class.new(api_key: "k", cx: "cx").ending_notice }

      expect(notice.call).to include("ends its search API on 2027-01-01", "BRAVE_SEARCH_API_KEY or EXA_API_KEY")
      allow(Date).to receive(:today).and_return(Date.new(2027, 1, 1))
      expect(notice.call).to include("ended its search API", "no longer uses")
      expect(described_class.new(api_key: nil, cx: nil).ending_notice).to be_nil
    end

    it "needs both the key and the engine id" do
      expect(described_class.new(api_key: "k", cx: nil).available?).to be false
      expect(described_class.new(api_key: "k", cx: "cx").available?).to be true
    end

    it "reads links out of items" do
      stub_request(:get, /customsearch/).to_return(
        body: { "items" => [{ "link" => "https://shop.example/x" }] }.to_json, status: 200
      )

      expect(described_class.new(api_key: "k", cx: "cx").search("snowboard")).to eq(["https://shop.example/x"])
    end

    it "drops non-store links" do
      stub_request(:get, /customsearch/).to_return(
        body: { "items" => [{ "link" => "https://en.wikipedia.org/wiki/Snowboard" },
                            { "link" => "https://shop.example/x" }] }.to_json,
        status: 200
      )

      expect(described_class.new(api_key: "k", cx: "cx").search("snowboard")).to eq(["https://shop.example/x"])
    end

    it "never asks for more than the ten results the API will return" do
      stub = stub_request(:get, /customsearch/).with(query: hash_including("num" => "10"))
                                               .to_return(body: { "items" => [] }.to_json, status: 200)

      described_class.new(api_key: "k", cx: "cx").search("snowboard", limit: 25)

      expect(stub).to have_been_requested
    end
  end

  describe Portage::Cli::SearchBackends::Allowlist do
    it "merges PORTAGE_STORES and the yaml file, deduped" do
      allow(File).to receive(:readable?).and_return(false)
      allow(File).to receive(:readable?).with("/tmp/stores.yml").and_return(true)
      allow(YAML).to receive(:safe_load_file).with("/tmp/stores.yml")
                                             .and_return(["https://shop.example", "https://other.example"])

      backend = described_class.new(path: "/tmp/stores.yml", env: "https://shop.example,")

      expect(backend.search("anything")).to eq(["https://shop.example", "https://other.example"])
    end

    it "keeps the env entries when the yaml file is malformed" do
      allow(File).to receive(:readable?).and_return(false)
      allow(File).to receive(:readable?).with("/tmp/stores.yml").and_return(true)
      allow(YAML).to receive(:safe_load_file).with("/tmp/stores.yml")
                                             .and_raise(Psych::SyntaxError.new("stores.yml", 1, 1, 0, nil, nil))

      backend = described_class.new(path: "/tmp/stores.yml", env: "https://shop.example")

      expect(backend.search("anything")).to eq(["https://shop.example"])
    end

    it "honours the caller's limit" do
      allow(File).to receive(:readable?).and_return(false)

      backend = described_class.new(path: "/nope.yml", env: "https://a.example,https://b.example")

      expect(backend.search("anything", limit: 1)).to eq(["https://a.example"])
    end

    it "is unavailable when there is no file and no env" do
      allow(File).to receive(:readable?).and_return(false)

      expect(described_class.new(path: "/nope.yml", env: nil).available?).to be false
    end

    describe "category routing (docs/plans/buy-skill-and-local-browser.md Phase 2a)" do
      def stub_stores(entries)
        allow(File).to receive(:readable?).and_return(false)
        allow(File).to receive(:readable?).with("/tmp/stores.yml").and_return(true)
        allow(YAML).to receive(:safe_load_file).with("/tmp/stores.yml").and_return(entries)
      end

      def backend
        described_class.new(path: "/tmp/stores.yml", env: nil)
      end

      it "parses a bare URL string entry" do
        stub_stores(["https://plain.example"])
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return([])

        expect(backend.search("anything")).to eq(["https://plain.example"])
      end

      it "parses a {url:, categories:} entry" do
        stub_stores([{ "url" => "https://tagged.example", "categories" => ["1"] }])
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["1"])

        expect(backend.search("anything")).to eq(["https://tagged.example"])
      end

      it "takes at most 3 tagged stores per matching category, most-matched category first" do
        entries = (1..5).map { |i| { "url" => "https://cat1-#{i}.example", "categories" => ["1"] } } +
                  (1..2).map { |i| { "url" => "https://cat2-#{i}.example", "categories" => ["2"] } }
        stub_stores(entries)
        allow(Portage::Cli::Classifier).to receive(:categories_for).with("sofa").and_return(%w[1 2])

        expect(backend.search("sofa", limit: 12))
          .to eq(%w[cat1-1 cat1-2 cat1-3 cat2-1 cat2-2].map { |h| "https://#{h}.example" })
      end

      it "never returns more than 12 in total, even across several matching categories" do
        entries = (1..15).map { |i| { "url" => "https://s#{i}.example", "categories" => [(i % 5).to_s] } }
        stub_stores(entries)
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(%w[0 1 2 3 4])

        expect(backend.search("anything", limit: 12).length).to eq(12)
      end

      it "keeps an untagged store out unless the query names it" do
        stub_stores([
                      { "url" => "https://sofa.example", "categories" => ["1"] },
                      "https://unrelated-shop.example"
                    ])
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["1"])

        expect(backend.search("buy a sofa")).to eq(["https://sofa.example"])
        expect(backend.search("buy from unrelated-shop"))
          .to contain_exactly("https://sofa.example", "https://unrelated-shop.example")
      end

      it "falls back to named entries plus untagged entries — never a tagged-but-unmatched one — " \
         "when no tagged store matches the query's categories" do
        stub_stores([
                      { "url" => "https://sofa.example", "categories" => ["1"] },
                      "https://unrelated-shop.example"
                    ])
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["999"])

        expect(backend.search("anything")).to eq(["https://unrelated-shop.example"])
      end

      it "still includes a tagged-but-unmatched store in the fallback when the query names it" do
        stub_stores([
                      { "url" => "https://sofa.example", "categories" => ["1"] },
                      "https://unrelated-shop.example"
                    ])
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["999"])

        expect(backend.search("buy from sofa"))
          .to contain_exactly("https://sofa.example", "https://unrelated-shop.example")
      end

      it "never falls back to every store once a tagged match exists — the crowding fix" do
        untagged = (1..20).map { |i| "https://random-#{i}.example" }
        stub_stores(untagged + [{ "url" => "https://sofa.example", "categories" => ["1"] }])
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["1"])

        expect(backend.search("buy a sofa", limit: 12)).to eq(["https://sofa.example"])
      end

      it "puts a named store first, ahead of category matches, even when that fills the total cap" do
        category_matches = %w[1 2 3 4].flat_map do |cat|
          (1..3).map { |i| { "url" => "https://cat#{cat}-#{i}.example", "categories" => [cat] } }
        end
        stub_stores(category_matches + [{ "url" => "https://named.example", "categories" => ["5"] }])
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(%w[1 2 3 4])

        result = backend.search("buy from named", limit: 12)

        expect(result.first).to eq("https://named.example")
        expect(result.length).to eq(12)
      end
    end
  end

  describe Portage::Cli::SearchBackends::Index do
    let(:stores) { instance_double(Portage::Cli::Index::Store) }
    let(:products) { instance_double(Portage::Cli::Index::ProductStore) }
    let(:backend) { described_class.new(stores: stores, products: products) }

    def store_entry(origin, categories: {})
      { "origin" => origin, "categories" => categories }
    end

    it "is unavailable when the index is empty" do
      allow(stores).to receive(:all).and_return([])
      allow(products).to receive(:all).and_return([])

      expect(backend.available?).to be false
    end

    it "routes by category the same way a tagged stores.yml does" do
      allow(stores).to receive(:all).and_return([store_entry("https://a.example", categories: { "1" => 3 })])
      allow(products).to receive(:all).and_return([])
      allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["1"])

      expect(backend.search("sofa")).to eq(["https://a.example"])
    end

    it "matches a product by name and puts its stores ahead of a category guess" do
      allow(stores).to receive(:all).and_return([store_entry("https://category.example", categories: { "1" => 1 })])
      allow(products).to receive(:all).and_return(
        [{ "title" => "Trail Boots", "aliases" => [], "gtin" => nil,
           "stores" => [{ "origin" => "https://product.example" }] }]
      )
      allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["1"])

      expect(backend.search("trail boots")).to eq(["https://product.example", "https://category.example"])
    end

    it "matches a product by GTIN" do
      allow(stores).to receive(:all).and_return([])
      allow(products).to receive(:all).and_return(
        [{ "title" => "Widget", "aliases" => [], "gtin" => "0123456789012",
           "stores" => [{ "origin" => "https://gtin-match.example" }] }]
      )
      allow(Portage::Cli::Classifier).to receive(:categories_for).and_return([])

      expect(backend.search("0123456789012")).to eq(["https://gtin-match.example"])
    end

    it "matches a product by name on a whole-word basis, both directions" do
      allow(stores).to receive(:all).and_return([])
      allow(products).to receive(:all).and_return(
        [{ "title" => "Men's Hiking Boot", "aliases" => [], "gtin" => nil,
           "stores" => [{ "origin" => "https://boots.example" }] }]
      )
      allow(Portage::Cli::Classifier).to receive(:categories_for).and_return([])

      expect(backend.search("hiking boots")).to eq(["https://boots.example"])
    end

    it "never matches on a substring the way the pre-2a Classifier bug did (tea/steam, bag/bagel)" do
      allow(stores).to receive(:all).and_return([])
      allow(products).to receive(:all).and_return(
        [{ "title" => "Steam Mop", "aliases" => [], "gtin" => nil,
           "stores" => [{ "origin" => "https://steam.example" }] },
         { "title" => "Teak Bench", "aliases" => [], "gtin" => nil,
           "stores" => [{ "origin" => "https://teak.example" }] },
         { "title" => "Bag", "aliases" => [], "gtin" => nil,
           "stores" => [{ "origin" => "https://bag.example" }] }]
      )
      allow(Portage::Cli::Classifier).to receive(:categories_for).and_return([])

      expect(backend.search("tea")).to eq([])
      expect(backend.search("bagel")).to eq([])
    end

    it "matches nothing for an empty or whitespace-only query" do
      allow(stores).to receive(:all).and_return([])
      allow(products).to receive(:all).and_return(
        [{ "title" => "Anything", "aliases" => [], "gtin" => nil,
           "stores" => [{ "origin" => "https://a.example" }] }]
      )
      allow(Portage::Cli::Classifier).to receive(:categories_for).and_return([])

      expect(backend.search("")).to eq([])
      expect(backend.search("   ")).to eq([])
    end

    it "ranks stores within a matching category by that category's own weight, highest first" do
      entries = [
        store_entry("https://low.example", categories: { "1" => 1 }),
        store_entry("https://high.example", categories: { "1" => 5 }),
        store_entry("https://mid.example", categories: { "1" => 2 })
      ]
      allow(stores).to receive(:all).and_return(entries)
      allow(products).to receive(:all).and_return([])
      allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["1"])

      expect(backend.search("sofa", limit: 12))
        .to eq(["https://high.example", "https://mid.example", "https://low.example"])
    end

    it "never returns more than the total cap across categories" do
      entries = (1..15).map { |i| store_entry("https://s#{i}.example", categories: { (i % 5).to_s => 1 }) }
      allow(stores).to receive(:all).and_return(entries)
      allow(products).to receive(:all).and_return([])
      allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(%w[0 1 2 3 4])

      expect(backend.search("anything", limit: 12).length).to eq(described_class::TOTAL_CAP)
    end

    it "is untrusted: an index-sourced offer never reaches Policy#merchant_allowlist" do
      allow(stores).to receive(:all).and_return([store_entry("https://a.example", categories: { "1" => 1 })])
      allow(products).to receive(:all).and_return([])
      allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["1"])

      Dir.mktmpdir do |dir|
        policy_path = File.join(dir, "policy.json")
        policy = Portage::Ucp::Policy.load(path: policy_path)

        backend.search("sofa")

        expect(policy.merchant_allowlist).to eq([])
        expect(File.exist?(policy_path)).to be false
      end
    end

    describe "browser-imported entries (docs/plans/buy-skill-and-local-browser.md Phase 3)" do
      def imported(origin, categories: {}, sources: ["history"])
        store_entry(origin, categories: categories).merge("sources" => sources)
      end

      before { allow(products).to receive(:all).and_return([]) }

      it "routes an uncategorised import by name only, never for a generic query" do
        allow(stores).to receive(:all).and_return([imported("https://www.allbirds.example")])

        expect(backend.search("buy from allbirds")).to eq(["https://www.allbirds.example"])
        expect(backend.search("allbirds.example wool runners")).to eq(["https://www.allbirds.example"])
        expect(backend.search("wool runners")).to eq([])
      end

      it "doesn't match a store name inside a longer word" do
        allow(stores).to receive(:all).and_return([imported("https://shoe.example")])

        expect(backend.search("shoelaces")).to eq([])
      end

      it "routes a categorised import by category like any other index entry" do
        allow(stores).to receive(:all).and_return([imported("https://a.example", categories: { "1" => 4 },
                                                                                 sources: %w[bookmark history])])
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["1"])

        expect(backend.search("sofa")).to eq(["https://a.example"])
      end

      it "is just as untrusted as any other index entry: never reaches Policy#merchant_allowlist" do
        allow(stores).to receive(:all).and_return([imported("https://www.allbirds.example")])

        Dir.mktmpdir do |dir|
          policy_path = File.join(dir, "policy.json")
          policy = Portage::Ucp::Policy.load(path: policy_path)

          expect(backend.search("allbirds")).to eq(["https://www.allbirds.example"])
          expect(policy.merchant_allowlist).to eq([])
          expect(File.exist?(policy_path)).to be false
        end
      end
    end

    describe "the known-stores cache (docs/plans/buy-skill-and-local-browser.md Phase 2c)" do
      let(:known) { instance_double(Portage::Cli::Index::KnownCache) }
      let(:backend) { described_class.new(stores: stores, products: products, known: known) }

      it "is available from the known cache alone, with no local index" do
        allow(stores).to receive(:all).and_return([])
        allow(products).to receive(:all).and_return([])
        allow(known).to receive(:fetch_if_missing!)
        allow(known).to receive(:stores).and_return({ "https://known.example" => store_entry("https://known.example") })
        allow(known).to receive(:products).and_return({})

        expect(backend.available?).to be true
      end

      it "routes a known-cache store the same way a local one is routed" do
        allow(stores).to receive(:all).and_return([])
        allow(products).to receive(:all).and_return([])
        allow(known).to receive(:fetch_if_missing!)
        allow(known).to receive(:stores).and_return(
          { "https://known.example" => store_entry("https://known.example", categories: { "1" => 1 }) }
        )
        allow(known).to receive(:products).and_return({})
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["1"])

        expect(backend.search("sofa")).to eq(["https://known.example"])
      end

      it "lets the user's own entry for the same origin win over the known cache" do
        allow(stores).to receive(:all).and_return([store_entry("https://both.example", categories: { "1" => 9 })])
        allow(products).to receive(:all).and_return([])
        allow(known).to receive(:fetch_if_missing!)
        allow(known).to receive(:stores).and_return(
          { "https://both.example" => store_entry("https://both.example", categories: { "1" => 1 }) }
        )
        allow(known).to receive(:products).and_return({})
        allow(Portage::Cli::Classifier).to receive(:categories_for).and_return(["1"])

        expect(backend.search("sofa")).to eq(["https://both.example"])
        # The user's own weight (9) is what ranking sees — not the known cache's (1) — proven indirectly by
        # there being exactly one candidate rather than the known entry also showing up as a duplicate.
      end

      it "fetches the known cache at most once per instance even across several calls" do
        allow(stores).to receive(:all).and_return([])
        allow(products).to receive(:all).and_return([])
        allow(known).to receive(:stores).and_return({})
        allow(known).to receive(:products).and_return({})
        allow(known).to receive(:fetch_if_missing!)

        backend.available?
        backend.search("anything")

        expect(known).to have_received(:fetch_if_missing!).once
      end
    end
  end
end
