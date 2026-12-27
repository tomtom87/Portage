require "spec_helper"

RSpec.describe Portage::Cli::PendingPayment do
  around { |example| Dir.mktmpdir { |dir| @dir = dir and example.run } }

  let(:transaction_log) { Portage::Ucp::Support::TransactionLog.new }
  let(:session) { instance_double(Portage::Ucp::Client::Session) }
  let(:completed) do
    { "id" => "chk_1", "status" => "completed", "currency" => "USD",
      "totals" => [{ "type" => "total", "amount" => 5000 }],
      "order" => { "id" => "ord_1", "permalink_url" => "https://shop.example/orders/ord_1" } }
  end

  before do
    allow(Portage::Ucp::Client).to receive(:discover).and_return(session)
    record("chk_1", "payment_pending")
    charge("k1", "shop.example")
  end

  def history = Portage::Cli::History.new(path: File.join(@dir, "history.json"))

  def record(checkout_id, outcome, url: "https://shop.example")
    history.record_purchase(url: url, query: "q", outcome: outcome, message: "m", checkout_id: checkout_id)
  end

  def charge(key, shop, **)
    transaction_log.reserve(idempotency_key: key, checkout_id: "chk_1", payment_token_ref: nil, shop: shop, **)
    transaction_log.complete(idempotency_key: key, status: "complete", amount: 5000, currency: "USD")
  end

  # `session` is a strict double with only #get_checkout: a payment, or any
  # other call, fails the example.
  def check(answer, checkout_id = "chk_1")
    allow(session).to receive(:get_checkout) { answer.is_a?(Exception) ? raise(answer) : answer }
    described_class.new(history: history).call(checkout_id)
  end

  def counted = transaction_log.completed_since(Time.now - 60, shop: "shop.example").sum { |r| r["amount"] }

  it "records the order once the store confirms it, and lists it" do
    before = transaction_log.find("k1")
    report = check(completed)

    expect(report).to include(outcome: "purchased", order_id: "ord_1", checkout_status: "completed", warnings: [],
                              permalink_url: "https://shop.example/orders/ord_1")
    expect(session).to have_received(:get_checkout).once
    expect(transaction_log.find("k1")).to eq(before)
    orders = Portage::Cli::OrderHistory.new(history: history).call(query: "ord_1")
    expect(orders).to contain_exactly(a_hash_including("order_id" => "ord_1", "outcome" => "purchased",
                                                       "permalink_url" => "https://shop.example/orders/ord_1"))
    expect(check(completed)).to include(outcome: "not_pending")
  end

  it "warns when it came to more than was sent for payment" do
    report = check(completed.merge("totals" => [{ "type" => "total", "amount" => 5200 }]))

    expect(report[:warnings]).to contain_exactly(a_string_including("2.00 USD more"))
  end

  it "stops counting a refused payment against the caps" do
    %w[incomplete ready_for_complete canceled].each_with_index do |status, i|
      record("chk_1", "payment_pending") if i.positive?
      charge("k1", "shop.example")
      report = check({ "id" => "chk_1", "status" => status, "messages" => [{ "content" => "Card\ndeclined." }, 4] })

      expect(report).to include(outcome: "payment_failed", checkout_status: status, message: /Card declined\./), status
      expect(counted).to eq(0), status
      expect(history.purchases.last["outcome"]).to eq("payment_failed")
    end
  end

  it "only releases this store's own agent payment" do
    charge("k2", "other.example")
    charge("k3", "shop.example", settled_by: "shopper")
    check({ "id" => "chk_1", "status" => "canceled" })

    expect(%w[k1 k2 k3].map { |key| transaction_log.find(key)["status"] }).to eq(%w[failed complete complete])
  end

  it "keeps counting it, and changes nothing, while the store gives no final word" do
    saved = history.purchases
    {
      { "id" => "chk_1", "status" => "complete_in_progress" } => "payment_pending",
      { "id" => "chk_1", "status" => "requires_escalation" } => "payment_pending",
      { "id" => "chk_1", "status" => 7 } => "payment_pending",
      { "id" => "chk_2", "status" => "canceled" } => "payment_pending",
      [] => "payment_pending", "x" => "payment_pending",
      nil => "store_refused",
      { "ucp" => { "status" => "error" }, "status" => "canceled" } => "store_refused",
      Portage::Ucp::Client::ServerError.new("HTTP 404: gone") => "store_refused",
      Portage::Ucp::Client::ServerError.new("HTTP 500: oops") => "store_unreachable",
      Errno::ETIMEDOUT.new => "store_unreachable"
    }.each do |answer, outcome|
      expect(check(answer)).to include(outcome: outcome, message: /don't pay again/), answer.inspect
    end
    expect(counted).to eq(5000)
    expect(history.purchases).to eq(saved)
  end

  it "leaves the payment pending when the caps can't be updated" do
    log = instance_double(Portage::Ucp::Support::TransactionLog, each_record: [transaction_log.find("k1")].each)
    allow(log).to receive(:complete).and_raise(Errno::EACCES)
    allow(session).to receive(:get_checkout).and_return({ "status" => "canceled" })
    report = described_class.new(history: history, transaction_log: log).call("chk_1")

    expect(report).to include(outcome: "payment_failed", warnings: [/still counts/])
    expect(history.purchases.last["outcome"]).to eq("payment_pending")
  end

  it "asks nobody about a checkout that isn't waiting on a payment" do
    record("chk_5", "dry_run")

    expect(check(completed, "chk_5")).to include(outcome: "not_pending", message: /dry_run/, asked_at: nil)
    expect(check(completed, "chk_9")).to include(outcome: "checkout_not_found", asked_at: nil)
    expect(Portage::Ucp::Client).not_to have_received(:discover)
  end

  it "never contacts a hand-off-only store" do
    record("chk_6", "payment_pending", url: "https://www.amazon.com")

    expect(check(completed, "chk_6")).to include(outcome: "handoff_only", asked_at: nil)
    expect(Portage::Ucp::Client).not_to have_received(:discover)
  end

  it "keeps entries another run added while the store was being asked" do
    allow(session).to receive(:get_checkout) do
      record("chk_7", "purchased")
      completed
    end
    described_class.new(history: history).call("chk_1")

    expect(history.purchases.map { |p| p.values_at("checkout_id", "outcome") })
      .to eq([%w[chk_1 purchased], %w[chk_7 purchased]])
  end
end
