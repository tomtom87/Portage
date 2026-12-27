require "spec_helper"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "portage/cli"

# Agents often start `portage` from a shell with no UTF-8 locale. Ruby then
# reads files as ASCII, so a saved record with an accent or a dash looked
# corrupt: quotes went missing, and the history was replaced by an empty one.
RSpec.describe "portage without a UTF-8 locale" do # -- runs the real executable
  gem_root = File.expand_path("../../..", __dir__)

  around { |example| Dir.mktmpdir { |home| @home = home and example.run } }

  define_method(:portage) do |*args|
    env = { "HOME" => @home, "PORTAGE_ENV_FILE" => File.join(@home, ".env"), "LANG" => nil, "LC_CTYPE" => nil,
            "LC_ALL" => "C" }
    stdout, stderr, = Open3.capture3(env, RbConfig.ruby, "-I", File.join(gem_root, "lib"),
                                     File.join(gem_root, "exe", "portage"), *args, chdir: @home)
    expect(stderr).to eq("")
    JSON.parse(stdout.force_encoding(Encoding::UTF_8))
  end

  it "finds a saved quote whose title isn't plain ASCII" do
    quote = Portage::Cli::Quotes.new(dir: File.join(@home, ".portage", "quotes"))
                                .create(store: "https://shop.example", product_id: "p1", item_id: "v1", qty: 1,
                                        total: 1000, currency: "USD", title: "Café — Medium")

    expect(portage("approve", quote["quote_id"], "--json"))
      .to include("outcome" => "needs_approval", "summary" => include("title" => "Café — Medium"))
  end

  it "reads a history that isn't plain ASCII" do
    Portage::Cli::History.new(path: File.join(@home, ".portage", "history.json"))
                         .record_search(query: "café beans", offer_count: 1, message: "found")

    expect(portage("history", "--json").to_s).to include("café beans")
  end
end
