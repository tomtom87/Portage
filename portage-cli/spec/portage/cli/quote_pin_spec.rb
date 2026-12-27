require "spec_helper"
require "stringio"
require "tmpdir"

# `buy --quote` buys the exact item the dry run priced, or nothing. End to
# end through Cli.run: only the store's session is a double.
RSpec.describe Portage::Cli, "quotes pin the exact item" do
  # Every line_items list the store was sent, in order.
  let(:sent) { [] }
  let(:quotes) { Portage::Cli::Quotes.new }

  around { |example| Dir.mktmpdir { |dir| @history_path = File.join(dir, "history.json") and example.run } }

  before do
    allow(Portage::Cli::History).to receive(:new).and_wrap_original do |original, **|
      original.call(path: @history_path)
    end
  end

  def variant(id, title, available: true)
    { "id" => id, "title" => title, "price" => { "amount" => 500, "currency" => "USD" },
      "availability" => { "available" => available } }
  end

  def product(id, title, *variants)
    { "id" => id, "title" => title, "price_range" => { "min" => { "amount" => 500, "currency" => "USD" } },
      "variants" => variants }
  end

  def line(id, title, price: 500, quantity: 1)
    { "item" => { "id" => id, "title" => title, "price" => price }, "quantity" => quantity }
  end

  # The store, answering a search with `products`. Its checkout echoes the
  # requested line unless `lines` says what it holds instead.
  def store(*products, lines: nil, total: 500)
    session = instance_double(Portage::Ucp::Client::Session, advertises?: true,
                                                             search_catalog: { "products" => products })
    allow(session).to receive(:create_checkout) do |line_items:, **|
      sent << line_items
      { "id" => "chk_1", "status" => "ready_for_complete", "currency" => "USD",
        "line_items" => lines || line_items.map { |li| line(li[:product_id], "Item", quantity: li[:quantity]) },
        "totals" => [{ "type" => "total", "amount" => total }] }
    end
    allow(session).to receive(:complete_checkout)
      .and_return("id" => "chk_1", "status" => "completed", "currency" => "USD",
                  "totals" => [{ "type" => "total", "amount" => total }])
    allow(Portage::Ucp::Client).to receive(:discover).and_return(session)
    session
  end

  def run(*argv, status: nil)
    out = StringIO.new
    old = $stdout
    $stdout = out
    code = described_class.run(argv.flatten)
    expect(code).to eq(status) if status
    out.string
  ensure
    $stdout = old
  end

  def json(*argv, status: nil) = JSON.parse(run(*argv, "--json", status: status), symbolize_names: true)

  def dry_run(*flags) = json("buy", "https://shop.example", "--query", "tee", *flags, "--dry-run", status: 0)

  # Prices it, has the person say yes, and forgets what the dry run sent.
  def approved_quote(*flags)
    dry_run(*flags)[:quote_id].tap do |id|
      json("approve", id, "--relayed-yes", status: 0)
      sent.clear
    end
  end

  def buy(id) = json("buy", "--quote", id, "--yes", "--payment-token", "tok_1")

  def asked_for(id) = [[{ product_id: id, quantity: 1 }]]

  describe "a product id naming a product with sizes" do
    before { store(product("p1", "Tee", variant("M", "Medium"), variant("L", "Large"))) }

    let(:sold_out) { product("p1", "Tee", variant("M", "Medium", available: false), variant("L", "Large")) }

    it "saves the size it priced, keeping the product id the caller passed" do
      report = dry_run("--product-id", "p1")

      expect(report[:requested]).to eq([{ item_id: "M", title: "Tee — Medium", quantity: 1 }])
      expect(quotes.find(report[:quote_id])).to include("product_id" => "p1", "item_id" => "M")
    end

    it "asks for the quoted size after it sells out, never another one" do
      id = approved_quote("--product-id", "p1")
      store(sold_out)

      buy(id)

      expect(sent).to eq(asked_for("M"))
    end

    it "stops with checkout_mismatch, unpaid, when the store drops the sold-out size" do
      id = approved_quote("--product-id", "p1")
      session = store(sold_out, lines: [])

      expect(buy(id)[:outcome]).to eq("checkout_mismatch")
      expect(sent).to eq(asked_for("M"))
      expect(session).not_to have_received(:complete_checkout)
    end

    it "still stops with quote_changed when the total is above the quote" do
      id = approved_quote("--product-id", "p1")
      session = store(sold_out, total: 501)

      expect(buy(id)).to include(outcome: "quote_changed", quoted_total: 500, current_total: 501)
      expect(session).not_to have_received(:complete_checkout)
    end
  end

  describe "no product id" do
    let(:tee) { product("a", "Tee", variant("a1", "Medium")) }
    let(:other) { product("b", "Other tee", variant("b1", "Medium")) }

    before { store(tee, other) }

    it "buys the quoted product when the store's search order changes" do
      id = approved_quote
      store(other, tee)

      expect(buy(id)[:outcome]).to eq("purchased")
      expect(sent).to eq(asked_for("a1"))
    end

    it "is no_match, with no checkout created, when the quoted product left the results" do
      id = approved_quote
      store(other)

      expect(buy(id)[:outcome]).to eq("no_match")
      expect(sent).to be_empty
    end
  end

  describe "a product id naming one size" do
    before { store(product("p1", "Tee", variant("M", "Medium"), variant("L", "Large"))) }

    it "buys that size" do
      id = approved_quote("--product-id", "L")

      expect(buy(id)[:outcome]).to eq("purchased")
      expect(sent).to eq(asked_for("L"))
    end

    it "is no_match once that size is gone" do
      id = approved_quote("--product-id", "L")
      store(product("p1", "Tee", variant("M", "Medium")))

      expect(buy(id)[:outcome]).to eq("no_match")
      expect(sent).to be_empty
    end
  end

  it "pins an item id the store sends as a number" do
    store(product(1, "Tee", variant(11, "Medium"), variant(12, "Large")))
    id = approved_quote
    store(product(1, "Tee", variant(12, "Large"), variant(11, "Medium")))

    expect(buy(id)[:outcome]).to eq("purchased")
    expect(sent).to eq(asked_for(11))
  end

  # The quoted id still names the product here, so matching on it alone
  # would pick a size nobody approved.
  describe "an item id that is also the product's id" do
    it "is no_match when a product quoted without sizes has them now" do
      store(product("p1", "Tee"))
      id = approved_quote("--product-id", "p1")
      store(product("p1", "Tee", variant("M", "Medium")))

      expect(buy(id)[:outcome]).to eq("no_match")
      expect(sent).to be_empty
    end

    it "is no_match when the size that shared the product's id is gone" do
      store(product("p1", "Tee", variant("p1", "Medium"), variant("L", "Large")))
      id = approved_quote("--product-id", "p1")
      store(product("p1", "Tee", variant("L", "Large")))

      expect(buy(id)[:outcome]).to eq("no_match")
      expect(sent).to be_empty
    end
  end

  describe "what the person is asked to approve" do
    let(:tee) { product("p1", "Tee", variant("M", "Medium")) }

    it "is named after the requested item, not a free gift the store listed first" do
      store(tee, lines: [line("gift", "Free sticker", price: 0), line("M", "Tee, medium")])
      id = dry_run[:quote_id]

      expect(quotes.find(id)).to include("title" => "Tee, medium")
      expect(json("approve", id)[:summary]).to include(title: "Tee, medium")
    end

    it "is named after the search result when the store's line has no title" do
      store(tee, lines: [line("gift", "Free sticker", price: 0), line("M", nil)])

      expect(quotes.find(dry_run[:quote_id])).to include("title" => "Tee — Medium")
    end
  end

  it "pins the item when the approval gate turns a --yes run into a quote" do
    session = store(product("p1", "Tee", variant("M", "Medium"), variant("L", "Large")))

    report = json("buy", "https://shop.example", "--query", "tee", "--product-id", "p1", "--yes")

    expect(report[:outcome]).to eq("needs_approval")
    expect(quotes.find(report[:quote_id])).to include("item_id" => "M")
    expect(session).not_to have_received(:complete_checkout)
  end

  describe "a quote saved before quotes recorded the item" do
    let(:old_quote) do
      quotes.create(store: "https://shop.example", product_id: "p1", qty: 1, total: 500, currency: "USD",
                    query: "tee", title: "Tee")["quote_id"]
    end
    let(:wording) { "Quote #{old_quote} was saved by an older version that didn't record the exact item" }

    before { store(product("p1", "Tee", variant("M", "Medium"))) }

    def expect_untouched(saved)
      expect(Portage::Ucp::Client).not_to have_received(:discover)
      expect(quotes.find(old_quote)).to eq(saved)
    end

    { "unapproved" => nil, "approved" => "person" }.each do |state, approver|
      [[], ["--yes"], ["--dry-run"]].each do |flags|
        it "is refused by buy --quote #{flags.join} while #{state}, before any store call" do
          quotes.approve(old_quote, by: approver) if approver
          saved = quotes.find(old_quote)

          report = json("buy", "--quote", old_quote, *flags, status: 0)
          text = run("buy", "--quote", old_quote, *flags, status: 0)

          expect(report).to include(outcome: "quote_changed", quote_id: old_quote, quoted_total: 500,
                                    quoted_currency: "USD", browse: false, checkout: false, products: [],
                                    source: "none")
          expect(report[:message]).to start_with(wording)
          expect(text).to include("[quote_changed] #{wording}")
          expect_untouched(saved)
        end
      end

      [[], ["--relayed-yes"], ["--view"]].each do |flags|
        it "is refused by approve #{flags.join} while #{state}, recording nothing" do
          quotes.approve(old_quote, by: approver) if approver
          saved = quotes.find(old_quote)

          report = json("approve", old_quote, *flags, status: 1)
          text = run("approve", old_quote, *flags, status: 1)

          expect(report).to include(outcome: "quote_changed", quote_id: old_quote)
          expect(report[:message]).to start_with(wording)
          expect(text).to include("[quote_changed] #{wording}")
          expect_untouched(saved)
        end
      end
    end

    it "asks nobody at the terminal to approve it" do
      terminal = FakeTerminal.new("y")
      allow(Portage::Cli::HumanPrompt).to receive(:open_terminal).and_return(terminal)

      json("approve", old_quote, "--via", "tty", status: 1)

      expect(terminal.written).to be_empty
      expect(quotes.find(old_quote)).to include("approved" => false)
    end

    it "is still quote_used first once spent" do
      quotes.consume(old_quote)

      expect(json("approve", old_quote, status: 1)[:outcome]).to eq("quote_used")
      expect(json("buy", "--quote", old_quote, "--yes", status: 1)[:outcome]).to eq("quote_used")
    end
  end
end
