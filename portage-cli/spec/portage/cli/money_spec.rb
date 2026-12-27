require "spec_helper"

RSpec.describe Portage::Cli::Money do
  describe ".format_amount" do
    it "prints as many decimals as the currency has" do
      expect(described_class.format_amount(5000, "JPY")).to eq("5000 JPY")
      expect(described_class.format_amount(1250, "KWD")).to eq("1.250 KWD")
      expect(described_class.format_amount(1250, "USD")).to eq("12.50 USD")
    end

    it "prints two for a missing currency" do
      expect(described_class.format_amount(1250, nil)).to eq("12.50")
    end
  end

  describe ".over_max?" do
    it "reads the maximum in the price's own currency" do
      at = { "JPY" => 5000, "KWD" => 5_000_000, "USD" => 500_000, nil => 500_000 }

      expect(at.map { |currency, amount| described_class.over_max?(amount, currency, 5000.0) }).to all(be(false))
      expect(at.map { |currency, amount| described_class.over_max?(amount + 1, currency, 5000.0) }).to all(be(true))
    end

    it "has no float drift at a price's own cents" do
      expect(described_class.over_max?(1999, "USD", 19.99)).to be(false)
    end

    it "never drops an unpriced offer, or anything without a maximum" do
      expect(described_class.over_max?(nil, "USD", 1.0)).to be(false)
      expect(described_class.over_max?(1, "USD", nil)).to be(false)
    end
  end
end
