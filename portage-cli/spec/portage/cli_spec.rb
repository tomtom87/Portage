require "spec_helper"
require "tmpdir"
require_relative "cli/browser_import/fixtures"

RSpec.describe Portage::Cli do
  let(:report) do
    { url: "https://shop.example", source: "native_ucp", browse: true, checkout: true,
      products: [{ "id" => "p1", "title" => "Cold Brew" }], checkout_url: nil, message: "ok" }
  end

  before do
    allow(Portage::Cli::History).to receive(:new)
      .and_return(instance_double(Portage::Cli::History, record_search: nil, record_purchase: nil))
  end

  # docs/plans/human-pick-and-approve.md Phase 2: `--require-approval`
  # defaults to `any`. Specs of a `--yes` purchase itself (not of the gate)
  # set it `off`, which is the behaviour they were written against.
  def require_approval(level) = Portage::Ucp::Policy.load.set("require_approval", level)

  describe ".run" do
    it "prints usage and returns 1 for an unknown command" do
      expect { expect(described_class.run(["nope"])).to eq(1) }.to output.to_stderr
    end

    it "prints the version and returns 0 for --version, -v, and version" do
      %w[--version -v version].each do |flag|
        expect { expect(described_class.run([flag])).to eq(0) }
          .to output("#{Portage::Cli::VERSION}\n").to_stdout
      end
    end

    it "prints usage and returns 1 when buy has no url" do
      expect { expect(described_class.run(["buy"])).to eq(1) }.to output.to_stderr
    end

    it "dispatches buy to Portage::Cli::Buy with the parsed options" do
      captured = nil
      allow(Portage::Cli::Buy).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::Buy, call: report)
      }

      described_class.run(%w[buy shop.example --query cold --qty 2 --payment-token tok --yes --dry-run])

      expect(captured).to include(url: "shop.example", query: "cold", qty: 2, payment_token: "tok",
                                  yes: true, dry_run: true)
    end

    it "hands --max-price to Buy too, so a url's own catalog is held to it" do
      captured = nil
      allow(Portage::Cli::Buy).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::Buy, call: report)
      }

      described_class.run(%w[buy shop.example --query cold --max-price 600])

      expect(captured).to include(url: "shop.example", max_price: 600.0)
    end

    it "prints JSON when --json is given, and passes json: true to Buy (Phase 2's mapping-confirm gate reads it)" do
      captured = nil
      allow(Portage::Cli::Buy).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::Buy, call: report)
      }

      output = nil
      expect { output = capture_stdout { described_class.run(%w[buy shop.example --json]) } }.not_to raise_error

      expect(captured).to include(json: true)
      expect(JSON.parse(output)["source"]).to eq("native_ucp")
    end

    it "passes json: false to Buy when --json isn't given" do
      captured = nil
      allow(Portage::Cli::Buy).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::Buy, call: report)
      }

      described_class.run(%w[buy shop.example --query cold])

      expect(captured).to include(json: false)
    end

    it "builds Buy's confidence check from --decision-backend and --min-confidence" do
      captured = nil
      allow(Portage::Cli::Buy).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::Buy, call: report)
      }

      capture_stdout { described_class.run(%w[buy shop.example --decision-backend jev --min-confidence 0.9]) }

      expect(captured[:confidence_check]).to be_enabled
      expect(captured[:confidence_check].threshold).to eq(0.9)
    end

    it "refuses to start a buy with an out-of-range --min-confidence" do
      allow(Portage::Cli::Buy).to receive(:new)

      expect { expect(described_class.run(%w[buy shop.example --min-confidence 2])).to eq(1) }
        .to output(/between 0.0 and 1.0/).to_stderr
      expect(Portage::Cli::Buy).not_to have_received(:new)
    end

    it "ignores a garbage PORTAGE_MIN_CONFIDENCE while no decision backend is selected" do
      allow(Portage::Cli::Buy).to receive(:new).and_return(instance_double(Portage::Cli::Buy, call: report))

      status = nil
      with_env("PORTAGE_DECISION_BACKEND" => nil, "PORTAGE_MIN_CONFIDENCE" => "high") do
        capture_stdout { status = described_class.run(%w[buy shop.example]) }
      end

      expect(status).to eq(0)
      expect(Portage::Cli::Buy).to have_received(:new)
    end

    it "still refuses a garbage PORTAGE_MIN_CONFIDENCE once a decision backend is selected" do
      allow(Portage::Cli::Buy).to receive(:new)

      with_env("PORTAGE_DECISION_BACKEND" => "jev", "PORTAGE_MIN_CONFIDENCE" => "high") do
        expect { expect(described_class.run(%w[buy shop.example])).to eq(1) }.to output(/"high"/).to_stderr
      end
      expect(Portage::Cli::Buy).not_to have_received(:new)
    end

    describe "--handoff-target (docs/plans/buy-skill-and-local-browser.md Phase 5)" do
      it "builds and passes a validated HandoffTarget to Buy" do
        captured = nil
        allow(Portage::Cli::Buy).to receive(:new) { |**opts|
          captured = opts
          instance_double(Portage::Cli::Buy, call: report)
        }

        described_class.run(%w[buy shop.example --query cold --handoff-target print])

        expect(captured[:handoff_target]).to be_a(Portage::Cli::HandoffTarget)
        expect(captured[:handoff_target]).to be_print
      end

      it "defaults to the \"default\" target when the flag is omitted" do
        captured = nil
        allow(Portage::Cli::Buy).to receive(:new) { |**opts|
          captured = opts
          instance_double(Portage::Cli::Buy, call: report)
        }

        described_class.run(%w[buy shop.example --query cold])

        expect(captured[:handoff_target]).to be_default
      end

      it "refuses an unknown --handoff-target value, before ever building Buy" do
        allow(Portage::Cli::Buy).to receive(:new)

        expect { expect(described_class.run(%w[buy shop.example --handoff-target nowhere])).to eq(1) }
          .to output(/Unknown --handoff-target/).to_stderr
        expect(Portage::Cli::Buy).not_to have_received(:new)
      end
    end

    describe "a refused option under --json" do
      before { allow(Portage::Cli::Buy).to receive(:new) }

      def refused(argv)
        status = nil
        stdout = nil
        expect { stdout = capture_stdout { status = described_class.run(argv) } }.not_to output.to_stderr
        [status, JSON.parse(stdout)]
      end

      it "reports an out-of-range --min-confidence as outcome invalid_option" do
        status, report = refused(%w[buy shop.example --min-confidence 2 --json])

        expect(status).to eq(1)
        expect(report).to include("outcome" => "invalid_option", "url" => "shop.example", "checkout" => false)
        expect(report["message"]).to include("between 0.0 and 1.0")
        expect(Portage::Cli::Buy).not_to have_received(:new)
      end

      it "reports a flag OptionParser can't read the same way, wherever --json sits" do
        status, report = refused(%w[buy shop.example --min-confidence high --json])

        expect(status).to eq(1)
        expect(report).to include("outcome" => "invalid_option")
        expect(report["message"]).to include("--min-confidence high")
      end

      it "reports an unknown --handoff-target the same way" do
        status, report = refused(%w[buy shop.example --handoff-target nowhere --json])

        expect(status).to eq(1)
        expect(report).to include("outcome" => "invalid_option")
        expect(report["message"]).to include("Unknown --handoff-target")
      end
    end

    it "prints the report's decision verdicts" do
      decided = report.merge(decisions: { policy: { allowed: false, reason: "merchant_not_allowlisted" } })
      allow(Portage::Cli::Buy).to receive(:new).and_return(instance_double(Portage::Cli::Buy, call: decided))

      output = capture_stdout { described_class.run(%w[buy shop.example]) }

      expect(output).to include("decision policy: allowed=false reason=merchant_not_allowlisted")
    end

    it "returns 0 when the report has browse or checkout, 1 otherwise" do
      allow(Portage::Cli::Buy).to receive(:new).and_return(instance_double(Portage::Cli::Buy, call: report))
      expect(described_class.run(%w[buy shop.example])).to eq(0)

      dead_end = report.merge(browse: false, checkout: false)
      allow(Portage::Cli::Buy).to receive(:new).and_return(instance_double(Portage::Cli::Buy, call: dead_end))
      expect(described_class.run(%w[buy shop.example])).to eq(1)
    end
  end

  describe "find" do
    let(:offer) do
      { store: "https://shop.example", source: "duckduckgo", checkout: true,
        product_id: "p1", title: "Cold Brew", amount: 2400, currency: "USD", url: nil }
    end
    let(:found) { { query: "cold", candidates: [], stores: [], offers: [offer], message: "Found 1 offer(s)." } }

    def stub_find(result)
      captured = nil
      allow(Portage::Cli::Find).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::Find, call: result)
      }
      -> { captured }
    end

    it "requires a query" do
      expect { expect(described_class.run(["find"])).to eq(1) }.to output.to_stderr
    end

    it "prints the ranked offers and exits 0" do
      stub_find(found)

      output = capture_stdout { expect(described_class.run(["find", "--query", "cold"])).to eq(0) }

      expect(output).to include("Found 1 offer(s).", "https://shop.example", "Cold Brew", "24.00 USD")
    end

    it "marks browse-only offers and unknown prices" do
      stub_find(found.merge(offers: [offer.merge(checkout: false, amount: nil, currency: nil)]))

      output = capture_stdout { described_class.run(["find", "--query", "cold"]) }

      expect(output).to include("price n/a", "browse only")
    end

    it "exits 1 when nothing was found" do
      stub_find(found.merge(offers: []))

      capture_stdout { expect(described_class.run(["find", "--query", "cold"])).to eq(1) }
    end

    it "hands --max-price to Find in major units, since no offer has named a currency yet" do
      captured = stub_find(found)

      capture_stdout { described_class.run(["find", "--query", "cold", "--max-price", "24.50", "--limit", "3"]) }

      expect(captured.call).to include(query: "cold", max_price: 24.5, limit: 3)
    end

    it "passes --store through to Find" do
      captured = stub_find(found)

      capture_stdout { described_class.run(["find", "--store", "https://shop.example", "--query", "cold"]) }

      expect(captured.call).to include(query: "cold", store: "https://shop.example")
    end

    it "leaves store out when --store isn't given" do
      captured = stub_find(found)

      capture_stdout { described_class.run(["find", "--query", "cold"]) }

      expect(captured.call).not_to have_key(:store)
    end

    it "rejects a non-http(s) --store without searching" do
      captured = stub_find(found)

      expect { expect(described_class.run(["find", "--store", "ftp://shop.example", "--query", "cold"])).to eq(1) }
        .to output(/--store needs an http\(s\) store URL/).to_stderr
      expect(captured.call).to be_nil
    end

    it "still requires --query with --store" do
      stub_find(found)

      expect { expect(described_class.run(["find", "--store", "https://shop.example"])).to eq(1) }.to output.to_stderr
    end

    it "saves a store-scoped search whose offer refs resolve for pick and buy --offer" do
      allow(Portage::Cli::History).to receive(:new).and_call_original
      product = { "id" => "p1", "title" => "Cold Brew", "url" => "https://shop.example/p1",
                  "price_range" => { "min" => { "amount" => 2400, "currency" => "USD" } } }
      session = instance_double(Portage::Ucp::Client::Session, advertises?: true,
                                                               search_catalog: { "ucp" => 1, "products" => [product] })
      allow(Portage::Ucp::Client).to receive(:discover).and_return(session)

      argv = %w[find --store https://shop.example/x --query cold --json]
      out = JSON.parse(capture_stdout { described_class.run(argv) }, symbolize_names: true)

      ref = out[:offers].first[:offer_ref]
      expect(out[:search_id]).to match(/\Ase_/)
      expect(Portage::Cli::History.new.offer(ref)).to include("store" => "https://shop.example", "product_id" => "p1")
      picked = Portage::Cli::Pick.new(history: Portage::Cli::History.new, search: out[:search_id],
                                      prompt: Portage::Cli::HumanPrompt.new(via: "agent")).call
      expect(picked[:choices].first).to include(ref: ref, store: "https://shop.example")
    end
  end

  describe "buy without a url" do
    let(:offer) do
      { store: "https://shop.example", source: "duckduckgo", checkout: true,
        product_id: "p1", title: "Cold Brew", amount: 2400, currency: "USD", url: nil }
    end
    let(:found) { { query: "cold", candidates: [], stores: [], offers: [offer], message: "Found 1 offer(s)." } }

    before do
      allow($stdin).to receive(:tty?).and_return(false)
      require_approval("off")
    end

    def stub_buy
      captured = nil
      allow(Portage::Cli::Buy).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::Buy, call: report)
      }
      -> { captured }
    end

    it "buys directly from --store without searching at all" do
      captured = stub_buy
      allow(Portage::Cli::Find).to receive(:new)

      capture_stdout { described_class.run(["buy", "--query", "cold", "--store", "https://shop.example", "--yes"]) }

      expect(captured.call).to include(url: "https://shop.example", query: "cold", yes: true)
      expect(Portage::Cli::Find).not_to have_received(:new)
    end

    it "lists offers but refuses to buy when the run isn't interactive" do
      allow(Portage::Cli::Find).to receive(:new).and_return(instance_double(Portage::Cli::Find, call: found))
      allow(Portage::Cli::Buy).to receive(:new)

      output = capture_stdout { expect(described_class.run(["buy", "--query", "cold", "--yes"])).to eq(0) }

      expect(output).to include("Cold Brew")
      expect(Portage::Cli::Buy).not_to have_received(:new)
    end

    it "buys the picked offer by product id when a human picks one at the terminal" do
      allow(Portage::Cli::HumanPrompt).to receive(:open_terminal).and_return(FakeTerminal.new("1"))
      allow(Portage::Cli::Find).to receive(:new).and_return(instance_double(Portage::Cli::Find, call: found))
      captured = stub_buy

      capture_stdout { described_class.run(["buy", "--query", "cold", "--yes"]) }

      expect(captured.call).to include(url: "https://shop.example", product_id: "p1", query: "cold")
    end

    it "quits without buying on an empty pick" do
      allow(Portage::Cli::HumanPrompt).to receive(:open_terminal).and_return(FakeTerminal.new(""))
      allow(Portage::Cli::Find).to receive(:new).and_return(instance_double(Portage::Cli::Find, call: found))
      allow(Portage::Cli::Buy).to receive(:new)

      capture_stdout { described_class.run(["buy", "--query", "cold"]) }

      expect(Portage::Cli::Buy).not_to have_received(:new)
    end

    it "asks again after an out-of-range pick" do
      allow(Portage::Cli::HumanPrompt).to receive(:open_terminal).and_return(FakeTerminal.new("9", "1"))
      allow(Portage::Cli::Find).to receive(:new).and_return(instance_double(Portage::Cli::Find, call: found))
      captured = stub_buy

      capture_stdout { described_class.run(["buy", "--query", "cold", "--yes"]) }

      expect(captured.call).to include(product_id: "p1", yes: true)
    end

    it "still needs a url or a query" do
      expect { expect(described_class.run(["buy", "--yes"])).to eq(1) }.to output.to_stderr
    end

    it "treats a bare positional arg with no --query as the search query, not a store URL" do
      find_query = nil
      allow(Portage::Cli::Find).to receive(:new) { |**opts|
        find_query = opts[:query]
        instance_double(Portage::Cli::Find, call: found)
      }
      allow(Portage::Cli::Buy).to receive(:new)

      capture_stdout { described_class.run(%w[buy coffee]) }

      expect(find_query).to eq("coffee")
      expect(Portage::Cli::Buy).not_to have_received(:new)
    end

    it "still reads a URL-looking bare arg as the store, not the query" do
      captured = stub_buy
      allow(Portage::Cli::Find).to receive(:new)

      capture_stdout { described_class.run(["buy", "shop.example", "--query", "cold", "--yes"]) }

      expect(captured.call).to include(url: "shop.example", query: "cold")
      expect(Portage::Cli::Find).not_to have_received(:new)
    end

    # docs/plans/buy-skill-and-local-browser.md Phase 2b: the local index
    # is untrusted data, so an offer sourced from it must never let --yes
    # alone complete a buy — the same interactive-pick gate a web-search
    # offer gets, not a shortcut.
    it "an index-sourced offer never counts as 'picked a store' for --yes with no tty" do
      indexed_offer = offer.merge(source: "index")
      found_from_index = found.merge(offers: [indexed_offer])
      allow(Portage::Cli::Find).to receive(:new).and_return(instance_double(Portage::Cli::Find,
                                                                            call: found_from_index))
      allow(Portage::Cli::Buy).to receive(:new)

      capture_stdout { expect(described_class.run(["buy", "--query", "cold", "--yes"])).to eq(0) }

      expect(Portage::Cli::Buy).not_to have_received(:new)
    end
  end

  describe "buy --offer and quotes" do
    let(:dry_run) do
      report.merge(outcome: "dry_run", checkout_id: "chk_1", checkout_status: "ready_for_complete", currency: "USD",
                   totals: [{ "type" => "total", "amount" => 2400 }],
                   items: [{ id: "v1", title: "Cold Brew", quantity: 1 }],
                   requested: [{ item_id: "v1", title: "Cold Brew", quantity: 1 }])
    end
    let(:purchased) { dry_run.merge(outcome: "purchased") }
    let(:quotes) { Portage::Cli::Quotes.new }

    # Each Buy.new gets the next report; every option set is recorded.
    def stub_buys(*reports)
      calls = []
      queue = reports.dup
      allow(Portage::Cli::Buy).to receive(:new) { |**opts|
        calls << opts
        instance_double(Portage::Cli::Buy, call: queue.shift || reports.last)
      }
      calls
    end

    def json_of(&)
      JSON.parse(capture_stdout(&), symbolize_names: true)
    end

    def saved_quote(**fields)
      quotes.create(store: "https://shop.example", product_id: "p1", item_id: "v1", qty: 2, total: 2400,
                    currency: "USD", query: "cold", **fields)
    end

    describe "--offer" do
      let(:history) do
        instance_double(Portage::Cli::History, record_search: nil, record_purchase: nil).tap do |h|
          allow(Portage::Cli::History).to receive(:new).and_return(h)
          allow(h).to receive(:offer).with("of_aaaaaa")
                                     .and_return("offer_ref" => "of_aaaaaa", "store" => "https://shop.example",
                                                 "product_id" => "p1", "query" => "cold")
          allow(h).to receive(:offer).with("of_nope").and_return(nil)
        end
      end

      it "buys the saved offer's store and product, as if they'd been passed as flags" do
        history
        calls = stub_buys(dry_run)

        capture_stdout { described_class.run(%w[buy --offer of_aaaaaa --dry-run]) }

        expect(calls.first).to include(url: "https://shop.example", product_id: "p1", query: "cold",
                                       dry_run: true)
      end

      it "reports an unknown ref as an offer_not_found outcome and buys nothing" do
        history
        calls = stub_buys(dry_run)

        out = json_of { expect(described_class.run(%w[buy --offer of_nope --json])).to eq(1) }

        expect(out).to include(outcome: "offer_not_found", browse: false, checkout: false)
        expect(out[:message]).to include("of_nope")
        expect(calls).to be_empty
      end
    end

    describe "a --dry-run" do
      it "saves a quote and reports its quote_id" do
        history = instance_double(Portage::Cli::History, record_search: nil, record_purchase: nil)
        allow(Portage::Cli::History).to receive(:new).and_return(history)
        allow(history).to receive(:offer).and_return("offer_ref" => "of_aaaaaa", "store" => "https://shop.example",
                                                     "product_id" => "p1", "query" => "cold")
        stub_buys(dry_run)

        out = json_of { described_class.run(%w[buy --offer of_aaaaaa --qty 2 --dry-run --json]) }

        expect(out[:quote_id]).to match(/\Aqt_[0-9a-f]{12}\z/)
        expect(quotes.find(out[:quote_id])).to include(
          "offer_ref" => "of_aaaaaa", "store" => "https://shop.example", "product_id" => "p1", "qty" => 2,
          "total" => 2400, "currency" => "USD", "approved" => false
        )
      end

      it "saves a quote without an offer_ref for a plain url buy" do
        stub_buys(dry_run)

        out = json_of { described_class.run(%w[buy shop.example --query cold --dry-run --json]) }

        expect(quotes.find(out[:quote_id])).to include("offer_ref" => nil, "query" => "cold", "qty" => 1,
                                                       "store_notes" => out[:store_signals][:notes])
        expect(out[:store_signals][:notes]).to include(/haven't bought/)
      end

      it "prints the quote in plain output too" do
        stub_buys(dry_run)

        text = capture_stdout { described_class.run(%w[buy shop.example --query cold --dry-run]) }

        expect(text).to match(/quote: qt_[0-9a-f]{12}/)
        expect(text).to include("returns: https://shop.example/returns", "note: You haven't bought from shop.example")
      end

      it "saves no quote for a run that isn't a dry run" do
        stub_buys(dry_run.merge(outcome: "needs_confirmation"))

        out = json_of { described_class.run(%w[buy shop.example --query cold --json]) }

        expect(out).not_to have_key(:quote_id)
      end
    end

    describe "--quote" do
      before { require_approval("off") }

      it "refuses an unknown quote with a quote_not_found outcome" do
        calls = stub_buys(purchased)

        out = json_of { expect(described_class.run(%w[buy --quote qt_000000000000 --yes --json])).to eq(1) }

        expect(out).to include(outcome: "quote_not_found")
        expect(calls).to be_empty
      end

      it "hands Buy the quoted total and currency as its cap, plus the quote's store and title" do
        quote = saved_quote(title: "Cold Brew")
        calls = stub_buys(purchased)

        out = json_of { described_class.run(["buy", "--quote", quote["quote_id"], "--yes", "--json"]) }

        expect(out[:outcome]).to eq("purchased")
        expect(calls.length).to eq(1)
        expect(calls.first).to include(url: "https://shop.example", product_id: "p1", query: "cold", qty: 2,
                                       yes: true, quote_total: 2400, quote_currency: "USD",
                                       quote_store: "https://shop.example", quote_title: "Cold Brew",
                                       quote_id: quote["quote_id"], quote_item_id: "v1")
      end

      it "reports Buy's quote_changed refusal with the quote_id, and leaves the quote unspent" do
        quote = saved_quote(total: 2000)
        stub_buys(report.merge(outcome: "quote_changed", browse: true, checkout: true, quoted_total: 2000,
                               current_total: 2400, handoff: nil))

        out = json_of { described_class.run(["buy", "--quote", quote["quote_id"], "--yes", "--json"]) }

        expect(out).to include(outcome: "quote_changed", quote_id: quote["quote_id"], quoted_total: 2000,
                               current_total: 2400)
        expect(quotes.find(quote["quote_id"])).not_to have_key("used_at")
      end

      it "spends the quote on a purchase, and refuses a second run with quote_used" do
        quote = saved_quote
        calls = stub_buys(purchased)

        json_of { described_class.run(["buy", "--quote", quote["quote_id"], "--yes", "--json"]) }
        out = json_of { expect(described_class.run(["buy", "--quote", quote["quote_id"], "--yes", "--json"])).to eq(1) }

        expect(quotes.find(quote["quote_id"])).to include("used_at")
        expect(out).to include(outcome: "quote_used")
        expect(calls.length).to eq(1)
      end

      it "spends the quote on a pending payment, so it can't be paid twice" do
        quote = saved_quote
        stub_buys(dry_run.merge(outcome: "payment_pending", handoff: nil))

        json_of { described_class.run(["buy", "--quote", quote["quote_id"], "--yes", "--json"]) }

        expect(quotes.find(quote["quote_id"])).to include("used_at")
      end

      it "spends the quote on a hand-off outcome too" do
        quote = saved_quote
        stub_buys(dry_run.merge(outcome: "policy_blocked", handoff: { opened: true, notified: false }))

        json_of { described_class.run(["buy", "--quote", quote["quote_id"], "--yes", "--json"]) }

        expect(quotes.find(quote["quote_id"])).to include("used_at")
      end

      it "leaves the quote usable after an outcome that neither bought nor handed off" do
        quote = saved_quote
        stub_buys(dry_run.merge(outcome: "no_payment_token"))

        json_of { described_class.run(["buy", "--quote", quote["quote_id"], "--yes", "--json"]) }

        expect(quotes.find(quote["quote_id"])).not_to have_key("used_at")
      end

      it "doesn't reprice or spend the quote without --yes" do
        quote = saved_quote
        calls = stub_buys(dry_run.merge(outcome: "needs_confirmation"))

        out = json_of { described_class.run(["buy", "--quote", quote["quote_id"], "--json"]) }

        expect(out[:outcome]).to eq("needs_confirmation")
        expect(calls.length).to eq(1)
        expect(quotes.find(quote["quote_id"])).not_to have_key("used_at")
      end
    end
  end

  describe "history" do
    def stub_history
      instance_double(Portage::Cli::History).tap do |h|
        allow(Portage::Cli::History).to receive(:new).and_return(h)
      end
    end

    it "records a search after find runs" do
      allow(Portage::Cli::Find).to receive(:new)
        .and_return(instance_double(Portage::Cli::Find,
                                    call: { query: "cold", candidates: [], stores: [], offers: [],
                                            message: "none" }))
      h = stub_history
      allow(h).to receive(:record_search)

      capture_stdout { described_class.run(["find", "--query", "cold"]) }

      expect(h).to have_received(:record_search).with(query: "cold", offer_count: 0, message: "none", offers: [])
    end

    it "hands the offers, with their refs, to the saved search" do
      offers = [{ offer_ref: "of_aaaaaa", store: "https://shop.example", product_id: "p1", title: "Cold Brew",
                  amount: 2400, currency: "USD" }]
      allow(Portage::Cli::Find).to receive(:new)
        .and_return(instance_double(Portage::Cli::Find,
                                    call: { query: "cold", candidates: [], stores: [], offers: offers,
                                            message: "Found 1 offer(s)." }))
      h = stub_history
      allow(h).to receive(:record_search)

      capture_stdout { described_class.run(["find", "--query", "cold"]) }

      expect(h).to have_received(:record_search).with(hash_including(offers: offers))
    end

    it "records every buy that created a checkout as a purchase, with its outcome and what it holds" do
      h = stub_history
      allow(h).to receive(:record_purchase)
      held = report.merge(outcome: "policy_blocked", checkout_id: "chk_1", checkout_status: "ready_for_complete",
                          checkout_url: "https://shop.example/c/1", currency: "USD",
                          totals: [{ "type" => "total", "amount" => 1200 }],
                          items: [{ id: "v1", title: "Cold Brew", quantity: 1 }])
      allow(Portage::Cli::Buy).to receive(:new).and_return(instance_double(Portage::Cli::Buy, call: held))

      capture_stdout { described_class.run(["buy", "shop.example", "--query", "cold"]) }

      expect(h).to have_received(:record_purchase).with(
        hash_including(url: "https://shop.example", query: "cold", outcome: "policy_blocked", checkout_id: "chk_1",
                       checkout_url: "https://shop.example/c/1", total: 1200, currency: "USD",
                       items: [{ "id" => "v1", "title" => "Cold Brew", "quantity" => 1 }])
      )
    end

    it "records a buy that never reached a checkout as a search at that store, not a purchase" do
      h = stub_history
      allow(h).to receive(:record_purchase)
      allow(h).to receive(:record_search)
      no_match = report.merge(outcome: "no_match", message: "No product matched \"cold\".")
      allow(Portage::Cli::Buy).to receive(:new).and_return(instance_double(Portage::Cli::Buy, call: no_match))

      capture_stdout { described_class.run(["buy", "shop.example", "--query", "cold"]) }

      expect(h).not_to have_received(:record_purchase)
      expect(h).to have_received(:record_search).with(query: "cold", url: "https://shop.example", offer_count: 1,
                                                      message: "No product matched \"cold\".")
    end

    it "records the search behind a buy with no url" do
      allow(Portage::Cli::Find).to receive(:new)
        .and_return(instance_double(Portage::Cli::Find, call: { query: "cold", offers: [], message: "none" }))
      h = stub_history
      allow(h).to receive(:record_search)

      capture_stdout { described_class.run(["buy", "--query", "cold"]) }

      expect(h).to have_received(:record_search).with(query: "cold", offer_count: 0, message: "none", offers: [])
    end

    it "lists purchases and searches" do
      h = stub_history
      allow(h).to receive(:purchases).and_return(
        [{ "url" => "https://shop.example", "query" => "cold", "outcome" => "low_confidence",
           "checkout_url" => "https://shop.example/c/1", "total" => 1200, "currency" => "USD",
           "items" => [{ "id" => "v1", "title" => "Cold Brew", "quantity" => 2 }], "at" => 0 },
         { "url" => "https://old.example", "query" => "tea", "checkout_status" => "completed", "at" => 0 }]
      )
      allow(h).to receive(:searches).and_return([{ "query" => "cold", "offer_count" => 1, "at" => 0 }])

      output = capture_stdout { expect(described_class.run(["history"])).to eq(0) }

      expect(output).to include("Purchases:", "Searches:", "\"cold\"")
      expect(output).to include("low_confidence — https://shop.example (cold) — Cold Brew x2 — 12.00 USD — " \
                                "https://shop.example/c/1")
      # An entry recorded before `outcome` existed still lists.
      expect(output).to include("completed — https://old.example (tea)")
    end

    it "filters to just purchases or searches" do
      h = stub_history
      allow(h).to receive(:purchases).and_return([])
      allow(h).to receive(:searches).and_return([])

      capture_stdout { described_class.run(["history", "list", "--purchases"]) }

      expect(h).to have_received(:purchases)
      expect(h).not_to have_received(:searches)
    end

    it "clears history, optionally scoped to one kind" do
      h = stub_history
      allow(h).to receive(:clear)

      capture_stdout { described_class.run(["history", "clear", "--searches"]) }

      expect(h).to have_received(:clear).with(kind: "searches")
    end

    it "prints usage for an unknown history subcommand" do
      expect { expect(described_class.run(%w[history nope])).to eq(1) }.to output.to_stderr
    end
  end

  describe "policy" do
    around { |example| Dir.mktmpdir { |dir| @policy_path = File.join(dir, "policy.json") and example.run } }

    before { allow(Portage::Ucp::Policy).to receive(:load).and_return(Portage::Ucp::Policy.load(path: @policy_path)) }

    it "reports no policy configured by default" do
      output = capture_stdout { expect(described_class.run(%w[policy show])).to eq(0) }

      expect(output).to include("no policy configured")
    end

    def persisted_policy = JSON.parse(File.read(@policy_path))

    it "sets a per-transaction cap and shows it back" do
      capture_stdout { described_class.run(%w[policy set --per-transaction-cap 5000 --currency USD]) }

      expect(persisted_policy["per_transaction_cap"]).to eq({ "amount" => 5000, "currency" => "USD" })
    end

    it "requires --currency alongside a cap" do
      expect { described_class.run(%w[policy set --per-transaction-cap 5000]) }.to raise_error(ArgumentError)
    end

    it "appends to the merchant allowlist across separate invocations" do
      capture_stdout { described_class.run(%w[policy set --allow shop-a.example.com]) }
      capture_stdout { described_class.run(%w[policy set --allow shop-b.example.com]) }

      expect(persisted_policy["merchant_allowlist"]).to eq(%w[shop-a.example.com shop-b.example.com])
    end

    it "clears the allowlist" do
      capture_stdout { described_class.run(%w[policy set --allow shop-a.example.com]) }
      capture_stdout { described_class.run(%w[policy set --clear-allowlist]) }

      expect(persisted_policy["merchant_allowlist"]).to eq([])
    end

    it "prints usage for an unknown policy subcommand" do
      expect { expect(described_class.run(%w[policy nope])).to eq(1) }.to output.to_stderr
    end
  end

  describe "buy --wait (docs/plans/handoff-reconcile.md Phase 3)" do
    let(:transaction_log) { Portage::Ucp::Support::TransactionLog.new }
    let(:handoff_report) do
      { url: "https://shop.example", source: "native_ucp", browse: true, checkout: true, checkout_id: "chk_1",
        checkout_url: "https://shop.example/c/chk_1", outcome: "requires_escalation", message: "hand off",
        products: [], warnings: [], handoff: { url: "https://shop.example/c/chk_1", opened: false,
                                               notified: false, notify_error: nil } }
    end

    def reserve_pending
      transaction_log.reserve(idempotency_key: "portage-buy:shop.example:chk_1", checkout_id: "chk_1",
                              payment_token_ref: nil, shop: "shop.example", settled_by: "shopper")
    end

    def stub_buy(report)
      allow(Portage::Cli::Buy).to receive(:new).and_return(instance_double(Portage::Cli::Buy, call: report))
    end

    it "never passes --wait/--wait-timeout through to Buy.new" do
      captured = nil
      allow(Portage::Cli::Buy).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::Buy, call: report)
      }

      capture_stdout { described_class.run(%w[buy shop.example --query cold --wait --wait-timeout 5m]) }

      expect(captured).not_to have_key(:wait)
      expect(captured).not_to have_key(:wait_timeout)
    end

    it "does nothing extra when there's no handoff to wait on" do
      stub_buy(report)
      expect(Portage::Cli::HandoffWaiter).not_to receive(:new)

      capture_stdout { described_class.run(%w[buy shop.example --query cold --wait]) }
    end

    it "polls until the handoff settles, then reports it" do
      stub_buy(handoff_report)
      reserve_pending
      settled = Portage::Cli::HandoffReconciler::Result.new(idempotency_key: "portage-buy:shop.example:chk_1",
                                                            settled: true, status: "complete", order_id: "ord_1",
                                                            amount: 4200, currency: "USD")
      allow(Portage::Cli::HandoffReconciler).to receive(:new)
        .and_return(instance_double(Portage::Cli::HandoffReconciler, call: settled))

      output = capture_stdout { described_class.run(%w[buy shop.example --query cold --wait]) }

      expect(output).to include("requires_escalation")
    end

    it "streams NDJSON events under --wait --json, ending with the final report object" do
      stub_buy(handoff_report)
      reserve_pending
      settled = Portage::Cli::HandoffReconciler::Result.new(idempotency_key: "portage-buy:shop.example:chk_1",
                                                            settled: true, status: "complete", order_id: "ord_1",
                                                            amount: 4200, currency: "USD", note: "a note")
      allow(Portage::Cli::HandoffReconciler).to receive(:new)
        .and_return(instance_double(Portage::Cli::HandoffReconciler, call: settled))

      output = capture_stdout { described_class.run(%w[buy shop.example --query cold --wait --json]) }
      lines = output.lines.map(&:strip).reject(&:empty?)

      first_event = JSON.parse(lines.first)
      expect(first_event).to include("event" => "handoff", "checkout_id" => "chk_1")
      settled_event = JSON.parse(lines[1])
      expect(settled_event).to include("event" => "handoff_settled", "result" => "complete", "order_id" => "ord_1",
                                       "note" => "a note")
      final = JSON.parse(lines[2..].join("\n"))
      expect(final).to include("outcome" => "requires_escalation")
      expect(final["reconcile"]).to include("status" => "complete")
    end

    it "forces the terminal notify channel in plain mode but not under --json" do
      stub_buy(handoff_report)
      reserve_pending
      settled = Portage::Cli::HandoffReconciler::Result.new(idempotency_key: "portage-buy:shop.example:chk_1",
                                                            settled: true, status: "complete")
      allow(Portage::Cli::HandoffReconciler).to receive(:new)
        .and_return(instance_double(Portage::Cli::HandoffReconciler, call: settled))

      captured_channels = nil
      allow(Portage::Cli::ReconcileNotify).to receive(:resolve) { |**kwargs| captured_channels = kwargs[:extra] }

      capture_stdout { described_class.run(%w[buy shop.example --query cold --wait]) }
      expect(captured_channels).to eq(["terminal"])

      capture_stdout { described_class.run(%w[buy shop.example --query cold --wait --json]) }
      expect(captured_channels).to eq([])
    end

    it "passes --wait-timeout through to HandoffWaiter" do
      stub_buy(handoff_report)
      reserve_pending
      settled = Portage::Cli::HandoffReconciler::Result.new(idempotency_key: "portage-buy:shop.example:chk_1",
                                                            settled: true, status: "complete")
      allow(Portage::Cli::HandoffReconciler).to receive(:new)
        .and_return(instance_double(Portage::Cli::HandoffReconciler, call: settled))
      captured = nil
      allow(Portage::Cli::HandoffWaiter).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::HandoffWaiter, call: settled)
      }

      capture_stdout { described_class.run(%w[buy shop.example --query cold --wait --wait-timeout 5m]) }

      expect(captured[:wait_timeout_override]).to eq("5m")
    end
  end

  describe "orders list" do
    # The suite shares one HOME, so earlier examples may have journalled.
    before do
      allow(Portage::Cli::History).to receive(:new).and_call_original
      FileUtils.rm_f(Portage::Ucp::Journal::FileStore::PATH)
    end

    it "reports no orders when the records are empty" do
      output = capture_stdout { expect(described_class.run(%w[orders list])).to eq(0) }

      expect(output).to include("(no orders)")
    end

    it "rejects a --limit below 1" do
      expect { expect(described_class.run(%w[orders list --limit 0])).to eq(1) }
        .to output(/--limit must be positive/).to_stderr
    end

    it "prints entries as JSON under --json, filtered by --query" do
      store = Portage::Ucp::Journal::FileStore.new
      %w[a b].each do |s|
        store.append("shop" => "#{s}.example", "product_id" => "p", "quantity" => 1, "amount" => 500,
                     "currency" => "USD", "order_id" => "ord_#{s}", "idempotency_key" => "k#{s}",
                     "recorded_at" => "2026-10-01T10:00:00Z")
      end

      output = capture_stdout { described_class.run(%w[orders list --json --query b.example]) }

      expect(JSON.parse(output).map { |e| e["order_id"] }).to eq(["ord_b"])
      expect(capture_stdout { described_class.run(%w[orders list]) }).to include("ord_a").and include("[journal]")
    end
  end

  # From a purchase at a remote store to the store's word on where it is,
  # through the real records.
  describe "orders status" do
    let(:session) { instance_double(Portage::Ucp::Client::Session) }
    let(:order) do
      { "id" => "ord_1", "currency" => "USD", "line_items" => [{ "id" => "li_1", "status" => "fulfilled" }],
        "fulfillment" => { "events" => [{ "type" => "shipped", "carrier" => "UPS", "tracking_number" => "1Z9" }] } }
    end

    before do
      allow(Portage::Cli::History).to receive(:new).and_call_original
      FileUtils.rm_f([Portage::Ucp::Journal::FileStore::PATH, Portage::Cli::History::PATH])
      allow(Portage::Ucp::Client).to receive(:discover).and_return(session)
      report = { url: "https://shop.example", outcome: "purchased", source: "native_ucp", checkout_id: "chk_1",
                 products: [], items: [], message: "Purchased.", order_id: "ord_1",
                 permalink_url: "https://shop.example/o/1" }
      allow(Portage::Cli::Buy).to receive(:new).and_return(instance_double(Portage::Cli::Buy, call: report))
      capture_stdout { described_class.run(%w[buy https://shop.example --query kettle --json]) }
    end

    after { FileUtils.rm_f(Portage::Cli::History::PATH) }

    def run(*args)
      code = nil
      [capture_stdout { code = described_class.run(["orders", "status", *args]) }, code]
    end

    it "finds the store of an order `buy` placed, asks it, and changes no record" do
      allow(session).to receive(:get_order).and_return(order)
      files = -> { Dir.glob(File.join(Dir.home, ".portage", "**", "*")).select { |f| File.file?(f) } }
      before = files.call.to_h { |f| [f, File.read(f)] }
      expect(Portage::Cli::ReconcileNotifier).not_to receive(:new)

      output, code = run("ord_1", "--json")

      expect(code).to eq(0)
      expect(JSON.parse(output)).to include("outcome" => "order_status", "permalink_url" => "https://shop.example/o/1")
      expect(files.call.to_h { |f| [f, File.read(f)] }).to eq(before)
      expect(Portage::Ucp::Support::TransactionLog.new.all).to be_empty
      text, = run("ord_1")
      expect(text).to include("li_1 — fulfilled", "shipped — UPS — 1Z9", "https://shop.example/o/1")
    end

    it "gives the permalink and exits 1 when the store refuses" do
      allow(session).to receive(:get_order).and_raise(Portage::Ucp::Client::ServerError, "HTTP 401: no")

      output, code = run("ord_1")

      expect(code).to eq(1)
      expect(output).to include("[store_refused]", "https://shop.example/o/1")
    end

    it "sends --checkout to the pending payment check" do
      output, code = run("--checkout", "chk_1", "--json")

      expect(code).to eq(1)
      expect(JSON.parse(output)).to include("outcome" => "not_pending")
    end

    it "needs exactly one thing to look up" do
      [[], [""], %w[a b], %w[a --checkout b], %w[--nope]].each do |args|
        expect { expect(described_class.run(["orders", "status", *args])).to eq(1) }.to output(/usage/).to_stderr
      end
    end
  end

  describe "orders reconcile" do
    let(:transaction_log) { Portage::Ucp::Support::TransactionLog.new }

    it "reports nothing to reconcile when the log is empty" do
      output = capture_stdout { expect(described_class.run(%w[orders reconcile])).to eq(0) }

      expect(output).to include("nothing to reconcile")
    end

    it "reconciles every pending shopper record" do
      transaction_log.reserve(idempotency_key: "k1", checkout_id: "chk_1", payment_token_ref: nil,
                              settled_by: "shopper")
      result = Portage::Cli::HandoffReconciler::Result.new(idempotency_key: "k1", settled: true, status: "failed",
                                                           resolution: "expired", note: "a note")
      allow(Portage::Cli::HandoffReconciler).to receive(:new)
        .and_return(instance_double(Portage::Cli::HandoffReconciler, call: result))

      output = capture_stdout { expect(described_class.run(%w[orders reconcile])).to eq(0) }

      expect(output).to include("k1: failed").and include("resolution: expired").and include("a note")
    end

    it "reconciles only the named --checkout" do
      transaction_log.reserve(idempotency_key: "k1", checkout_id: "chk_1", payment_token_ref: nil,
                              settled_by: "shopper")
      transaction_log.reserve(idempotency_key: "k2", checkout_id: "chk_2", payment_token_ref: nil,
                              settled_by: "shopper")
      seen = []
      reconciler = instance_double(Portage::Cli::HandoffReconciler)
      allow(reconciler).to receive(:call) do |record|
        seen << record["checkout_id"]
        Portage::Cli::HandoffReconciler::Result.new(idempotency_key: record["idempotency_key"], settled: false,
                                                    note: "pending")
      end
      allow(Portage::Cli::HandoffReconciler).to receive(:new).and_return(reconciler)

      capture_stdout { described_class.run(%w[orders reconcile --checkout chk_2]) }

      expect(seen).to eq(["chk_2"])
    end

    it "emits JSON under --json" do
      transaction_log.reserve(idempotency_key: "k1", checkout_id: "chk_1", payment_token_ref: nil,
                              settled_by: "shopper")
      result = Portage::Cli::HandoffReconciler::Result.new(idempotency_key: "k1", settled: false, note: "pending")
      allow(Portage::Cli::HandoffReconciler).to receive(:new)
        .and_return(instance_double(Portage::Cli::HandoffReconciler, call: result))

      output = capture_stdout { described_class.run(%w[orders reconcile --json]) }

      expect(JSON.parse(output)).to eq([{ "idempotency_key" => "k1", "settled" => false, "note" => "pending" }])
    end

    it "prints usage for an unknown orders subcommand" do
      expect { expect(described_class.run(%w[orders nope])).to eq(1) }.to output.to_stderr
    end
  end

  describe "index (docs/plans/buy-skill-and-local-browser.md Phase 2b)" do
    it "builds the index and prints a summary" do
      builder = instance_double(Portage::Cli::Index::Builder,
                                build: { sources_run: ["stores_file"], candidates: 2, new_origins_checked: ["a"],
                                         verified: ["a"], capped: false, products_added: 1 })
      allow(Portage::Cli::Index::Builder).to receive(:new).and_return(builder)

      output = capture_stdout { expect(described_class.run(%w[index build])).to eq(0) }

      expect(output).to include("stores_file").and include("1 verified")
    end

    it "passes --sources and --queries through to the builder" do
      allow(Portage::Cli::Index::Sources).to receive(:by_name).with(["stores_file"]).and_return([:stub])
      captured = nil
      allow(Portage::Cli::Index::Builder).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::Index::Builder, build: { sources_run: [], candidates: 0,
                                                               new_origins_checked: [], verified: [], capped: false,
                                                               products_added: 0 })
      }

      Dir.mktmpdir do |dir|
        queries_file = File.join(dir, "queries.txt")
        File.write(queries_file, "hiking boots\ncoffee\n")

        capture_stdout do
          described_class.run(["index", "build", "--sources", "stores_file", "--queries",
                               queries_file])
        end

        expect(captured[:sources]).to eq([:stub])
      end
    end

    it "says --queries does nothing unless the source that reads it is named" do
      builder = instance_double(Portage::Cli::Index::Builder,
                                build: { sources_run: [], candidates: 0, new_origins_checked: [], verified: [],
                                         capped: false, products_added: 0 })
      allow(Portage::Cli::Index::Builder).to receive(:new).and_return(builder)

      Dir.mktmpdir do |dir|
        file = File.join(dir, "queries.txt")
        File.write(file, "coffee")
        run = ->(*extra) { capture_stdout { described_class.run(["index", "build", "--queries", file, *extra]) } }

        expect { run.call }.to output(/--sources shopify_catalog/).to_stderr
        expect { run.call("--sources", "shopify_catalog") }.not_to output.to_stderr
      end
    end

    it "passes --export through to the builder and reports what was written" do
      builder = instance_double(Portage::Cli::Index::Builder,
                                build: { sources_run: [], candidates: 0, new_origins_checked: [], verified: [],
                                         capped: false, products_added: 0,
                                         exported: { dir: "/tmp/out", stores: 2, products: 3 } })
      allow(Portage::Cli::Index::Builder).to receive(:new).and_return(builder)

      output = capture_stdout do
        expect(described_class.run(%w[index build --export /tmp/out])).to eq(0)
      end

      expect(builder).to have_received(:build).with(hash_including(export: "/tmp/out"))
      expect(output).to include("Exported 2 store(s), 3 product(s) to /tmp/out.")
    end

    it "refreshes instead of building fresh when given 'refresh'" do
      builder = instance_double(Portage::Cli::Index::Builder)
      allow(builder).to receive(:refresh).and_return({ sources_run: [], candidates: 0, new_origins_checked: [],
                                                       verified: [], capped: false, products_added: 0 })
      allow(Portage::Cli::Index::Builder).to receive(:new).and_return(builder)

      capture_stdout { described_class.run(%w[index refresh]) }

      expect(builder).to have_received(:refresh)
    end

    it "shows stores and products as JSON" do
      allow(Portage::Cli::Index::Store).to receive(:new)
        .and_return(instance_double(Portage::Cli::Index::Store, all: [{ "origin" => "https://a.example" }]))
      allow(Portage::Cli::Index::ProductStore).to receive(:new)
        .and_return(instance_double(Portage::Cli::Index::ProductStore, all: [{ "title" => "Widget" }]))

      output = capture_stdout { expect(described_class.run(%w[index show --json])).to eq(0) }

      expect(JSON.parse(output)).to eq({ "stores" => [{ "origin" => "https://a.example" }],
                                         "products" => [{ "title" => "Widget" }] })
    end

    it "shows only stores with --stores" do
      allow(Portage::Cli::Index::Store).to receive(:new)
        .and_return(instance_double(Portage::Cli::Index::Store, all: [{ "origin" => "https://a.example" }]))
      allow(Portage::Cli::Index::ProductStore).to receive(:new)
        .and_return(instance_double(Portage::Cli::Index::ProductStore, all: [{ "title" => "Widget" }]))

      output = capture_stdout { described_class.run(%w[index show --stores --json]) }

      expect(JSON.parse(output)["products"]).to eq([])
    end

    it "adds a URL to the index" do
      builder = instance_double(Portage::Cli::Index::Builder)
      allow(builder).to receive(:add).with("https://shop.example", crawl: false)
                                     .and_return({ added: true, origin: "https://shop.example", message: "Added." })
      allow(Portage::Cli::Index::Builder).to receive(:new).and_return(builder)

      expect(capture_stdout { described_class.run(%w[index add https://shop.example]) }).to include("Added.")
    end

    it "removes a host from the index" do
      builder = instance_double(Portage::Cli::Index::Builder)
      allow(builder).to receive(:remove).with("shop.example").and_return({ removed: true, message: "Removed." })
      allow(Portage::Cli::Index::Builder).to receive(:new).and_return(builder)

      expect(capture_stdout { described_class.run(%w[index remove shop.example]) }).to include("Removed.")
    end

    it "lists every source, name/description/path" do
      output = capture_stdout { expect(described_class.run(%w[index sources])).to eq(0) }

      expect(output).to include("shopify_catalog").and include("stores_file").and include("wikidata")
    end

    it "prints usage for an unknown index subcommand" do
      expect { expect(described_class.run(%w[index nope])).to eq(1) }.to output.to_stderr
    end
  end

  describe "browser import (docs/plans/buy-skill-and-local-browser.md Phase 3)" do
    let(:plan) do
      { browser: "chrome", profiles: 1, files_opened: ["/x/Default/History"], rows: { history: 3, bookmark: 1 },
        domains: 3, skipped: { "webmail" => 1 }, already_indexed: 0, known: 0, probed: 2, cached_miss: 0,
        not_ucp: 1, unprobed: 0, capped: false, products: [],
        kept: [{ domain: "shop.example", origin: "https://shop.example", verdict: "ucp", sources: ["history"],
                 visits: 3, categories: { "187" => 3 }, category_names: ["Apparel & Accessories > Shoes"],
                 capabilities: ["catalog"] }] }
    end
    let(:importer) { instance_double(Portage::Cli::BrowserImport::Importer, plan: plan, save: { stores: 1, products: 0 }) }

    before do
      allow(Portage::Cli::BrowserImport::Importer).to receive(:new).and_return(importer)
      allow($stdin).to receive(:tty?).and_return(false)
      # Never look for a real browser profile under the developer's home.
      allow(Portage::Cli::BrowserImport::Profiles).to receive_messages(detect: "chrome", default_root: "/nonexistent")
    end

    def run_json(*args)
      output = capture_stdout { @status = described_class.run(["browser", "import", *args, "--json"]) }
      JSON.parse(output)
    end

    it "never saves on --dry-run" do
      result = run_json("--dry-run", "--yes")

      expect(@status).to eq(0)
      expect(result).to include("saved" => false, "needs_confirmation" => false,
                                "message" => "Dry run — nothing saved.")
      expect(importer).not_to have_received(:save)
    end

    it "never saves under --json without --yes — it asks the caller to confirm instead" do
      result = run_json

      expect(@status).to eq(0)
      expect(result).to include("saved" => false, "needs_confirmation" => true)
      expect(result["message"]).to include("--yes")
      expect(result["kept"].first).to include("domain" => "shop.example",
                                              "category_names" => ["Apparel & Accessories > Shoes"])
      expect(importer).not_to have_received(:save)
    end

    it "saves on an explicit --yes" do
      result = run_json("--yes")

      expect(result).to include("saved" => true, "message" => "Saved 1 store(s) and 0 product(s) to your local index.")
      expect(importer).to have_received(:save).with(plan)
    end

    it "shows the list, then asks at a TTY and saves only on 'y'" do
      allow($stdin).to receive(:tty?).and_return(true)
      allow($stdin).to receive(:gets).and_return("y\n")

      output = capture_stdout { expect(described_class.run(%w[browser import])).to eq(0) }

      expect(output).to include("shop.example — ucp — Apparel & Accessories > Shoes (history, 3 visit(s))",
                                "Skipped 1 webmail", "Save these 1 store(s)", "Saved 1 store(s)")
      expect(importer).to have_received(:save)
    end

    it "shows the list but saves nothing with no TTY and no --yes" do
      output = capture_stdout { described_class.run(%w[browser import]) }

      expect(output).to include("shop.example", "Nothing saved")
      expect(importer).not_to have_received(:save)
    end

    it "passes the browser, profile root and caps through" do
      capture_stdout do
        described_class.run(%w[browser import --browser firefox --profile-root /tmp/ff --history-days 30
                               --max-probes 10 --include-product-pages --exclude a.example,b.example --dry-run])
      end

      expect(importer).to have_received(:plan).with(
        having_attributes(browser: "firefox", root: "/tmp/ff", history_days: 30, max_probes: 10,
                          include_product_pages: true, exclude: %w[a.example b.example])
      )
    end

    it "reports a read error (e.g. Safari without Full Disk Access) and exits 1 without saving" do
      allow(importer).to receive(:plan).and_return({ browser: "safari", error: "full_disk_access_required",
                                                     message: "Full Disk Access needed." })

      result = run_json("--browser", "safari", "--yes")

      expect(@status).to eq(1)
      expect(result).to include("error" => "full_disk_access_required", "saved" => false)
      expect(importer).not_to have_received(:save)
    end

    it "rejects an unknown --browser" do
      expect { expect(described_class.run(%w[browser import --browser netscape])).to eq(1) }.to output.to_stderr
    end

    it "prints usage for an unknown browser subcommand" do
      expect { expect(described_class.run(%w[browser nope])).to eq(1) }.to output.to_stderr
    end
  end

  describe "browser profile (docs/plans/buy-skill-and-local-browser.md Phase 6)" do
    let(:profile) { instance_double(Portage::Cli::BrowserProfile::Profile, port: 9223, dir: "/x/chrome/profile") }

    before { allow(Portage::Cli::BrowserProfile::Profile).to receive(:new).and_return(profile) }

    def run_json(*args)
      output = capture_stdout { @status = described_class.run(["browser", "profile", *args, "--json"]) }
      JSON.parse(output)
    end

    it "init creates the dedicated profile directory" do
      allow(profile).to receive(:init!).and_return(browser: "chrome", dir: "/x/chrome/profile", port: 9223,
                                                   created: true)

      result = run_json("init")

      expect(@status).to eq(0)
      expect(result).to include("created" => true, "dir" => "/x/chrome/profile")
    end

    it "open launches (or attaches to) the profile and reports the target" do
      allow(profile).to receive(:open!).with(url: "https://shop.example").and_return(
        running: true, browser: "chrome", dir: "/x/chrome/profile", port: 9223, target: { "id" => "1" }
      )

      result = run_json("open", "--url", "https://shop.example")

      expect(@status).to eq(0)
      expect(result).to include("running" => true, "target" => { "id" => "1" })
    end

    it "open reports a browser-not-found error rather than raising" do
      allow(profile).to receive(:open!).and_raise(Portage::Cli::BrowserProfile::BrowserNotFoundError,
                                                  "chrome isn't installed on this machine")

      result = run_json("open")

      expect(@status).to eq(1)
      expect(result).to include("error" => "BrowserNotFoundError",
                                "message" => "chrome isn't installed on this machine")
    end

    it "status reports not running when the profile has no CDP endpoint up" do
      allow(profile).to receive(:status).and_return(running: false, browser: "chrome", dir: "/x/chrome/profile",
                                                    port: 9223)

      result = run_json("status")

      expect(@status).to eq(0)
      expect(result).to include("running" => false)
    end

    it "passes --browser and --port through to the Profile it builds" do
      allow(profile).to receive(:status).and_return(running: false)

      capture_stdout { described_class.run(%w[browser profile status --browser brave --port 9333]) }

      expect(Portage::Cli::BrowserProfile::Profile).to have_received(:new).with(browser: "brave", port: 9333)
    end

    it "prints usage for an unknown browser profile subcommand" do
      expect { expect(described_class.run(%w[browser profile nope])).to eq(1) }.to output.to_stderr
    end
  end

  describe "portage buy --handoff-target profile attaches a browser profile bridge " \
           "(docs/plans/buy-skill-and-local-browser.md Phase 6)" do
    let(:captured) { {} }

    before do
      allow(Portage::Cli::Buy).to receive(:new) do |**opts|
        captured.replace(opts)
        instance_double(Portage::Cli::Buy, call: report)
      end
    end

    it "never attaches a bridge for any target but profile" do
      expect(Portage::Cli).not_to receive(:profile_webmcp_bridge)

      capture_stdout { described_class.run(%w[buy shop.example --query cold --dry-run]) }

      expect(captured[:webmcp_bridge]).to be_nil
    end

    it "attaches nothing when portage-ucp-webmcp isn't available" do
      allow(Portage::Cli::Webmcp).to receive(:available?).and_return(false)

      capture_stdout do
        described_class.run(%w[buy shop.example --query cold --dry-run --handoff-target profile])
      end

      expect(captured[:webmcp_bridge]).to be_nil
    end

    it "attaches nothing when the profile isn't running" do
      allow(Portage::Cli::Webmcp).to receive(:available?).and_return(true)
      not_running = instance_double(Portage::Cli::BrowserProfile::Profile, status: { running: false })
      allow(Portage::Cli::BrowserProfile::Profile).to receive(:new).and_return(not_running)

      capture_stdout do
        described_class.run(%w[buy shop.example --query cold --dry-run --handoff-target profile])
      end

      expect(captured[:webmcp_bridge]).to be_nil
    end

    it "opens a new tab and attaches a CdpSocket-backed bridge when the profile is running" do
      allow(Portage::Cli::Webmcp).to receive(:available?).and_return(true)
      running = instance_double(Portage::Cli::BrowserProfile::Profile, status: { running: true }, port: 9223)
      allow(Portage::Cli::BrowserProfile::Profile).to receive(:new).and_return(running)
      allow(Portage::Cli::BrowserProfile::Cdp).to receive(:list).with(port: 9223).and_return([])
      allow(Portage::Cli::BrowserProfile::Cdp).to receive(:new_tab).with(port: 9223, url: "https://shop.example")
                                                                   .and_return("webSocketDebuggerUrl" => "ws://x")
      socket = instance_double(Portage::Cli::BrowserProfile::CdpSocket)
      allow(Portage::Cli::BrowserProfile::CdpSocket).to receive(:connect).with("ws://x").and_return(socket)

      capture_stdout do
        described_class.run(%w[buy shop.example --query cold --dry-run --handoff-target profile])
      end

      expect(captured[:webmcp_bridge]).to be_a(Portage::Cli::BrowserProfile::Bridge)
    end

    it "reuses an existing tab already on the store's host instead of opening a new one" do
      allow(Portage::Cli::Webmcp).to receive(:available?).and_return(true)
      running = instance_double(Portage::Cli::BrowserProfile::Profile, status: { running: true }, port: 9223)
      allow(Portage::Cli::BrowserProfile::Profile).to receive(:new).and_return(running)
      allow(Portage::Cli::BrowserProfile::Cdp).to receive(:list).with(port: 9223).and_return(
        [{ "type" => "page", "url" => "https://shop.example/cart", "webSocketDebuggerUrl" => "ws://existing" }]
      )
      allow(Portage::Cli::BrowserProfile::Cdp).to receive(:new_tab)
      socket = instance_double(Portage::Cli::BrowserProfile::CdpSocket)
      allow(Portage::Cli::BrowserProfile::CdpSocket).to receive(:connect).with("ws://existing").and_return(socket)

      capture_stdout do
        described_class.run(%w[buy shop.example --query cold --dry-run --handoff-target profile])
      end

      expect(captured[:webmcp_bridge]).to be_a(Portage::Cli::BrowserProfile::Bridge)
      expect(Portage::Cli::BrowserProfile::Cdp).not_to have_received(:new_tab)
    end
  end

  describe "browser import, end to end against a fixture profile" do
    include BrowserImportFixtures

    before do
      allow($stdin).to receive(:tty?).and_return(false)
      session = instance_double(Portage::Ucp::Client::Session, capabilities: %w[dev.ucp.shopping.catalog])
      allow(Portage::Ucp::Client).to receive(:discover) do |origin, **|
        raise Portage::Ucp::Client::DiscoveryError, "404" unless origin == "https://www.shop.example"

        session
      end
    end

    it "writes approved domains as untrusted index entries that find reaches only as source: index" do
      Dir.mktmpdir do |root|
        chrome_profile(root, visits: [{ url: "https://www.shop.example/products/knife", title: "Kitchen Knives",
                                        visits: 4 },
                                      { url: "https://news.example/story", title: "News", visits: 9 },
                                      { url: "https://mail.google.com/mail/u/0", title: "Inbox" }])

        capture_stdout do
          described_class.run(["browser", "import", "--browser", "chrome", "--profile-root", root, "--yes", "--json"])
        end
      end

      entry = Portage::Cli::Index::Store.new.find("https://www.shop.example")
      expect(entry).to include("sources" => ["history"], "capabilities" => ["catalog"], "handoff_only" => false)
      expect(Portage::Cli::Index::Store.new.all.map { |e| e["origin"] }).to eq(["https://www.shop.example"])
      expect(Portage::Cli::SearchBackends::Index.new.search("kitchen knives from shop")).to eq(["https://www.shop.example"])
    end
  end

  describe "doctor output" do
    let(:findings) do
      finding = Portage::Cli::Doctor::Finding
      [finding.new(check: "install", message: "homebrew (/opt/homebrew/Cellar/portage/0.7.4)", level: "info",
                   details: { method: "homebrew", path: "/opt/homebrew/Cellar/portage/0.7.4",
                              prefix: "/opt/homebrew" }),
       finding.new(check: "runtime", message: "Ruby 4.0.7", level: "info",
                   details: { ruby_version: "4.0.7", ruby_path: "/opt/homebrew/opt/ruby/bin/ruby",
                              portage_cli_version: Portage::Cli::VERSION }),
       finding.new(check: "adapters", message: "shopify 0.5.1", level: "info",
                   details: { adapters: [{ name: "portage-ucp-shopify", installed: true, loadable: true,
                                           version: "0.5.1" }] }),
       finding.new(check: "path", message: "shadowed", level: "warning",
                   details: { first: "/mise/bin/portage", candidates: [] })]
    end

    def run_doctor(argv, result)
      allow(Portage::Cli::Doctor).to receive(:new).and_return(instance_double(Portage::Cli::Doctor, call: result))
      code = nil
      output = capture_stdout { code = described_class.run(argv) }
      [code, output]
    end

    it "includes install method, runtime, adapters and PATH data in --json" do
      code, output = run_doctor(%w[doctor --json], findings)

      parsed = JSON.parse(output)
      expect(code).to eq(1)
      expect(parsed).to be_an(Array)
      by_check = parsed.to_h { |f| [f["check"], f] }
      expect(by_check["install"]).to include("level" => "info",
                                             "details" => include("method" => "homebrew", "prefix" => "/opt/homebrew"))
      expect(by_check["runtime"]["details"]).to include("ruby_version" => "4.0.7",
                                                        "portage_cli_version" => Portage::Cli::VERSION)
      expect(by_check["adapters"]["details"]["adapters"].first).to include("name" => "portage-ucp-shopify",
                                                                           "version" => "0.5.1")
      expect(by_check["path"]).to include("level" => "warning", "details" => include("first" => "/mise/bin/portage"))
    end

    it "exits 0 when every finding is info, printing the report above 'No issues found.'" do
      code, output = run_doctor(%w[doctor], findings.first(3))

      expect(code).to eq(0)
      expect(output).to eq("[install] homebrew (/opt/homebrew/Cellar/portage/0.7.4)\n[runtime] Ruby 4.0.7\n" \
                           "[adapters] shopify 0.5.1\n\nNo issues found.\n")
    end
  end

  describe "doctor seller checks" do
    def doctor_kwargs(argv)
      captured = nil
      allow(Portage::Cli::Doctor).to receive(:new) { |**opts|
        captured = opts
        instance_double(Portage::Cli::Doctor, call: [])
      }
      capture_stdout { described_class.run(argv) }
      captured
    end

    it "skips them in a bare shopper run" do
      expect(doctor_kwargs(%w[doctor])).to include(seller: false)
    end

    it "runs them once --adapter names a seller's adapter" do
      expect(doctor_kwargs(%w[doctor --adapter Portage::Ucp::Adapter])).to include(seller: true)
    end
  end

  describe "configure/setup aliases" do
    %w[configure setup].each do |alias_name|
      it "routes #{alias_name} to the same command as doctor" do
        captured = nil
        allow(Portage::Cli::Doctor).to receive(:new) { |**opts|
          captured = opts
          instance_double(Portage::Cli::Doctor, call: [])
        }

        capture_stdout { described_class.run([alias_name, "--adapter", "Portage::Ucp::Adapter"]) }

        expect(captured).to include(adapter_class: Portage::Ucp::Adapter)
      end
    end
  end

  describe "setup wizard (docs/plans/buy-skill-and-local-browser.md Phase 4)" do
    def doctor_double(nothing_configured:)
      instance_double(Portage::Cli::Doctor, call: [], nothing_configured?: nothing_configured)
    end

    it "`doctor --json` stays exactly today's report even on a TTY with nothing configured" do
      allow($stdin).to receive(:tty?).and_return(true)
      allow(Portage::Cli::Doctor).to receive(:new).and_return(doctor_double(nothing_configured: true))
      expect(Portage::Cli::SetupWizard).not_to receive(:new)

      code = nil
      output = capture_stdout { code = described_class.run(%w[doctor --json]) }

      expect(code).to eq(0)
      expect(JSON.parse(output)).to eq([])
    end

    it "a piped/no-TTY `doctor` stays exactly today's report, even with nothing configured" do
      allow($stdin).to receive(:tty?).and_return(false)
      allow(Portage::Cli::Doctor).to receive(:new).and_return(doctor_double(nothing_configured: true))
      expect(Portage::Cli::SetupWizard).not_to receive(:new)

      described_class.run(%w[doctor])
    end

    it "a bare `doctor` on a TTY stays the report when something's already configured" do
      allow($stdin).to receive(:tty?).and_return(true)
      allow(Portage::Cli::Doctor).to receive(:new).and_return(doctor_double(nothing_configured: false))
      expect(Portage::Cli::SetupWizard).not_to receive(:new)

      capture_stdout { described_class.run(%w[doctor]) }
    end

    it "a bare `doctor` on a TTY offers the wizard when nothing at all is configured" do
      allow($stdin).to receive(:tty?).and_return(true)
      allow(Portage::Cli::Doctor).to receive(:new).and_return(doctor_double(nothing_configured: true))
      wizard = instance_double(Portage::Cli::SetupWizard, call: 0)
      expect(Portage::Cli::SetupWizard).to receive(:new).and_return(wizard)

      expect(described_class.run(%w[doctor])).to eq(0)
    end

    it "`portage setup` on a TTY always offers the wizard, whatever's already configured" do
      allow($stdin).to receive(:tty?).and_return(true)
      allow(Portage::Cli::Doctor).to receive(:new).and_return(doctor_double(nothing_configured: false))
      wizard = instance_double(Portage::Cli::SetupWizard, call: 0)
      expect(Portage::Cli::SetupWizard).to receive(:new).and_return(wizard)

      expect(described_class.run(%w[setup])).to eq(0)
    end

    it "`portage setup --json` stays today's doctor report, not the wizard" do
      allow($stdin).to receive(:tty?).and_return(true)
      allow(Portage::Cli::Doctor).to receive(:new).and_return(doctor_double(nothing_configured: true))
      expect(Portage::Cli::SetupWizard).not_to receive(:new)

      capture_stdout { described_class.run(%w[setup --json]) }
    end

    it "`portage setup` with no TTY on stdin stays today's doctor report" do
      allow($stdin).to receive(:tty?).and_return(false)
      allow(Portage::Cli::Doctor).to receive(:new).and_return(doctor_double(nothing_configured: true))
      expect(Portage::Cli::SetupWizard).not_to receive(:new)

      capture_stdout { described_class.run(%w[setup]) }
    end
  end

  describe "human pick and approve (docs/plans/human-pick-and-approve.md Phase 2)" do
    let(:quotes) { Portage::Cli::Quotes.new }
    let(:dry_run) do
      report.merge(outcome: "dry_run", checkout_id: "chk_1", checkout_status: "ready_for_complete", currency: "USD",
                   totals: [{ "type" => "total", "amount" => 2400 }],
                   items: [{ id: "v1", title: "Cold Brew", quantity: 1 }],
                   requested: [{ item_id: "v1", title: "Cold Brew", quantity: 1 }])
    end
    let(:purchased) { dry_run.merge(outcome: "purchased") }
    let(:offers) do
      [{ offer_ref: "of_aaaaaa", store: "https://shop.example", source: "brave", checkout: true, product_id: "p1",
         title: "Cold Brew", amount: 2400, currency: "USD", url: "https://shop.example/products/cold" },
       { offer_ref: "of_bbbbbb", store: "https://other.example", source: "brave", checkout: false, product_id: "p2",
         title: "Cold Brew Can", amount: nil, currency: nil, url: "https://evil.example/cold" }]
    end
    let(:found) { { query: "cold", candidates: [], stores: [], offers: offers, message: "Found 2 offer(s)." } }

    # A real History under this example's tmpdir, instead of the file-wide
    # instance_double, so a search saved by one command is read by the next.
    around { |example| Dir.mktmpdir { |dir| @history_path = File.join(dir, "history.json") and example.run } }

    before do
      allow(Portage::Cli::History).to receive(:new).and_wrap_original do |original, **|
        original.call(path: @history_path)
      end
      allow(RbConfig::CONFIG).to receive(:[]).and_call_original
      allow(RbConfig::CONFIG).to receive(:[]).with("host_os").and_return("darwin23")
    end

    def json_of(status: nil)
      result = nil
      out = capture_stdout { result = yield }
      expect(result).to eq(status) if status
      JSON.parse(out, symbolize_names: true)
    end

    def stub_buys(*reports)
      calls = []
      queue = reports.dup
      allow(Portage::Cli::Buy).to receive(:new) { |**opts|
        calls << opts
        instance_double(Portage::Cli::Buy, call: queue.shift || reports.last)
      }
      calls
    end

    def search!
      allow(Portage::Cli::Find).to receive(:new).and_return(instance_double(Portage::Cli::Find, call: found))
      json_of { described_class.run(%w[find --query cold --json]) }
    end

    def saved_quote(**fields)
      quotes.create(store: "https://shop.example", product_id: "p1", item_id: "v1", qty: 2, total: 2400,
                    currency: "USD", query: "cold", title: "Cold Brew",
                    url: "https://shop.example/products/cold", **fields)
    end

    def at_terminal(*answers)
      FakeTerminal.new(*answers).tap do |terminal|
        allow(Portage::Cli::HumanPrompt).to receive(:open_terminal).and_return(terminal)
      end
    end

    describe "find and compare save a search_id" do
      it "reports the saved search's id with find's offers" do
        out = search!

        expect(out[:search_id]).to match(/\Ase_[0-9a-f]{8}\z/)
        expect(Portage::Cli::History.new.search(out[:search_id])["offers"].map { |o| o["offer_ref"] })
          .to eq(%w[of_aaaaaa of_bbbbbb])
      end

      it "saves compare's offers with their refs, searched by the compared product's title" do
        compared = { query: "Cold Brew", candidates: [], stores: [], offers: [offers.last.merge(match: :likely)],
                     message: "Found 1 offer(s)." }
        allow(Portage::Cli::Compare).to receive(:new).and_return(instance_double(Portage::Cli::Compare,
                                                                                 call: compared))

        out = json_of { described_class.run(%w[compare https://shop.example --product-id p1 --json]) }

        expect(out[:search_id]).to match(/\Ase_/)
        expect(Portage::Cli::History.new.offer("of_bbbbbb")).to include("store" => "https://other.example",
                                                                        "query" => "Cold Brew")
      end
    end

    describe "portage pick" do
      it "hands the agent render-ready choices, each with its url, plus the compare choice" do
        search_id = search![:search_id]

        out = json_of(status: 0) { described_class.run(%w[pick --json]) }

        expect(out).to include(outcome: "needs_pick", search_id: search_id, query: "cold")
        expect(out[:choices].map { |c| c[:ref] }).to eq(%w[of_aaaaaa of_bbbbbb compare])
        expect(out[:choices].first).to include(label: "https://shop.example — Cold Brew — 24.00 USD",
                                               url: "https://shop.example/products/cold", product_id: "p1")
        expect(out[:choices].last).to include(label: "Compare an offer across stores", url: nil)
        expect(out[:message]).to include("--choose REF")
      end

      it "records a relayed --choose as picked by agent_relayed" do
        search_id = search![:search_id]

        argv = ["pick", "--search", search_id, "--choose", "of_bbbbbb", "--json"]
        out = json_of(status: 0) { described_class.run(argv) }

        expect(out).to include(outcome: "picked", offer_ref: "of_bbbbbb", store: "https://other.example",
                               product_id: "p2", by: "agent_relayed")
      end

      it "refuses a --choose that isn't one of the search's offers" do
        search!

        out = json_of(status: 1) { described_class.run(%w[pick --choose of_zzzzzz --json]) }

        expect(out[:outcome]).to eq("offer_not_found")
      end

      it "reports search_not_found before any search was saved" do
        out = json_of(status: 1) { described_class.run(%w[pick --json]) }

        expect(out[:outcome]).to eq("search_not_found")
      end

      it "fails cleanly with no_terminal when --via tty has no controlling terminal" do
        search!

        out = json_of(status: 1) { described_class.run(%w[pick --via tty --json]) }

        expect(out[:outcome]).to eq("no_terminal")
        expect(out[:message]).to include("/dev/tty")
      end

      it "asks the person at the terminal and records their pick as by: person" do
        search!
        terminal = at_terminal("2")

        text = capture_stdout { expect(described_class.run(%w[pick])).to eq(0) }

        expect(terminal.written).to include("1. https://shop.example — Cold Brew — 24.00 USD",
                                            "3. Compare an offer across stores")
        expect(text).to include("[picked]", "portage buy --offer of_bbbbbb --dry-run")
      end

      it "reports cancelled on a blank answer" do
        search!
        at_terminal("")

        out = json_of(status: 1) { described_class.run(%w[pick --via tty --json]) }

        expect(out[:outcome]).to eq("cancelled")
      end

      it "opens the product page on `v N` and asks again — viewing is never the answer" do
        search!
        terminal = at_terminal("v 1", "1")
        allow_any_instance_of(Portage::Cli::ProductPage).to receive(:system).and_return(true)

        out = json_of { described_class.run(%w[pick --via tty --json]) }

        expect(terminal.written).to include("Opened https://shop.example/products/cold.")
        expect(out).to include(outcome: "picked", offer_ref: "of_aaaaaa", by: "person")
      end

      it "runs compare on the offer named after the compare choice, then picks from its results" do
        search!
        at_terminal("3", "1", "2")
        compared = { query: "Cold Brew", offers: [{ offer_ref: "of_cccccc", store: "https://third.example",
                                                    product_id: "p9", title: "Cold Brew", amount: 2000,
                                                    currency: "USD", checkout: true, url: nil }],
                     message: "Found 1 offer(s) for \"Cold Brew\"." }
        allow(Portage::Cli::Compare).to receive(:new).and_return(instance_double(Portage::Cli::Compare,
                                                                                 call: compared))

        out = json_of { described_class.run(%w[pick --via tty --json]) }

        expect(Portage::Cli::Compare).to have_received(:new)
          .with(origin_url: "https://shop.example", origin_product_id: "p1")
        expect(out).to include(outcome: "picked", offer_ref: "of_cccccc", by: "person")
        expect(Portage::Cli::History.new.offer("of_cccccc")).to include("query" => "Cold Brew")
      end

      it "compares from --compare REF for the agent, the compared offer first" do
        search!
        compared = { query: "Cold Brew", offers: [offers.last], message: "Found 1 offer(s)." }
        allow(Portage::Cli::Compare).to receive(:new).and_return(instance_double(Portage::Cli::Compare,
                                                                                 call: compared))

        out = json_of(status: 0) { described_class.run(%w[pick --compare of_aaaaaa --json]) }

        expect(out[:outcome]).to eq("needs_pick")
        expect(out[:choices].map { |c| c[:ref] }).to eq(%w[of_aaaaaa of_bbbbbb compare])
        expect(Portage::Cli::History.new.offer("of_aaaaaa")).to include("query" => "cold")
      end

      it "--view opens the offer's page and does nothing else" do
        search!
        opened = []
        allow_any_instance_of(Portage::Cli::ProductPage).to receive(:system) { |_page, *args| opened << args }

        out = json_of(status: 0) { described_class.run(%w[pick --view of_aaaaaa --json]) }

        expect(out).to include(outcome: "viewed", offer_ref: "of_aaaaaa", opened: true)
        expect(opened).to eq([["open", "https://shop.example/products/cold"]])
      end

      it "--view refuses a url that isn't on the offer's store host (view_refused)" do
        search!
        opened = []
        allow_any_instance_of(Portage::Cli::ProductPage).to receive(:system) { |_page, *args| opened << args }

        out = json_of(status: 1) { described_class.run(%w[pick --view of_bbbbbb --json]) }

        expect(out[:outcome]).to eq("view_refused")
        expect(out[:message]).to include("evil.example")
        expect(opened).to be_empty
      end

      it "refuses an unknown --via" do
        out = json_of(status: 1) { described_class.run(%w[pick --via dialog --json]) }

        expect(out[:outcome]).to eq("invalid_option")
      end
    end

    describe "portage approve" do
      it "hands the agent a needs_approval summary with the product page" do
        quote = saved_quote

        out = json_of(status: 0) { described_class.run(["approve", quote["quote_id"], "--json"]) }

        expect(out).to include(outcome: "needs_approval", quote_id: quote["quote_id"])
        expect(out[:summary]).to include(title: "Cold Brew", store: "https://shop.example", qty: 2, total: 2400,
                                         total_display: "24.00 USD", url: "https://shop.example/products/cold")
        expect(out[:message]).to include("--relayed-yes", "portage buy --quote #{quote['quote_id']} --yes")
      end

      it "falls back to the offer's title and url for a quote saved without them" do
        search!
        quote = quotes.create(store: "https://shop.example", product_id: "p1", item_id: "v1", qty: 1, total: 2400,
                              currency: "USD", offer_ref: "of_aaaaaa")

        out = json_of { described_class.run(["approve", quote["quote_id"], "--json"]) }

        expect(out[:summary]).to include(title: "Cold Brew", url: "https://shop.example/products/cold")
      end

      it "records a relayed yes as approved_by agent_relayed" do
        quote = saved_quote

        out = json_of(status: 0) { described_class.run(["approve", quote["quote_id"], "--relayed-yes", "--json"]) }

        expect(out).to include(outcome: "approved", approved_by: "agent_relayed")
        expect(quotes.find(quote["quote_id"])).to include("approved" => true, "approved_by" => "agent_relayed")
      end

      it "records a yes typed at the terminal as approved_by person, after an optional `v`" do
        quote = saved_quote
        terminal = at_terminal("v", "y")

        text = capture_stdout { expect(described_class.run(["approve", quote["quote_id"]])).to eq(0) }

        expect(terminal.written).to include("2 × Cold Brew from https://shop.example for 24.00 USD",
                                            "Opened https://shop.example/products/cold.")
        expect(text).to include("[approved]")
        expect(quotes.find(quote["quote_id"])).to include("approved_by" => "person", "approved_at" => Integer)
      end

      it "reports cancelled and approves nothing on a no" do
        quote = saved_quote
        at_terminal("n")

        out = json_of(status: 1) { described_class.run(["approve", quote["quote_id"], "--via", "tty", "--json"]) }

        expect(out[:outcome]).to eq("cancelled")
        expect(quotes.find(quote["quote_id"])).to include("approved" => false)
      end

      it "reuses quote_not_found and quote_used" do
        used = saved_quote
        quotes.consume(used["quote_id"])

        missing = json_of(status: 1) { described_class.run(%w[approve qt_000000000000 --json]) }
        spent = json_of(status: 1) { described_class.run(["approve", used["quote_id"], "--relayed-yes", "--json"]) }

        expect([missing[:outcome], spent[:outcome]]).to eq(%w[quote_not_found quote_used])
        expect(quotes.find(used["quote_id"])).not_to have_key("approved_by")
      end

      it "--view opens the page without approving; an off-host url is view_refused" do
        quote = saved_quote
        bad = saved_quote(url: "javascript:alert(1)")

        viewed = json_of(status: 0) { described_class.run(["approve", quote["quote_id"], "--view", "--json"]) }
        refused = json_of(status: 1) { described_class.run(["approve", bad["quote_id"], "--view", "--json"]) }

        expect(viewed).to include(outcome: "viewed", quote_id: quote["quote_id"])
        expect(refused[:outcome]).to eq("view_refused")
        expect(quotes.find(quote["quote_id"])).to include("approved" => false)
      end

      it "needs a QUOTE_ID" do
        expect { expect(described_class.run(%w[approve])).to eq(1) }.to output(/QUOTE_ID/).to_stderr
      end
    end

    describe "the --require-approval gate on buy --yes" do
      it "under the default (any), runs a --yes with no quote as a dry run and returns needs_approval" do
        calls = stub_buys(dry_run)

        out = json_of(status: 0) { described_class.run(%w[buy shop.example --query cold --yes --json]) }

        expect(calls.length).to eq(1)
        expect(calls.first).to include(yes: false, dry_run: true)
        expect(out).to include(outcome: "needs_approval", checkout_id: "chk_1")
        expect(out[:quote_id]).to match(/\Aqt_/)
        expect(out[:summary]).to include(quote_id: out[:quote_id], title: "Cold Brew", total_display: "24.00 USD")
        expect(out[:message]).to include("Nothing was bought", "portage approve #{out[:quote_id]}",
                                         "portage buy --quote #{out[:quote_id]} --yes")
        expect(quotes.find(out[:quote_id])).to include("approved" => false, "title" => "Cold Brew")
      end

      it "says the same in plain output" do
        stub_buys(dry_run)

        text = capture_stdout { described_class.run(%w[buy shop.example --query cold --yes]) }

        expect(text).to include("[needs_approval]", "approve: 1 × Cold Brew from https://shop.example for 24.00 USD")
      end

      it "reports a gated run that never reached a priced checkout as it is" do
        stub_buys(report.merge(outcome: "no_match"))

        out = json_of { described_class.run(%w[buy shop.example --query cold --yes --json]) }

        expect(out[:outcome]).to eq("no_match")
      end

      it "gates buy --offer REF --yes too, and the quote keeps the offer's ref and page" do
        search!
        stub_buys(dry_run)

        out = json_of { described_class.run(%w[buy --offer of_aaaaaa --yes --json]) }

        expect(out[:outcome]).to eq("needs_approval")
        expect(quotes.find(out[:quote_id])).to include("offer_ref" => "of_aaaaaa",
                                                       "url" => "https://shop.example/products/cold")
      end

      it "gates buy --query's terminal pick too (a pick is never asked for under --json)" do
        allow(Portage::Cli::Find).to receive(:new).and_return(instance_double(Portage::Cli::Find, call: found))
        at_terminal("1")
        calls = stub_buys(dry_run)

        text = capture_stdout { described_class.run(%w[buy --query cold --yes]) }

        expect(text).to include("[needs_approval]")
        expect(calls.first).to include(url: "https://shop.example", product_id: "p1", dry_run: true, yes: false)
      end

      it "never gates a --dry-run" do
        calls = stub_buys(dry_run)

        out = json_of { described_class.run(%w[buy shop.example --query cold --yes --dry-run --json]) }

        expect(out[:outcome]).to eq("dry_run")
        expect(calls.first).to include(yes: true, dry_run: true)
      end

      it "refuses an unapproved --quote with needs_approval and that quote's id, without running Buy" do
        quote = saved_quote
        calls = stub_buys(purchased)

        out = json_of(status: 0) { described_class.run(["buy", "--quote", quote["quote_id"], "--yes", "--json"]) }

        expect(out).to include(outcome: "needs_approval", quote_id: quote["quote_id"], checkout: false)
        expect(calls).to be_empty
        expect(quotes.find(quote["quote_id"])).not_to have_key("used_at")
      end

      it "buys an approved --quote under any, relayed or not" do
        quote = saved_quote
        quotes.approve(quote["quote_id"], by: "agent_relayed")
        calls = stub_buys(purchased)

        out = json_of { described_class.run(["buy", "--quote", quote["quote_id"], "--yes", "--json"]) }

        expect(out[:outcome]).to eq("purchased")
        expect(calls.first).to include(yes: true, quote_total: 2400)
      end

      it "under person, refuses a relayed approval and buys only the person's own" do
        require_approval("person")
        relayed = saved_quote
        quotes.approve(relayed["quote_id"], by: "agent_relayed")
        own = saved_quote
        quotes.approve(own["quote_id"], by: "person")
        calls = stub_buys(purchased)

        refused = json_of { described_class.run(["buy", "--quote", relayed["quote_id"], "--yes", "--json"]) }
        bought = json_of { described_class.run(["buy", "--quote", own["quote_id"], "--yes", "--json"]) }

        expect(refused).to include(outcome: "needs_approval", quote_id: relayed["quote_id"])
        expect(refused[:message]).to include("approved by agent_relayed", "--via tty")
        expect(bought[:outcome]).to eq("purchased")
        expect(calls.length).to eq(1)
      end

      it "under person, gates a --yes with no quote the same way" do
        require_approval("person")
        calls = stub_buys(dry_run)

        out = json_of { described_class.run(%w[buy shop.example --query cold --yes --json]) }

        expect(out[:outcome]).to eq("needs_approval")
        expect(calls.first).to include(dry_run: true, yes: false)
      end

      it "under off, --yes alone buys as before" do
        require_approval("off")
        calls = stub_buys(purchased)

        out = json_of { described_class.run(%w[buy shop.example --query cold --yes --json]) }

        expect(out[:outcome]).to eq("purchased")
        expect(calls.first).to include(yes: true, dry_run: false)
      end
    end
  end

  describe "policy --require-approval (docs/plans/human-pick-and-approve.md Phase 2)" do
    def persisted = JSON.parse(File.read(@policy_path))

    def level_after(*args)
      capture_stdout { @status = described_class.run(["policy", "set", *args]) }
      Portage::Cli::ApprovalPolicy.level
    end

    it "shows the default, marked as such, in text and JSON" do
      text = capture_stdout { described_class.run(%w[policy show]) }
      json = JSON.parse(capture_stdout { described_class.run(%w[policy show --json]) })

      expect(text).to include("no policy configured", "require_approval: any (default)")
      expect(json).to include("require_approval" => "any")
    end

    it "raises the level without asking" do
      expect(level_after("--require-approval", "person")).to eq("person")
      expect(@status).to eq(0)
      expect(persisted).to include("require_approval" => "person")
    end

    it "refuses to lower it with no terminal, and changes nothing else in the same call" do
      require_approval("person")

      expect { expect(level_after("--require-approval", "off", "--allow", "shop.example")).to eq("person") }
        .to output(/needs a yes typed at a terminal/).to_stderr
      expect(@status).to eq(1)
      expect(persisted).not_to have_key("merchant_allowlist")
    end

    it "lowers it after a yes typed at the terminal" do
      require_approval("person")
      terminal = FakeTerminal.new("y")
      allow(Portage::Cli::HumanPrompt).to receive(:open_terminal).and_return(terminal)

      expect(level_after("--require-approval", "any")).to eq("any")
      expect(terminal.written).to include("Lower require_approval from person to any?")
    end

    it "keeps the level on a no" do
      allow(Portage::Cli::HumanPrompt).to receive(:open_terminal).and_return(FakeTerminal.new("n"))

      expect { expect(level_after("--require-approval", "off")).to eq("any") }.to output(/left at any/).to_stderr
      expect(@status).to eq(1)
    end

    it "refuses an unknown level" do
      expect { expect(described_class.run(%w[policy set --require-approval sometimes])).to eq(1) }
        .to output(/invalid argument/).to_stderr
    end
  end

  def capture_stdout
    old = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = old
  end
end

RSpec.describe Portage::Cli, ".run check" do
  let(:report) do
    { url: "https://shop.example/", native_ucp: nil, platform: "WooCommerce",
      recommended_gem: "portage-ucp-woocommerce", handoff_only: false,
      adapter: { gem: "portage-ucp-woocommerce", installed: true, missing_env: [] },
      webmcp: { status: "skipped", tools: [], reason: "nope" }, verdict: "handoff", next_step: "Set things." }
  end

  def stub_check(overrides = {})
    allow(Portage::Cli::Check).to receive(:new).and_return(instance_double(Portage::Cli::Check,
                                                                           call: report.merge(overrides)))
  end

  it "prints usage to stderr and exits 1 without a url" do
    expect { expect(described_class.run(["check"])).to eq(1) }.to output(/usage: portage buy/).to_stderr
  end

  it "prints usage and exits 1 for a bad url" do
    expect { expect(described_class.run(["check", "http://"])).to eq(1) }.to output(/usage/).to_stderr
  end

  it "prints a few human lines and exits 1 for a hand-off verdict" do
    stub_check

    expect { expect(described_class.run(["check", "shop.example"])).to eq(1) }
      .to output(%r{shop.example/: handoff\n  platform: WooCommerce\n  webmcp: skipped.*\n  next: Set things}).to_stdout
    expect(Portage::Cli::Check).to have_received(:new).with("shop.example")
  end

  it "exits 0 for automated and webmcp verdicts" do
    %w[automated webmcp].each do |verdict|
      stub_check(verdict: verdict)
      expect { expect(described_class.run(["check", "shop.example"])).to eq(0) }.to output.to_stdout
    end
  end

  it "exits 1 for unsupported" do
    stub_check(verdict: "unsupported")

    expect { expect(described_class.run(["check", "shop.example"])).to eq(1) }.to output.to_stdout
  end

  it "adds an ask line when the store advertises dev.ucp.common.ask, leaving the verdict alone" do
    manifest = { "ucp" => { "capabilities" => { "dev.ucp.common.ask" => [{ "version" => "2026-08-25" }] } } }
    stub_check(native_ucp: manifest, verdict: "browse_only")

    expect { expect(described_class.run(["check", "shop.example"])).to eq(1) }
      .to output(%r{shop.example/: browse_only\n.*\n  ask: available \(portage ask https://shop.example/ "..."\)}m)
      .to_stdout
  end

  it "says nothing about ask when the store doesn't advertise it" do
    stub_check(native_ucp: { "ucp" => { "capabilities" => { "dev.ucp.shopping.cart" => [{}] } } })

    expect { described_class.run(["check", "shop.example"]) }.not_to output(/ask:/).to_stdout
  end

  it "prints pretty JSON with --json" do
    stub_check(verdict: "automated")
    out = StringIO.new
    $stdout = out
    code = described_class.run(["check", "shop.example", "--json"])
    $stdout = STDOUT

    parsed = JSON.parse(out.string)
    expect(code).to eq(0)
    expect(parsed.keys).to include("url", "native_ucp", "platform", "handoff_only", "adapter", "webmcp", "verdict",
                                   "next_step")
    expect(out.string).to include("\n  \"verdict\": \"automated\"")
  end

  it "accepts the shared proxy flags" do
    stub_check
    allow(Portage::Ucp::Support::ProxyConfig).to receive(:current=)

    expect { described_class.run(["check", "shop.example", "--proxy", "http://proxy.example:8080"]) }
      .to output.to_stdout
    expect(Portage::Ucp::Support::ProxyConfig).to have_received(:current=)
  end
end
