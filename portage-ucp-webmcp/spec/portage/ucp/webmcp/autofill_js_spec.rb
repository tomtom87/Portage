require "spec_helper"

# assets/autofill.js itself, run through the real ScriptEvaluator#autofill
# in a node tab (spec/support/node_browser.js) holding a fake checkout page
# (spec/support/fake_checkout_dom.js). autofill_spec.rb covers the Ruby gate
# with a stubbed bridge; this is the half that stub never exercised, which
# is how an unparseable autofill.js once passed every spec (design-log §51).
RSpec.describe "assets/autofill.js against a checkout page" do
  let(:evaluator) { Portage::Ucp::WebMcp::Bridges::ScriptEvaluator.new(evaluate: ->(js) { browser.evaluate(js) }) }

  before { skip "node isn't on PATH — can't run autofill.js" unless NodeBrowser.available? }
  after { @browser&.close }

  def browser = @browser ||= NodeBrowser.new

  def install(elements, title: "Checkout")
    browser.evaluate(File.read(File.expand_path("../../../support/fake_checkout_dom.js", __dir__), encoding: "UTF-8"))
    browser.evaluate("FakeCheckout.install(#{JSON.generate(title: title, elements: elements)})")
  end

  def snapshot
    JSON.parse(browser.evaluate("JSON.stringify(FakeCheckout.snapshot())"))
  end

  def element(attr, value)
    snapshot.find { |el| el["attrs"][attr] == value }
  end

  def radio(id) = { tag: "input", attrs: { type: "radio", name: "shipping_rate", id: id } }
  def label(id, text) = { tag: "label", attrs: { for: id }, text: text }

  describe "text fields" do
    it "fills by autocomplete, dispatching input and change, and leaves payment/hidden/password alone" do
      install([{ tag: "input", attrs: { autocomplete: "email", type: "email" } },
               { tag: "input", attrs: { autocomplete: "cc-number", name: "card" } },
               { tag: "input", attrs: { type: "hidden", autocomplete: "shipping postal-code", name: "h" } },
               { tag: "input", attrs: { autocomplete: "shipping postal-code", name: "zip" } }])

      result = evaluator.autofill({ "email" => "a@example.com", "shipping postal-code" => "S40 1AA",
                                    "cc-number" => "4242" })

      expect(result).to include("blocked" => nil, "filled" => ["email", "shipping postal-code"],
                                "unmatched" => ["cc-number"])
      expect(element("autocomplete", "email")).to include("value" => "a@example.com",
                                                          "events" => %w[input change])
      expect(element("name", "zip")["value"]).to eq("S40 1AA")
      expect(element("name", "card")).to include("value" => "", "events" => [])
      expect(element("name", "h")).to include("value" => "", "events" => [])
    end

    it "stops as blocked on a challenge page without touching a field" do
      install([{ tag: "input", attrs: { autocomplete: "email" } }], title: "Just a moment...")

      result = evaluator.autofill({ "email" => "a@example.com" })

      expect(result).to include("blocked" => "captcha", "filled" => [], "unmatched" => ["email"])
      expect(element("autocomplete", "email")["events"]).to be_empty
    end
  end

  describe "a <select> reached through a preset's checkout_selectors" do
    let(:country_select) do
      { tag: "select", attrs: { name: "countryCode" },
        options: [{ value: "", text: "Choose" }, { value: "GB", text: "United Kingdom" },
                  { value: "TH", text: "Thailand" }] }
    end
    let(:selectors) { { "shipping country" => "select[name='countryCode']" } }

    it "matches an option by value" do
      install([country_select])

      result = evaluator.autofill({ "shipping country" => "GB" }, selectors: selectors)

      expect(result["filled"]).to eq(["shipping country"])
      expect(element("name", "countryCode")).to include("value" => "GB", "events" => %w[input change])
    end

    it "matches an option by visible text, case-insensitive and trimmed" do
      install([country_select])

      result = evaluator.autofill({ "shipping country" => "  united kingdom " }, selectors: selectors)

      expect(result["filled"]).to eq(["shipping country"])
      expect(element("name", "countryCode")["value"]).to eq("GB")
    end

    it "reports the field unmatched, without throwing or changing it, when no option matches" do
      install([country_select])

      result = evaluator.autofill({ "shipping country" => "Narnia" }, selectors: selectors)

      expect(result).to include("filled" => [], "unmatched" => ["shipping country"])
      expect(element("name", "countryCode")).to include("value" => "", "events" => [])
    end
  end

  describe "cheapest rate" do
    it "picks the cheapest of several rates, in any currency symbol or ISO code" do
      install([label("r1", "Express ฿1,950.00"), radio("r1"),
               label("r2", "Standard ฿450.00"), radio("r2"),
               label("r3", "Next day THB 2,400"), radio("r3")])

      result = evaluator.autofill({})

      expect(result["rate"]).to eq(["Standard ฿450.00"])
      expect(element("id", "r2")).to include("checked" => true, "events" => %w[input change])
      expect(element("id", "r1")["checked"]).to be(false)
    end

    it "reads a code or symbol after the amount, and thousands separators, as the full price" do
      install([label("r1", "Freight 1.950,00 EUR"), radio("r1"),
               label("r2", "Courier 12,50 €"), radio("r2")])

      expect(evaluator.autofill({})["rate"]).to eq(["Courier 12,50 €"])
    end

    # Each label is paired against one whose price only wins if the first is
    # read correctly, so the pick shows what the price was read as.
    def cheapest_of(*labels)
      install(labels.each_with_index.flat_map { |text, i| [label("r#{i}", text), radio("r#{i}")] })
      evaluator.autofill({})["rate"]
    end

    it "reads the price, not a service number before the symbol (Royal Mail Tracked 24/48)" do
      expect(cheapest_of("Royal Mail Tracked 48 £3.50", "Royal Mail Tracked 24 £4.99"))
        .to eq(["Royal Mail Tracked 48 £3.50"])
    end

    it "doesn't read a three-letter carrier name as a currency code (DPD 24 hours £6.00 is 6)" do
      expect(cheapest_of("DPD 24 hours £6.00", "Standard £10.00")).to eq(["DPD 24 hours £6.00"])
    end

    it "skips a carrier name to reach a real ISO code when there's no symbol (DHL 24 THB 150 is 150)" do
      expect(cheapest_of("DHL 24 THB 150", "Economy THB 100")).to eq(["Economy THB 100"])
    end

    it "still reads a symbol after the amount (12,50 € is 12.5)" do
      expect(cheapest_of("Post 13,00 €", "Courier 12,50 €")).to eq(["Courier 12,50 €"])
    end

    it "still reads thousands separators (฿1,950.00 is 1950)" do
      expect(cheapest_of("Express ฿1,950.00", "Standard ฿100.00")).to eq(["Standard ฿100.00"])
    end

    %w[BHD IQD JOD KWD LYD OMR TND].each do |code|
      it "reads three digits after a dot as decimals in #{code}, code first or last" do
        expect(cheapest_of("Express #{code} 2", "Standard #{code} 1.250")).to eq(["Standard #{code} 1.250"])
        expect(cheapest_of("Express 2 #{code}", "Standard 1.250 #{code}")).to eq(["Standard 1.250 #{code}"])
      end
    end

    it "reads a three-decimal amount under one, and one over a thousand, at full value" do
      expect(cheapest_of("Express KWD 1", "Standard KWD 0.500")).to eq(["Standard KWD 0.500"])
      expect(cheapest_of("Express KWD 1", "Standard 0,500 KWD")).to eq(["Standard 0,500 KWD"])
      ["KWD 1,250.500", "1.250,500 KWD", "1250.500 KWD"].each do |freight|
        expect(cheapest_of("Freight #{freight}", "Courier KWD 1251")).to eq(["Freight #{freight}"])
        expect(cheapest_of("Freight #{freight}", "Courier KWD 1250")).to eq(["Courier KWD 1250"])
      end
    end

    it "picks nothing when a three-decimal currency's comma could be either separator and that decides it" do
      expect(cheapest_of("Express KWD 2", "Standard KWD 1,250")).to eq([])
      expect(snapshot.flat_map { |el| el["events"] }).to be_empty
    end

    it "still picks when both readings of the comma agree on the cheapest" do
      expect(cheapest_of("Express TND 12,000", "Standard TND 7,000")).to eq(["Standard TND 7,000"])
      expect(cheapest_of("Express KWD 1,250", "Free collection")).to eq(["Free collection"])
    end

    it "still reads three digits after a separator as thousands in every other currency" do
      ["1.250 EUR", "1.250 €", "EUR 1,250", "JPY 1,250", "JPY 1.250", "¥1,250", "KRW 1,250"].each do |amount|
        unit = amount[/[A-Z]{3}|[€¥]/]
        cheap = unit.length == 3 ? "#{unit} 900" : "#{unit}900"
        expect(cheapest_of("Express #{amount}", "Standard #{cheap}")).to eq(["Standard #{cheap}"])
      end
    end

    it "reads a no-break space between digits as a thousands separator" do
      ["1\u00a0950,00 €", "1\u202f950,00 €", "EUR 1\u00a0950", "1\u00a0250,500 KWD"].each do |amount|
        cheap = amount.include?("KWD") ? "KWD 1250" : "960,00 €"
        expect(cheapest_of("Freight #{amount}", "Courier #{cheap}")).to eq(["Courier #{cheap}"])
      end
    end

    it "still reads a price split from its currency by any run of whitespace" do
      expect(cheapest_of("Express £\n   9.00", "Standard\n  £ \u00a0 4.00")).to eq(["Standard £ 4.00"])
      expect(cheapest_of("Express THB\n   900", "Standard 400 \u00a0 THB")).to eq(["Standard 400 THB"])
    end

    it "still treats a Free rate as the cheapest" do
      install([label("r1", "Standard £4.99"), radio("r1"), label("r2", "Free collection"), radio("r2")])

      expect(evaluator.autofill({})["rate"]).to eq(["Free collection"])
    end

    it "leaves a single rate alone — there's nothing to choose" do
      install([label("r1", "Standard £50.00"), radio("r1")])

      expect(evaluator.autofill({})["rate"]).to eq([])
      expect(element("id", "r1")["events"]).to be_empty
    end
  end
end
