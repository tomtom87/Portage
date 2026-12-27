require "spec_helper"
require "support/product_factory"

RSpec.describe Portage::Ucp::Adapter do
  subject(:adapter) { described_class.new }

  it "raises Portage::Ucp::NotImplementedError for every unoverridden capability method" do
    expect { adapter.search_catalog(query: "x", limit: 1) }.to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.get_product(product_id: "p") }.to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.lookup_catalog(product_ids: %w[p]) }.to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.get_cart(cart_id: "c") }.to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.create_cart(line_items: [], idempotency_key: "k") }
      .to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.update_cart(cart_id: "c", line_items: [], idempotency_key: "k") }
      .to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.cancel_cart(cart_id: "c", idempotency_key: "k") }
      .to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.create_checkout(line_items: [], idempotency_key: "k") }
      .to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.get_checkout(checkout_id: "c") }.to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.update_checkout(checkout_id: "c", line_items: [], idempotency_key: "k") }
      .to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.complete_checkout(checkout_id: "c", payment_token: "t", idempotency_key: "k") }
      .to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.cancel_checkout(checkout_id: "c", idempotency_key: "k") }
      .to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.get_order(order_id: "o") }.to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.cancel_order(order_id: "o", idempotency_key: "k") }
      .to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.request_return(order_id: "o", line_items: [], idempotency_key: "k") }
      .to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.refund_order(order_id: "o", line_items: [], idempotency_key: "k") }
      .to raise_error(Portage::Ucp::NotImplementedError)
    expect { adapter.link_identity(oauth_token: "t") }.to raise_error(Portage::Ucp::NotImplementedError)
  end

  describe "default #lookup_catalog" do
    let(:adapter_class) do
      Class.new(described_class) do
        attr_reader :requested

        def initialize(found = {})
          super()
          @found = found
          @requested = []
        end

        def get_product(product_id:)
          @requested << product_id
          raise Portage::Ucp::UpstreamThrottledError, "slow down" if product_id == "throttled"

          @found[product_id]
        end
      end
    end

    def detail(id, policies: [])
      Portage::Ucp::ProductDetail.new(product: ProductFactory.build(id: id, title: id, price_minor: 100),
                                      policies: policies)
    end

    it "keeps first-seen order, asks once per distinct id and omits unknown ids" do
      adapter = adapter_class.new("a" => detail("a"), "b" => detail("b"))

      result = adapter.lookup_catalog(product_ids: %w[b missing a b])

      expect(result.products.map(&:id)).to eq(%w[b a])
      expect(adapter.requested).to eq(%w[b missing a])
    end

    it "returns a product once when two ids resolve to it" do
      adapter = adapter_class.new("a" => detail("a"), "a-variant" => detail("a"))

      expect(adapter.lookup_catalog(product_ids: %w[a a-variant]).products.map(&:id)).to eq(%w[a])
    end

    it "re-roots each product's policies at that product" do
      policy = { "type" => "dev.ucp.shopping.policy.return", "description" => { "plain" => "30 days" } }
      scoped = policy.merge("applies_to" => ["$.product.variants[0]"])
      adapter = adapter_class.new("a" => detail("a", policies: [policy]), "b" => detail("b", policies: [scoped]))

      result = adapter.lookup_catalog(product_ids: %w[a b])

      expect(result.policies.map { |p| p["applies_to"] }).to eq([["$.products[0]"], ["$.products[1].variants[0]"]])
    end

    it "rejects more than the batch limit of distinct ids before requesting any" do
      adapter = adapter_class.new
      ids = (1..21).map(&:to_s)

      expect { adapter.lookup_catalog(product_ids: ids) }
        .to raise_error(Portage::Ucp::RequestTooLargeError, /at most 20 product ids per call, got 21/)
      expect(adapter.requested).to be_empty
    end

    it "counts the limit after deduplication" do
      adapter = adapter_class.new
      ids = (1..20).map(&:to_s)

      expect { adapter.lookup_catalog(product_ids: ids + ids) }.not_to raise_error
    end

    it "lets an error from get_product propagate" do
      adapter = adapter_class.new("a" => detail("a"))

      expect { adapter.lookup_catalog(product_ids: %w[a throttled]) }
        .to raise_error(Portage::Ucp::UpstreamThrottledError)
    end
  end

  it "does not advertise catalog just because lookup_catalog has a default" do
    expect(Portage::Ucp::Capabilities::CATALOG.advertised_for?(adapter)).to eq(false)
  end

  it "does not support fulfillment by default" do
    expect(adapter.fulfillment_supported?).to eq(false)
  end

  it "has no permalink endpoint by default" do
    expect(adapter.permalink_endpoint).to be_nil
  end

  describe "capability advertisement (override detection)" do
    it "reports a method as NOT overridden on the base Adapter" do
      expect(described_class.instance_method(:search_catalog).owner).to eq(described_class)
    end

    it "reports a method as overridden on a subclass that implements it" do
      subclass = Class.new(described_class) do
        def search_catalog(query:, limit:) = []
      end
      expect(subclass.instance_method(:search_catalog).owner).to eq(subclass)
      expect(described_class.instance_method(:get_product).owner).to eq(described_class)
    end
  end
end
