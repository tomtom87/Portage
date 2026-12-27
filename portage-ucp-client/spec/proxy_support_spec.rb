# frozen_string_literal: true

require "spec_helper"
require_relative "../../portage-ucp/spec/support/local_proxy"
require "base64"

# Phase 0 of docs/plans/proxy-support.md. portage-ucp-client is the one gem
# in the plan's nine-call-site list that isn't a raw `Net::HTTP.start` --
# its wire transport (Transports::Http) goes through the `mcp` gem's
# MCP::Client::HTTP, which is Faraday-based (`Faraday.new(url)`, no
# `proxy:` option, so `Faraday.ignore_env_proxy` being false by default is
# what makes it read the env proxy at all).
#
# The headline finding: Faraday and Net::HTTP do *not* behave the same.
# Net::HTTP's `:ENV` proxy mode only ever reads `http_proxy`/`HTTP_PROXY`,
# for both http and https targets (see portage-ucp/spec/proxy_support_spec.rb).
# Faraday instead resolves the proxy per the *target's own scheme*
# (`https_proxy` for an https target, `http_proxy` for an http one), with no
# cross-fallback. So this gem's actual UCP/MCP traffic -- unlike every other
# gem's raw Net::HTTP call sites -- genuinely does honor HTTPS_PROXY.
#
# `Client.fetch_manifest` was a bare `Net::HTTP.get_response`, so it kept
# Net::HTTP's http_proxy-only behavior and the two halves of one discovery
# disagreed. It now goes through Support::Connection, like every other
# request, and both halves read https_proxy for an https store.
RSpec.describe "Phase 0 env-proxy support (portage-ucp-client)" do
  around do |example|
    previous = %w[http_proxy https_proxy no_proxy HTTP_PROXY HTTPS_PROXY NO_PROXY].to_h { |k| [k, ENV.fetch(k, nil)] }
    previous.each_key { |k| ENV.delete(k) }
    WebMock.allow_net_connect! # every target here is RFC 2606 .invalid, or is only ever routed to the local proxy
    example.run
  ensure
    WebMock.disable_net_connect!
    previous.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  let(:proxy) { LocalProxy.new }

  after { proxy.stop }

  describe "MCP::Client::HTTP (Faraday transport, used for all real UCP tool calls)" do
    it "resolves a Faraday proxy from https_proxy for an https endpoint" do
      ENV["https_proxy"] = "http://#{proxy.host}:#{proxy.port}"

      transport = MCP::Client::HTTP.allocate # skip #initialize's eager `connect` network call
      transport.instance_variable_set(:@url, "https://shop.example.invalid/mcp")
      transport.instance_variable_set(:@headers, {})

      conn = transport.send(:client)
      expect(conn.proxy).not_to be_nil
      expect(conn.proxy.uri.port).to eq(proxy.port)
    end

    it "does NOT fall back to http_proxy for an https endpoint (no cross-scheme fallback)" do
      ENV["http_proxy"] = "http://#{proxy.host}:#{proxy.port}"

      transport = MCP::Client::HTTP.allocate
      transport.instance_variable_set(:@url, "https://shop.example.invalid/mcp")
      transport.instance_variable_set(:@headers, {})

      expect(transport.send(:client).proxy).to be_nil
    end

    it "actually reaches the local proxy on a real POST, with credentials" do
      ENV["https_proxy"] = "http://bob:s3cr3t@#{proxy.host}:#{proxy.port}"

      transport = MCP::Client::HTTP.allocate
      transport.instance_variable_set(:@url, "https://shop.example.invalid/mcp")
      transport.instance_variable_set(:@headers, {})

      expect { transport.send(:client).post("", { jsonrpc: "2.0" }) }.to raise_error(StandardError)

      rec = proxy.last_request
      expect(rec).not_to be_nil
      expect(rec.request_line).to eq("CONNECT shop.example.invalid:443 HTTP/1.1")
      auth = rec.header("proxy-authorization")
      expect(Base64.decode64(auth.sub(/\ABasic /, ""))).to eq("bob:s3cr3t")
    end
  end

  describe "Transports::Http's proxy: option (Phase 1's 'lighter touch' for this gem)" do
    # docs/plans/proxy-support.md Phase 1: Faraday already reads the env
    # proxy vars itself and accepts a `proxy:` connection option, so this
    # gem's seam is just wiring that option through -- not reimplementing
    # Faraday's own proxy handling (see Transports::Http#initialize).
    it "wires an explicit proxy: option into the Faraday connection regardless of env vars" do
      expect do
        Portage::Ucp::Client::Transports::Http.new(url: "https://shop.example.invalid/mcp",
                                                   proxy: "http://#{proxy.host}:#{proxy.port}")
      end.to raise_error(StandardError) # the *.invalid target can't be reached past the (stub) proxy

      rec = proxy.last_request
      expect(rec).not_to be_nil
      expect(rec.request_line).to eq("CONNECT shop.example.invalid:443 HTTP/1.1")
    end

    it "reaches the local proxy even when no env proxy variable is set at all" do
      expect do
        Portage::Ucp::Client::Transports::Http.new(url: "https://shop.example.invalid/mcp",
                                                   proxy: "http://#{proxy.host}:#{proxy.port}")
      end.to raise_error(StandardError)

      expect(proxy.last_request).not_to be_nil
    end
  end

  describe "Client.discover's manifest GET (the first request to any store)" do
    def discover(**)
      expect { Portage::Ucp::Client.discover("https://shop.example.invalid", **) }
        .to raise_error(Portage::Ucp::Client::DiscoveryError)
      proxy.last_request(timeout: 1)
    end

    let(:proxy_url) { "http://#{proxy.host}:#{proxy.port}" }
    let(:connect) { "CONNECT shop.example.invalid:443 HTTP/1.1" }

    it "goes through https_proxy for an https store" do
      ENV["https_proxy"] = proxy_url

      expect(discover.request_line).to eq(connect)
    end

    it "doesn't use http_proxy for an https store, same as the tool calls after it" do
      ENV["http_proxy"] = proxy_url

      expect(discover).to be_nil
    end

    it "goes through an explicit proxy:, credentials included, over the env's" do
      ENV["https_proxy"] = "http://127.0.0.1:9"

      rec = discover(proxy: "http://bob:s3%40cr3t@#{proxy.host}:#{proxy.port}")

      expect(rec.request_line).to eq(connect)
      expect(Base64.decode64(rec.header("proxy-authorization").sub(/\ABasic /, ""))).to eq("bob:s3@cr3t")
    end

    it "takes proxy: as Faraday's Hash too" do
      rec = discover(proxy: { uri: proxy_url, user: "bob", password: "s3@cr3t" })

      expect(Base64.decode64(rec.header("proxy-authorization").sub(/\ABasic /, ""))).to eq("bob:s3@cr3t")
    end

    it "goes through the process-wide ProxyConfig, which is how portage-cli's --proxy reaches it" do
      config = Portage::Ucp::Support::ProxyConfig.new(routes: { "default" => { url: proxy_url } })
      allow(Portage::Ucp::Support::ProxyConfig).to receive(:current).and_return(config)

      expect(discover.request_line).to eq(connect)
    end
  end

  describe "ProxyConfig.current on the calls after discovery (portage-cli's --proxy)" do
    let(:proxy_url) { "http://#{proxy.host}:#{proxy.port}" }
    let(:rest) { Portage::Ucp::Client::Transports::Rest.new(url: "https://shop.example.invalid/ucp") }
    let(:meta) { { agent_profile: "https://agent.example/p.json" } }

    def configure(routes, **)
      config = Portage::Ucp::Support::ProxyConfig.new(routes: routes, **)
      allow(Portage::Ucp::Support::ProxyConfig).to receive(:current).and_return(config)
    end

    def proxied?(name, **arguments)
      expect { rest.call_tool(name: name, arguments: arguments, meta: meta) }.to raise_error(Faraday::Error)
      !proxy.last_request(timeout: 1).nil?
    end

    def checkout_proxied? = proxied?("get_checkout", checkout_id: "c1")
    def payment_proxied? = proxied?("complete_checkout", checkout_id: "c1", payment_token: "tok")

    it "sends store calls through it" do
      configure({ "default" => { url: proxy_url } })

      expect(checkout_proxied?).to be(true)
    end

    it "sends the MCP transport through it" do
      configure({ "default" => { url: proxy_url } })

      expect { Portage::Ucp::Client::Transports::Http.new(url: "https://shop.example.invalid/mcp") }
        .to raise_error(StandardError)
      expect(proxy.last_request.request_line).to eq("CONNECT shop.example.invalid:443 HTTP/1.1")
    end

    it "keeps a payment off the default and env proxies when its route is direct" do
      ENV["https_proxy"] = proxy_url
      configure({ "default" => { url: proxy_url }, "payment" => :direct })

      expect(payment_proxied?).to be(false)
    end

    it "sends a payment through a proxy named for it" do
      configure({ "payment" => { url: proxy_url } })

      expect(payment_proxied?).to be(true)
    end

    it "goes direct, past the env proxy, for a direct default or a no_proxy host" do
      ENV["https_proxy"] = proxy_url
      configure({ "default" => :direct })
      expect(checkout_proxied?).to be(false)
      configure({}, no_proxy: ["shop.example.invalid"])
      expect(checkout_proxied?).to be(false)
    end

    it "keeps the env proxy when nothing is configured" do
      ENV["https_proxy"] = proxy_url

      expect(checkout_proxied?).to be(true)
    end

    it "refuses a chain instead of quietly going direct" do
      configure({ "default" => [{ url: proxy_url }, { url: proxy_url }] })

      expect { rest.call_tool(name: "get_checkout", arguments: { checkout_id: "c1" }, meta: meta) }
        .to raise_error(Portage::Ucp::Client::UnsupportedProxyError, /--proxy-route store=direct/)
      expect(proxy.last_request(timeout: 1)).to be_nil
      expect { Portage::Ucp::Client::Transports::Http.new(url: "https://shop.example.invalid/mcp") }
        .to raise_error(Portage::Ucp::Client::UnsupportedProxyError)
    end
  end
end
