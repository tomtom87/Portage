require "spec_helper"

RSpec.describe Portage::Ucp::Support::Amounts do
  describe ".exponent" do
    it "is ISO 4217's for a currency that doesn't have two decimals" do
      expect(%w[JPY KRW KWD CLF].map { |c| described_class.exponent(c) }).to eq([0, 0, 3, 4])
    end

    it "is 2 for the rest, and for a missing or unknown currency" do
      expect(["USD", "HUF", nil, "", "???"].map { |c| described_class.exponent(c) }).to all(eq(2))
    end

    it "ignores case" do
      expect(described_class.exponent("jpy")).to eq(0)
    end
  end

  describe ".decimal_to_minor" do
    it "scales by the currency's own exponent" do
      expect(described_class.decimal_to_minor("5000", "JPY")).to eq(5000)
      expect(described_class.decimal_to_minor("1.250", "KWD")).to eq(1250)
      expect(described_class.decimal_to_minor("12.50", "USD")).to eq(1250)
    end

    it "scales a decimal string to integer minor units" do
      expect(described_class.decimal_to_minor("12.50")).to eq(1250)
    end

    it "accepts numerics as well as strings" do
      expect(described_class.decimal_to_minor(12.5)).to eq(1250)
    end

    it "truncates sub-minor-unit precision rather than rounding up" do
      expect(described_class.decimal_to_minor("0.999")).to eq(99)
    end

    it "treats an omitted amount as zero" do
      expect(described_class.decimal_to_minor(nil)).to eq(0)
      expect(described_class.decimal_to_minor("")).to eq(0)
    end
  end

  describe ".subunits_to_minor" do
    it "parses an already-minor-unit string without scaling it" do
      expect(described_class.subunits_to_minor("500")).to eq(500)
    end

    it "rescales from the platform's divisor to the currency's own exponent" do
      expect(described_class.subunits_to_minor("500000", "JPY", 100)).to eq(5000)
      expect(described_class.subunits_to_minor("5000", "JPY", 1)).to eq(5000)
      expect(described_class.subunits_to_minor(125, "KWD", 100)).to eq(1250)
      expect(described_class.subunits_to_minor("500", "USD", 100)).to eq(500)
    end

    it "treats an omitted amount as zero" do
      expect(described_class.subunits_to_minor(nil)).to eq(0)
    end
  end

  describe ".money" do
    it "builds a Money in minor units with the given currency" do
      expect(described_class.money("9.99", "USD"))
        .to eq(Portage::Ucp::Money.new(amount_minor: 999, currency: "USD"))
      expect(described_class.money("999", "JPY").amount_minor).to eq(999)
    end
  end
end
