require "spec_helper"

RSpec.describe Portage::Cli::Relevance do
  def score(query, title, url: "https://shop.example/products/1", store: "https://shop.example")
    described_class.score(query, title: title, url: url, store: store)
  end

  it "scores an offer by the share of the query its name covers" do
    expect(score("waterproof hiking boots", "Waterproof Hiking Boot")).to eq(1)
    expect(score("waterproof hiking boots", "Outlander Waterproof Boot")).to eq(2/3r)
    expect(score("waterproof hiking boots", "Puma Future 7")).to eq(0)
  end

  it "keeps the short words and numbers a search depends on" do
    expect(score("aa batteries", "Panasonic AA Heavy Duty Batteries")).to eq(1)
    expect(score("aa batteries", "Battery Pack")).to eq(1/2r)
    expect(score("iphone 15 case", "iPhone 14 Case")).to eq(2/3r)
  end

  it "reads the store's host and the page's slug, which say what a brand's title leaves out" do
    expect(score("burton snowboard", "Mystery Snowboard", store: "https://www.burton.com")).to eq(1)
    expect(score("headphones", "Crusher Evo", url: "https://s.example/products/crusher-evo-headphones?v=1")).to eq(1)
  end

  it "halves what the product only goes with" do
    expect(score("espresso machine", "Filter Basket for Espresso Machine",
                 url: "https://s.example/products/basket-for-espresso-machine")).to eq(1/2r)
    expect(score("iphone 15 case", "Silicone Case for iPhone 15")).to eq(1)
    expect(score("case for iphone 15", "Silicone Case for iPhone 15")).to eq(1)
  end

  it "matches other alphabets, and leaves it to price when there is nothing to match" do
    expect(score("кофе", "Кофе в зёрнах")).to eq(1)
    expect(score("the", "Anything")).to eq(1)
    expect(score("???", "Anything")).to eq(1)
  end

  it "survives whatever a store sends" do
    [nil, "", 7, "\xFF\xFE", "for", "for for"].each do |junk|
      expect(described_class.score("mug", title: junk, url: junk, store: junk)).to eq(0)
    end
  end
end
