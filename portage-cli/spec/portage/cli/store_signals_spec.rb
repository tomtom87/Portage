require "spec_helper"

RSpec.describe Portage::Cli::StoreSignals do
  let(:now) { Time.utc(2026, 12, 27) }
  let(:cache) { Dir.mktmpdir }
  let(:history) { Portage::Cli::History.new(path: File.join(cache, "history.json")) }
  let(:home) { '<a href="/pages/returns">Returns</a>' }
  let(:headers) { {} }
  let(:registered) { "2011-09-04T00:00:00Z" }

  around do |example|
    saved = ENV.to_h.slice("TRUSTPILOT_API_KEY", "GOOGLE_SAFE_BROWSING_API_KEY")
    saved.each_key { |key| ENV.delete(key) }
    example.run
    %w[TRUSTPILOT_API_KEY GOOGLE_SAFE_BROWSING_API_KEY].each { |key| ENV[key] = saved[key] }
    FileUtils.remove_entry(cache)
  end

  before do
    allow(Portage::Cli::StorePayee).to receive(:new).and_wrap_original do |original, **kwargs|
      original.call(path: File.join(cache, "payees.json"), **kwargs)
    end
    stub_request(:get, %r{/\.well-known/ucp\z}).to_return(status: 404)
    allow(Portage::Cli::Rdap).to receive(:new).and_wrap_original do |original, **kwargs|
      original.call(cache_path: File.join(cache, "rdap.json"), **kwargs)
    end
    stub_request(:get, Portage::Cli::Rdap::BOOTSTRAP_URL)
      .to_return(body: { services: [[%w[com uk], ["https://rdap.example/"]]] }.to_json)
    stub_request(:get, %r{\Ahttps://rdap\.example/domain/}).to_return(status: 404)
    know("burton.com", registered)
    stub_request(:get, "https://www.burton.com/").to_return { { body: home, headers: headers } }
  end

  def know(domain, date)
    stub_request(:get, "https://rdap.example/domain/#{domain}")
      .to_return(body: { events: [{ eventAction: "registration", eventDate: date }] }.to_json)
  end

  def signals(url = "https://www.burton.com/products/1", **)
    described_class.new(url, history: history, now: now, **).call
  end

  def bought(url)
    history.record_purchase(url: url, query: "x", outcome: "purchased", message: "ok")
  end

  it "has only the first-purchase note for an established store" do
    expect(signals).to include(bought_before: false, registration: "confirmed", registered_on: "2011-09-04",
                               returns_url: "https://www.burton.com/pages/returns",
                               notes: ["You haven't bought from burton.com through Portage before."])
  end

  it "has no notes for a store bought from before" do
    bought("https://burton.com")

    expect(signals).to include(bought_before: true, notes: [])
  end

  describe "domain age" do
    let(:registered) { "2026-12-15T00:00:00Z" }

    it "notes a new domain" do
      expect(signals[:notes]).to include("This domain was registered 12 days ago.")
    end

    it "never reads the age of a shared ending such as co.uk" do
      know("co.uk", "2017-01-17T00:00:00Z")
      stub_request(:get, "https://new-scam.co.uk/").to_return(body: home)

      result = signals("https://new-scam.co.uk")
      expect(result).to include(registration: "failed", registered_on: nil)
      expect(result[:notes]).to include(/so it may be new/)
    end

    it "doesn't pass off a shop platform's age as the shop's" do
      know("myshopify.com", "2006-04-02T00:00:00Z")
      stub_request(:get, "https://new-scam.myshopify.com/").to_return(body: home)

      result = signals("https://new-scam.myshopify.com")
      expect(result).to include(registration: "shared_host", registered_on: nil)
      expect(result[:notes]).to include(/shared shop platform/)
    end

    it "fetches the registry list again when the saved one is cut short" do
      File.write(File.join(cache, "rdap.json"), '{"services":[[')

      expect(signals).to include(registration: "confirmed")
    end

    it "finds a subdomain's registered domain, past a registry that drops the connection on a 404" do
      stub_request(:get, "https://rdap.example/domain/shop.burton.com").to_raise(OpenSSL::SSL::SSLError)
      stub_request(:get, "https://shop.burton.com/").to_return(body: home)

      expect(signals("https://shop.burton.com")[:registered_on]).to eq("2026-12-15")
    end

    it "says not_published for an ending with no public registry" do
      stub_request(:get, "https://shop.io/").to_return(body: home)

      expect(signals("https://shop.io")).to include(registration: "not_published", registered_on: nil)
    end
  end

  describe "lookalikes" do
    before { stub_request(:get, %r{\Ahttps://(burtom|xn--brton-kva|shop\.burton)\.com/}).to_return(body: home) }

    it "notes a name one letter off a store bought from before" do
      bought("https://www.burton.com")

      expect(signals("https://burtom.com")[:lookalike_of]).to eq("burton.com")
    end

    it "notes an address with non-Latin characters" do
      expect(signals("https://xn--brton-kva.com")[:notes]).to include(/non-Latin characters/)
    end
  end

  describe "reviews" do
    before { ENV["TRUSTPILOT_API_KEY"] = "k" }

    def trustpilot(total:, one_star:, score:, name: "burton.com")
      body = { name: { identifying: name }, score: { trustScore: score },
               numberOfReviews: { total: total, oneStar: one_star } }
      stub_request(:get, "#{Portage::Cli::Trustpilot::ENDPOINT}?name=burton.com")
        .with(headers: { "apikey" => "k" }).to_return(body: body.to_json)
    end

    it "gives the average and warns about a lot of negative ones" do
      trustpilot(total: 312, one_star: 190, score: 1.9)

      expect(signals[:reviews]).to eq(status: "found", average: 1.9, count: 312, one_star_percent: 61)
      expect(signals[:notes]).to include(/negative reviews: 1.9 out of 5 .* 312 reviews, 61% of them one star/)
    end

    it "doesn't warn on good reviews or on a handful of bad ones" do
      trustpilot(total: 900, one_star: 20, score: 4.6)
      expect(signals[:notes].grep(/negative/)).to be_empty
      trustpilot(total: 3, one_star: 3, score: 1.2)
      expect(signals[:notes].grep(/negative/)).to be_empty
    end

    it "knows a company listed under its www name" do
      trustpilot(total: 900, one_star: 800, score: 1.1, name: "www.burton.com")

      expect(signals[:reviews]).to include(status: "found", one_star_percent: 89)
    end

    it "reports a failed lookup as failed, without a backtrace" do
      stub_request(:get, /api\.trustpilot\.com/).to_timeout

      expect { expect(signals[:reviews]).to eq(status: "failed") }.not_to output.to_stderr_from_any_process
    end

    it "ignores another company's score" do
      trustpilot(total: 900, one_star: 800, score: 1.1, name: "other.com")

      expect(signals[:reviews]).to eq(status: "none")
    end

    it "says a refused key failed, rather than that there are no reviews" do
      stub_request(:get, /api\.trustpilot\.com/).to_return(status: 401)

      expect(signals[:notes]).to include(/Trustpilot reviews.*check TRUSTPILOT_API_KEY/)
    end

    it "takes a key pasted with stray whitespace, and survives one that can't be sent at all" do
      ENV["TRUSTPILOT_API_KEY"] = " k\n"
      trustpilot(total: 900, one_star: 20, score: 4.6)
      expect(signals[:reviews]).to include(status: "found")

      ENV["TRUSTPILOT_API_KEY"] = "bad\nkey"
      expect(signals[:reviews]).to eq(status: "failed")
    end
  end

  describe "Google Safe Browsing" do
    before { ENV["GOOGLE_SAFE_BROWSING_API_KEY"] = "k" }

    it "puts a listed address first, credited to Google" do
      threats = [{ url: "burton.com/", threatTypes: ["SOCIAL_ENGINEERING"] }]
      stub_request(:get, /safebrowsing\.googleapis\.com/)
        .with(headers: { "X-Goog-Api-Key" => "k" }, query: hash_including(urls: "https://www.burton.com/"))
        .to_return(body: { threats: threats }.to_json)

      expect(signals[:notes].first).to match(/possibly dangerous.*Advisory provided by Google/)
    end

    it "tells not listed from a failed lookup" do
      stub_request(:get, /safebrowsing\.googleapis\.com/).to_return({ body: "{}" }, { status: 400 })

      expect([signals[:safe_browsing], signals[:safe_browsing]]).to eq(%w[not_listed failed])
    end
  end

  describe "the homepage" do
    it "notes a missing returns policy, and lists payment services with buyer protection" do
      stub_request(:get, "https://www.burton.com/").to_return(body: '<img alt="PayPal"><a href="/about">About</a>')

      expect(signals).to include(returns_url: nil, buyer_protection: ["PayPal"])
      expect(signals[:notes]).to include(/No returns policy found/)
    end

    it "notes PHP and WordPress versions that no longer get fixes, and not ones that do" do
      stub_request(:get, Portage::Cli::StorePage::PHP_BRANCHES_URL)
        .to_return(body: [{ branch: "7.4", security_support_end: "2022-11-28T00:00:00+00:00" },
                          { branch: "8.5", security_support_end: "2029-12-31T00:00:00+00:00" }].to_json)
      stub_request(:get, Portage::Cli::StorePage::WORDPRESS_VERSIONS_URL)
        .to_return(body: { "5.1" => "insecure", "7.2" => "latest" }.to_json)
      page = lambda do |php, wp|
        { body: %(<meta name="generator" content="WordPress #{wp}" />), headers: { "X-Powered-By" => "PHP/#{php}.3" } }
      end
      stub_request(:get, "https://www.burton.com/").to_return(page["7.4", "5.1"], page["8.5", "7.2"])

      expect(signals[:outdated_software]).to eq(["PHP 7.4", "WordPress 5.1"])
      expect(signals[:outdated_software]).to eq([])
    end

    it "says it couldn't read the page rather than that there's no returns policy" do
      stub_request(:any, "https://www.burton.com/").to_return(status: 403)

      expect(signals).to include(homepage: "failed")
      expect(signals[:notes]).to include(/Couldn't read the store's homepage/)
      expect(signals[:notes].grep(/No returns/)).to be_empty
    end

    it "never contacts the store when told not to visit" do
      expect(signals(visit: false)).to include(homepage: "skipped", returns_url: nil)
      expect(a_request(:get, "https://www.burton.com/")).not_to have_been_made
    end
  end

  describe "tampering" do
    def manifest(server: "burton.myshopify.com", shop: "11", extra: {})
      { body: { ucp: { services: { "dev.ucp.shopping": [{ transport: "mcp", endpoint: "https://#{server}/mcp" },
                                                        { transport: "embedded" }] },
                       payment_handlers: { "dev.shopify.shop_pay": [{ id: "shop_pay", config: { shop_id: shop } }],
                                           **extra } } }.to_json }
    end

    def serve(*manifests) = stub_request(:get, "https://www.burton.com/.well-known/ucp").to_return(*manifests)

    it "warns, and keeps warning, when who gets paid changes" do
      serve(manifest, manifest, manifest(server: "evil.example", shop: "99"))

      expect([signals, signals].map { |s| s[:payee][:status] }).to eq(%w[first_seen same])
      2.times do
        expect(signals[:notes].first)
          .to match(/has changed since.*burton\.myshopify\.com, now evil\.example.*was 11, now 99/)
      end
    end

    it "notices an account slipped in beside the usual one, but not a new order" do
      gateways = ->(*ids) { manifest(extra: { "card" => ids.map { |id| { config: { merchant_id: id } } } }) }
      serve(gateways.call("1", "2"), gateways.call("2", "1"), gateways.call("9", "1", "2"))

      expect(Array.new(3) { signals[:payee][:status] }).to eq(%w[first_seen same changed])
    end

    it "says so when a manifest it could read before is gone or broken" do
      serve(manifest, { body: { ucp: 5 }.to_json })
      signals

      expect(signals[:notes]).to include(/Couldn't read who gets paid/)
    end

    it "stays quiet when a store only adds a payment method" do
      serve(manifest, manifest(extra: { "com.google.pay": [{ config: { merchant_id: "5" } }] }))
      signals

      expect(signals[:payee]).to eq(status: "same")
    end

    it "warns when the server can't prove it's the store" do
      error = OpenSSL::SSL::SSLError.new("SSL_connect: certificate verify failed (hostname mismatch)")
      stub_request(:any, "https://www.burton.com/").to_raise(error)

      expect(signals).to include(homepage: "untrusted")
      expect(signals[:notes].first).to match(/couldn't prove it is burton\.com.*Don't buy on this network/)
    end
  end
end
