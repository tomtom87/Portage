require "spec_helper"
require "support/fake_adapter"
require "support/product_factory"
require "stringio"

RSpec.describe Portage::Ucp::Mcp::Server do
  let(:adapter) { Portage::Ucp::Support::FakeAdapter.new }
  let(:server) { described_class.build(adapter: adapter) }

  before do
    adapter.seed_product(ProductFactory.build(id: "prod_1", title: "Espresso Capsules", price_minor: 1999))
  end

  it "lists a tool for every advertised capability action" do
    response = server.handle({ jsonrpc: "2.0", id: 1, method: "tools/list" })

    tool_names = response[:result][:tools].map { |t| t[:name] }
    expect(tool_names).to include("search_catalog", "get_product", "get_cart")
  end

  it "attaches a documented description, parameter descriptions, and read-only/destructive annotations" do
    response = server.handle({ jsonrpc: "2.0", id: 1, method: "tools/list" })
    tools = response[:result][:tools].to_h { |t| [t[:name], t] }

    get_product = tools["get_product"]
    expect(get_product[:description]).not_to eq("dev.ucp.shopping.catalog#get_product")
    expect(get_product[:inputSchema][:properties][:product_id][:description]).to be_a(String)
    expect(get_product[:annotations]).to include(readOnlyHint: true, destructiveHint: false)

    expect(tools["cancel_order"][:annotations]).to include(readOnlyHint: false, destructiveHint: true)
  end

  it "round-trips a tools/call through the Dispatcher to the Adapter" do
    response = server.handle({
                               jsonrpc: "2.0", id: 2, method: "tools/call",
                               params: { name: "get_product", arguments: { product_id: "prod_1" } }
                             })

    result = response[:result]
    expect(result[:isError]).to be_falsey
    expect(result[:structuredContent]["product"]["id"]).to eq("prod_1")
    expect(result[:content].first[:text]).to include("prod_1")
  end

  describe "lookup_catalog on an adapter with no batch read of its own" do
    let(:adapter) { Portage::Ucp::ReferenceAdapter.new }

    def lookup(ids)
      server.handle({ jsonrpc: "2.0", id: 7, method: "tools/call",
                      params: { name: "lookup_catalog", arguments: { product_ids: ids } } })
    end

    it "returns the known products in request order" do
      adapter.seed_product(ProductFactory.build(id: "prod_2", title: "Grinder", price_minor: 4999))

      result = lookup(%w[prod_2 nope prod_1])[:result]

      expect(result[:isError]).to be_falsey
      expect(result[:structuredContent]["products"].map { |p| p["id"] }).to eq(%w[prod_2 prod_1])
    end

    it "answers an oversized batch with Invalid params naming the limit" do
      error = lookup((1..21).map(&:to_s))[:error]

      expect(error[:code]).to eq(-32_602)
      expect(error[:message]).to include("at most 20 product ids")
    end
  end

  it "negotiates the MCP 2025-11-25 initialize handshake (newest legacy version)" do
    response = server.handle({
                               jsonrpc: "2.0", id: 4, method: "initialize",
                               params: { protocolVersion: "2025-11-25", capabilities: {},
                                         clientInfo: { name: "test-client", version: "1.0" } }
                             })

    result = response[:result]
    expect(result[:protocolVersion]).to eq("2025-11-25")
    expect(result[:capabilities]).to have_key(:tools)
    expect(result[:serverInfo][:name]).to eq("portage-ucp")
  end

  it "advertises MCP 2026-07-28 via server/discover" do
    response = server.handle({ jsonrpc: "2.0", id: 6, method: "server/discover" })

    expect(response[:result][:supportedVersions]).to include("2026-07-28")
  end

  it "returns an MCP error for an unknown tool" do
    response = server.handle({
                               jsonrpc: "2.0", id: 3, method: "tools/call",
                               params: { name: "not_a_tool", arguments: {} }
                             })

    expect(response[:error]).not_to be_nil
  end

  it "rejects a mutating call by default (§9 — no anonymous mutation)" do
    response = server.handle({
                               jsonrpc: "2.0", id: 5, method: "tools/call",
                               params: { name: "create_cart",
                                         arguments: { line_items: [{ product_id: "prod_1", quantity: 1 }],
                                                      idempotency_key: "k1" } }
                             })

    expect(response[:result][:isError]).to be true
  end

  it "leaves read-only catalog calls open even with no authenticator configured" do
    response = server.handle({
                               jsonrpc: "2.0", id: 6, method: "tools/call",
                               params: { name: "get_product", arguments: { product_id: "prod_1" } }
                             })

    expect(response[:result][:isError]).to be_falsey
  end

  it "requires an authenticated session for list_orders even though it only reads" do
    reference = Portage::Ucp::ReferenceAdapter.new
    list_orders = { jsonrpc: "2.0", id: 8, method: "tools/call",
                    params: { name: "list_orders", arguments: { limit: 5 } } }
    authenticator = Class.new(Portage::Ucp::Authenticator) { def call(_ctx) = :authorized }.new

    tools = described_class.build(adapter: reference).handle({ jsonrpc: "2.0", id: 1, method: "tools/list" })
    tool = tools[:result][:tools].find { |t| t[:name] == "list_orders" }
    expect(tool[:annotations]).to include(readOnlyHint: true)

    expect(described_class.build(adapter: reference).handle(list_orders)[:result][:isError]).to be true
    authed = described_class.build(adapter: reference, authenticator: authenticator).handle(list_orders)
    expect(authed[:result][:isError]).to be_falsey
    expect(authed[:result][:structuredContent]).to eq("orders" => [])
  end

  it "allows a mutating call once a configured authenticator approves it" do
    authenticator = Class.new(Portage::Ucp::Authenticator) { def call(_ctx) = :authorized }.new
    authed_server = described_class.build(adapter: adapter, authenticator: authenticator)

    response = authed_server.handle({
                                      jsonrpc: "2.0", id: 7, method: "tools/call",
                                      params: { name: "create_cart",
                                                arguments: { line_items: [{ product_id: "prod_1", quantity: 1 }],
                                                             idempotency_key: "k2" } }
                                    })

    expect(response[:result][:isError]).to be_falsey
  end

  it "leaves mutating calls unlimited by default (no bundled rate limiter, §9)" do
    authenticator = Class.new(Portage::Ucp::Authenticator) { def call(_ctx) = :authorized }.new
    unlimited_server = described_class.build(adapter: adapter, authenticator: authenticator)

    response = unlimited_server.handle({
                                         jsonrpc: "2.0", id: 9, method: "tools/call",
                                         params: { name: "create_cart",
                                                   arguments: { line_items: [{ product_id: "prod_1", quantity: 1 }],
                                                                idempotency_key: "k3" } }
                                       })

    expect(response[:result][:isError]).to be_falsey
  end

  it "blocks a mutating call once a configured RateLimiter says so (§9)" do
    authenticator = Class.new(Portage::Ucp::Authenticator) { def call(_ctx) = :authorized }.new
    limiter = Class.new(Portage::Ucp::RateLimiter) do
      def check!(_key, _capability) = raise(Portage::Ucp::RateLimitExceededError, "too many requests")
    end.new
    limited_server = described_class.build(adapter: adapter, authenticator: authenticator, rate_limiter: limiter)

    response = limited_server.handle({
                                       jsonrpc: "2.0", id: 10, method: "tools/call",
                                       params: { name: "create_cart",
                                                 arguments: { line_items: [{ product_id: "prod_1", quantity: 1 }],
                                                              idempotency_key: "k4" } }
                                     })

    expect(response[:result][:isError]).to be true
  end

  it "never rate-limits read-only catalog calls" do
    limiter = Class.new(Portage::Ucp::RateLimiter) do
      def check!(_key, _capability) = raise(Portage::Ucp::RateLimitExceededError, "too many requests")
    end.new
    limited_server = described_class.build(adapter: adapter, rate_limiter: limiter)

    response = limited_server.handle({
                                       jsonrpc: "2.0", id: 11, method: "tools/call",
                                       params: { name: "get_product", arguments: { product_id: "prod_1" } }
                                     })

    expect(response[:result][:isError]).to be_falsey
  end

  it "logs a redacted tool_called event through the configured logger (§12)" do
    io = StringIO.new
    logger = Logger.new(io)
    logger.formatter = proc { |_severity, _time, _progname, msg| "#{msg}\n" }
    logged_server = described_class.build(adapter: adapter, logger: logger)

    logged_server.handle({
                           jsonrpc: "2.0", id: 8, method: "tools/call",
                           params: { name: "get_product", arguments: { product_id: "prod_1" } }
                         })

    logged = JSON.parse(io.string.lines.last)
    expect(logged["event"]).to eq("tool_called")
    expect(logged["action"]).to eq("get_product")
  end

  it "generates a correlation id and stamps it on both events when no traceparent is inbound (§23)" do
    io = StringIO.new
    logger = Logger.new(io)
    logger.formatter = proc { |_severity, _time, _progname, msg| "#{msg}\n" }
    logged_server = described_class.build(adapter: adapter, logger: logger)

    logged_server.handle({
                           jsonrpc: "2.0", id: 12, method: "tools/call",
                           params: { name: "get_product", arguments: { product_id: "prod_1" } }
                         })

    received, called = io.string.lines.map { |line| JSON.parse(line) }
    expect(received["correlation_id"]).not_to be_nil
    expect(called["correlation_id"]).to eq(received["correlation_id"])
  end

  it "prefers the inbound W3C traceparent from _meta over generating one (§23)" do
    io = StringIO.new
    logger = Logger.new(io)
    logger.formatter = proc { |_severity, _time, _progname, msg| "#{msg}\n" }
    logged_server = described_class.build(adapter: adapter, logger: logger)

    logged_server.handle({
                           jsonrpc: "2.0", id: 13, method: "tools/call",
                           params: { name: "get_product", arguments: { product_id: "prod_1" },
                                     _meta: { traceparent: "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01" } }
                         })

    received, called = io.string.lines.map { |line| JSON.parse(line) }
    expect(received["correlation_id"]).to eq("00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01")
    expect(called["correlation_id"]).to eq(received["correlation_id"])
  end

  it "never reuses a generated correlation id across requests (no Context-memoization trap, §23)" do
    io = StringIO.new
    logger = Logger.new(io)
    logger.formatter = proc { |_severity, _time, _progname, msg| "#{msg}\n" }
    logged_server = described_class.build(adapter: adapter, logger: logger)

    logged_server.handle({
                           jsonrpc: "2.0", id: 14, method: "tools/call",
                           params: { name: "get_product", arguments: { product_id: "prod_1" } }
                         })
    logged_server.handle({
                           jsonrpc: "2.0", id: 15, method: "tools/call",
                           params: { name: "get_product", arguments: { product_id: "prod_1" } }
                         })

    first_id, = io.string.lines.first(2).map { |line| JSON.parse(line)["correlation_id"] }
    second_id, = io.string.lines.last(2).map { |line| JSON.parse(line)["correlation_id"] }
    expect(first_id).not_to eq(second_id)
  end

  it "falls back to a generated id when the inbound traceparent doesn't match the W3C format" do
    io = StringIO.new
    logger = Logger.new(io)
    logger.formatter = proc { |_severity, _time, _progname, msg| "#{msg}\n" }
    logged_server = described_class.build(adapter: adapter, logger: logger)

    logged_server.handle({
                           jsonrpc: "2.0", id: 16, method: "tools/call",
                           params: { name: "get_product", arguments: { product_id: "prod_1" },
                                     _meta: { traceparent: "not-a-real-traceparent" } }
                         })

    received = JSON.parse(io.string.lines.first)
    expect(received["correlation_id"]).not_to eq("not-a-real-traceparent")
    expect(received["correlation_id"]).to match(/\A[0-9a-f-]{36}\z/)
  end

  it "reads ucp-agent.profile from _meta (string key) and stamps it on both events" do
    io = StringIO.new
    logger = Logger.new(io)
    logger.formatter = proc { |_severity, _time, _progname, msg| "#{msg}\n" }
    logged_server = described_class.build(adapter: adapter, logger: logger)

    logged_server.handle({
                           jsonrpc: "2.0", id: 18, method: "tools/call",
                           params: { name: "get_product", arguments: { product_id: "prod_1" },
                                     _meta: { "ucp-agent.profile" => "agent-123" } }
                         })

    received, called = io.string.lines.map { |line| JSON.parse(line) }
    expect(received["agent_profile"]).to eq("agent-123")
    expect(called["agent_profile"]).to eq("agent-123")
  end

  it "reads ucp-agent.profile from _meta (symbol key) too" do
    io = StringIO.new
    logger = Logger.new(io)
    logger.formatter = proc { |_severity, _time, _progname, msg| "#{msg}\n" }
    logged_server = described_class.build(adapter: adapter, logger: logger)

    logged_server.handle({
                           jsonrpc: "2.0", id: 19, method: "tools/call",
                           params: { name: "get_product", arguments: { product_id: "prod_1" },
                                     _meta: { "ucp-agent.profile": "agent-456" } }
                         })

    received = JSON.parse(io.string.lines.first)
    expect(received["agent_profile"]).to eq("agent-456")
  end

  it "leaves agent_profile nil when absent from _meta" do
    io = StringIO.new
    logger = Logger.new(io)
    logger.formatter = proc { |_severity, _time, _progname, msg| "#{msg}\n" }
    logged_server = described_class.build(adapter: adapter, logger: logger)

    logged_server.handle({
                           jsonrpc: "2.0", id: 20, method: "tools/call",
                           params: { name: "get_product", arguments: { product_id: "prod_1" } }
                         })

    received = JSON.parse(io.string.lines.first)
    expect(received["agent_profile"]).to be_nil
  end

  it "never writes an unauthenticated caller's malformed traceparent into the pre-auth log" do
    io = StringIO.new
    logger = Logger.new(io)
    logger.formatter = proc { |_severity, _time, _progname, msg| "#{msg}\n" }
    logged_server = described_class.build(adapter: adapter, logger: logger)
    attacker_traceparent = "ATTACKER-#{'x' * 200}"

    logged_server.handle({
                           jsonrpc: "2.0", id: 17, method: "tools/call",
                           params: { name: "create_checkout",
                                     arguments: { line_items: [], idempotency_key: "unauth-1" },
                                     _meta: { traceparent: attacker_traceparent } }
                         })

    received = JSON.parse(io.string.lines.first)
    expect(received["event"]).to eq("tool_call_received")
    expect(received["correlation_id"]).not_to eq(attacker_traceparent)
    expect(received["correlation_id"].length).to be < 40
  end
end
