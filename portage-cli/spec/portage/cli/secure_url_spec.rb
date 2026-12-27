require "spec_helper"

RSpec.describe Portage::Cli::SecureUrl do
  it "makes a store address https, and leaves local servers alone" do
    { "shop.example" => "https://shop.example", "http://shop.example" => "https://shop.example",
      "http://shop.example/a?b=1" => "https://shop.example/a?b=1", "http://8.8.8.8/" => "https://8.8.8.8/",
      "http://localhost:3000" => "http://localhost:3000", "http://127.0.0.1:9292/x" => "http://127.0.0.1:9292/x",
      "http://192.168.1.5" => "http://192.168.1.5", "http://web:3000" => "http://web:3000",
      "http://shop.test" => "http://shop.test" }.each do |given, expected|
      expect(described_class.parse(given).to_s).to eq(expected)
    end
  end
end
