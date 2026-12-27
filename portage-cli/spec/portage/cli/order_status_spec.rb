require "spec_helper"

RSpec.describe Portage::Cli::OrderStatus do
  let(:permalink) { "https://shop.example/orders/ord_1" }
  let(:entry) do
    { "order_id" => "ord_1", "store_url" => "https://shop.example", "permalink_url" => permalink }
  end
  let(:order_history) { instance_double(Portage::Cli::OrderHistory, call: [entry]) }
  let(:session) { instance_double(Portage::Ucp::Client::Session) }
  let(:order) do
    { "ucp" => { "version" => "2026-08-25" }, "id" => "ord_1", "label" => "#1001", "checkout_id" => "chk_1",
      "permalink_url" => "https://shop.example/account/orders/1", "currency" => "USD", "totals" => [],
      "line_items" => [{ "id" => "li_1", "item" => { "id" => "p1", "title" => "Kettle" }, "status" => "partial",
                         "quantity" => { "original" => 2, "total" => 2, "fulfilled" => 1 }, "totals" => [] }],
      "fulfillment" => {
        "expectations" => [{ "id" => "e1", "line_items" => [{ "id" => "li_1", "quantity" => 1 }],
                             "method_type" => "shipping", "description" => "Arrives in 5-8 business days",
                             "destination" => { "street_address" => "1 Secret St" } }],
        "events" => [{ "id" => "f1", "occurred_at" => "2026-12-20T10:00:00Z", "type" => "shipped",
                       "line_items" => [{ "id" => "li_1", "quantity" => 1 }], "carrier" => "UPS",
                       "tracking_number" => "1Z9", "tracking_url" => "https://ups.example/1Z9" }]
      },
      "adjustments" => [{ "id" => "a1", "type" => "refund", "status" => "completed", "description" => "Dented",
                          "occurred_at" => "2026-12-21T10:00:00Z",
                          "totals" => [{ "type" => "total", "amount" => -500 }] }] }
  end

  before { allow(Portage::Ucp::Client).to receive(:discover).and_return(session) }

  def status(answer = order, order_id: "ord_1")
    allow(session).to receive(:get_order) { answer.is_a?(Exception) ? raise(answer) : answer }
    described_class.new(order_history: order_history, clock: -> { Time.utc(2026, 12, 27) }).call(order_id)
  end

  it "reports lines, shipments, expectations and adjustments, and leaves the address out" do
    report = status

    expect(report).to eq(
      outcome: "order_status", order_id: "ord_1", store: "https://shop.example", label: "#1001", currency: "USD",
      permalink_url: "https://shop.example/account/orders/1", asked_at: "2026-12-27T00:00:00Z",
      line_items: [{ id: "li_1", title: "Kettle", status: "partial", quantity: 2, fulfilled: 1 }],
      shipments: [{ type: "shipped", occurred_at: "2026-12-20T10:00:00Z", carrier: "UPS", tracking_number: "1Z9",
                    tracking_url: "https://ups.example/1Z9", description: nil,
                    line_items: [{ id: "li_1", quantity: 1 }] }],
      expectations: [{ method_type: "shipping", description: "Arrives in 5-8 business days", fulfillable_on: nil,
                       line_items: [{ id: "li_1", quantity: 1 }] }],
      adjustments: [{ type: "refund", status: "completed", occurred_at: "2026-12-21T10:00:00Z",
                      description: "Dented", amount: -500, line_items: [] }]
    )
    expect(session).to have_received(:get_order)
      .with(order_id: "ord_1", meta: { agent_profile: Portage::Cli::AgentProfileUrl.resolve }).once
  end

  it "passes on http(s) links only, and text with no control characters" do
    event = order["fulfillment"]["events"].first
    links = ["javascript:alert(1)", "file:///etc/passwd", "https://ups.example@evil.example/", "https://", "not a url",
             { "href" => "x" }]
    links.each do |bad|
      event["tracking_url"] = order["permalink_url"] = bad
      report = status

      expect(report[:shipments].first[:tracking_url]).to be_nil, bad.inspect
      expect(report[:permalink_url]).to eq(permalink), bad.inspect
    end
    event["carrier"] = "UPS\e[2J\nordered: free"
    expect(status[:shipments].first[:carrier]).to eq("UPS [2J ordered: free")
  end

  it "survives fields of the wrong type" do
    report = status(order.merge("line_items" => ["x", { "id" => 5, "quantity" => 2, "item" => "x", "status" => [] }],
                                "fulfillment" => { "events" => { "a" => 1 }, "expectations" => [nil] },
                                "adjustments" => [{ "totals" => "x" }, 7], "label" => {}))

    expect(report).to include(outcome: "order_status", label: nil, shipments: [], expectations: [])
    expect(report[:line_items]).to eq([{ id: nil, title: nil, status: nil, quantity: nil, fulfilled: nil }])
    expect(report[:adjustments].first).to include(type: nil, amount: nil, line_items: [])
  end

  it "says so when the reply is no order at all" do
    [[], "ok", {}, { "id" => "ord_1" }].each do |reply|
      expect(status(reply)).to include(outcome: "unreadable_reply", permalink_url: permalink), reply.inspect
    end
  end

  it "is order_not_found, asking nobody, for an order the records don't have" do
    expect(status(order_id: "ord_9")).to include(outcome: "order_not_found", store: nil, asked_at: nil)
    expect(Portage::Ucp::Client).not_to have_received(:discover)
  end

  def server_error(message, *codes)
    payload = { "messages" => codes.map { |code| { "type" => "error", "code" => code, "content" => "No." } } }
    Portage::Ucp::Client::ServerError.new(message, payload: payload)
  end

  def mcp_error(type) = MCP::Client::RequestHandlerError.new("http", {}, error_type: type)

  it "tells apart a store that has no such order, won't say, and can't be reached" do
    {
      nil => "order_not_found",
      server_error("HTTP 404: gone") => "order_not_found",
      server_error("no", "order_not_found") => "order_not_found",
      { "ucp" => { "status" => "error" }, "messages" => [{ "code" => "not_found" }, "x"] } => "order_not_found",
      server_error("HTTP 401: sign in") => "store_refused",
      server_error("no", "unauthorized") => "store_refused",
      { "ucp" => { "status" => "error" }, "messages" => "x" } => "store_refused",
      mcp_error(:unauthorized) => "store_refused",
      MCP::Client::ServerError.new("Unknown tool", code: -32_601) => "store_refused",
      server_error("HTTP 503: busy") => "store_unreachable",
      server_error("HTTP 429: slow down") => "store_unreachable",
      mcp_error(:internal_error) => "store_unreachable",
      Errno::ECONNREFUSED.new => "store_unreachable"
    }.each do |answer, outcome|
      report = status(answer)

      expect(report).to include(outcome: outcome, permalink_url: permalink), answer.inspect
      expect(report[:message]).to include("Look it up at #{permalink}")
    end
  end

  it "is store_unreachable when there is no way back into the store" do
    allow(Portage::Ucp::Client).to receive(:discover).and_raise(Portage::Ucp::Client::DiscoveryError, "404")
    allow(Portage::Cli::AdapterSession).to receive(:call).and_return(nil)

    expect(status).to include(outcome: "store_unreachable", reason: /no automated path/)
  end

  it "falls back to the configured adapter" do
    allow(Portage::Ucp::Client).to receive(:discover).and_raise(Portage::Ucp::Client::DiscoveryError, "404")
    allow(Portage::Cli::AdapterSession).to receive(:call).and_return(session)

    expect(status[:outcome]).to eq("order_status")
  end

  it "never contacts a hand-off-only store" do
    %w[https://www.amazon.co.uk https://www.ebay.com https://www.walmart.com].each do |url|
      entry["store_url"] = url

      expect(status).to include(outcome: "handoff_only", permalink_url: permalink, asked_at: nil), url
    end
    expect(Portage::Ucp::Client).not_to have_received(:discover)
    expect(a_request(:any, /.*/)).not_to have_been_made
  end
end
