require "spec_helper"

# Random and hostile input for `portage watch`. Seeded by RSpec's own seed, so
# `rspec --seed N` replays a failure. FUZZ_RUNS=100000 for a long run.
RSpec.describe "portage watch, fuzzed" do
  let(:runs) { Integer(ENV.fetch("FUZZ_RUNS", "300")) }
  let(:rng) { Random.new(RSpec.configuration.seed) }
  let(:dir) { Dir.mktmpdir }
  let(:path) { File.join(dir, "watches.json") }
  let(:odd_text) do
    ["", " ", "\0", "\e[2J\e]0;x\a", "\xFF\xFE", "é" * 600, "a\nb", "-1", "0", "1e999999999", "NaN", "Infinity", "٣",
     "0x10", "1_000", "9" * 40, "1.5", "20", "USD", "usd", "JPY", "p1", "of_1", "--json", "http://", "https://[::1",
     "https://shop.example", "shop.example:99999", "https://u:p@shop.example", "javascript:alert(1)", "{}", "\u202E"]
  end

  before do
    allow(Portage::Cli::Watches).to(receive(:new).and_wrap_original { |new, **args| new.call(path: path, **args) })
    history = Portage::Cli::History.new(path: File.join(dir, "history.json"))
    allow(Portage::Cli::History).to receive(:new).and_return(history)
  end

  after { FileUtils.remove_entry(dir) }

  def pick(list) = list[rng.rand(list.length)]
  def bytes = rng.bytes(rng.rand(12)).force_encoding("UTF-8")
  def text = pick([-> { pick(odd_text) }, -> { bytes }]).call

  def junk(depth = 0)
    leaf = [nil, true, false, 0, -1, 1, 1999, 2000, 2001, 1.5, 10**400, Float::INFINITY, Float::NAN]
    choice = rng.rand(depth > 3 ? 2 : 4)
    return pick(leaf) if choice.zero?
    return text if choice == 1
    return Array.new(rng.rand(4)) { junk(depth + 1) } if choice == 2

    Array.new(rng.rand(4)) { [text, junk(depth + 1)] }.to_h
  end

  # Mostly the right shape, so it gets past the first type check.
  def money
    pick([{ "amount" => junk(4), "currency" => pick(["USD", "usd", "EUR", junk(4)]) }, junk])
  end

  def variant
    pick([{ "id" => pick(["p1", junk(4)]), "price" => money,
            "availability" => pick([{ "available" => junk(4) }, junk]) }, junk])
  end

  def product
    pick([{ "id" => pick(["p1", junk(4)]), "title" => junk(4), "url" => junk(4), "media" => junk,
            "price_range" => pick([{ "min" => money }, junk]),
            "variants" => pick([Array.new(rng.rand(4)) { variant }, junk]) }, junk])
  end

  def session_with(reply)
    instance_double(Portage::Ucp::Client::Session, advertises?: true, search_catalog: reply)
  end

  def quietly
    out = $stdout
    err = $stderr
    $stdout = StringIO.new
    $stderr = StringIO.new
    [yield, $stdout.string]
  rescue SystemExit => e # OptionParser's own -h and -v
    [e.status, $stdout.string]
  ensure
    $stdout = out
    $stderr = err
  end

  it "survives any arguments, and leaves a file it can still read" do
    flags = %w[--query --target --currency --store --product-id --offer --json --bogus]
    runs.times do
      sub = pick(["add", "add", "add", "list", "remove", text])
      argv = Array.new(rng.rand(9)) { pick([pick(flags), text]) }
      argv += ["--query", text, "--target", text, "--currency", text] if rng.rand(2).zero?
      status, out = quietly { Portage::Cli.run(["watch", sub, *argv].map(&:dup)) }

      expect(status).to eq(0).or(eq(1)), "watch #{sub.inspect} #{argv.inspect}"
      expect(out).not_to match(/[\e\0\a]/)
      kept = Portage::Cli::Watches.new.all
      expect(kept).to all(include("target" => be_positive))
      FileUtils.rm_f(path) if kept.length > 40
    end
  end

  it "survives any store reply, and calls a hit only when the price is really at the target" do
    # One real offer among the junk every tenth run, so there are hits to check.
    real = { "id" => "p1", "title" => "Mug", "price_range" => { "min" => { "amount" => 1500, "currency" => "USD" } } }
    run = 0
    allow(Portage::Ucp::Client).to receive(:discover) do
      products = Array.new(rng.rand(4)) { product }
      next session_with("ucp" => 1, "products" => [*products.grep(Hash), real]) if ((run += 1) % 10).zero?

      reply = { "ucp" => 1, "products" => pick([products, junk]) }
      session_with(pick([reply, reply, junk]))
    end
    notifier = instance_double(Portage::Cli::Notifier, call: nil)
    hits = 0

    runs.times do
      FileUtils.rm_f(path)
      Portage::Cli::Watches.new.add(query: "mug", target: "20", currency: "USD", store: "https://shop.example",
                                    product_id: pick(["p1", nil]))
      result = Portage::Cli::PriceWatch.new(webhook: notifier, channels: ["webhook"], throttle: 0).call.first
      _, out = quietly { puts Portage::Cli.send(:format_watch, "check", { watches: [result] }) }

      expect(result[:outcome]).not_to eq("failed"), result.inspect
      expect(out).not_to match(/[\e\0\a]/)
      JSON.generate(result)
      next unless result[:outcome] == "hit"

      hits += 1
      expect(result[:amount]).to be_an(Integer).and be_between(1, 2000)
      expect(Portage::Cli::Watches.new.all.first["status"]).to eq("hit")
    end
    expect(hits).to be_positive
  end

  it "never writes over a damaged file, and reads or refuses every one" do
    good = Portage::Cli::Watches.new.add(query: "mug", target: "20", currency: "USD")
    file = File.binread(path)
    runs.times do
      edited = JSON.generate("watches" => [good.merge(pick(good.keys) => junk)]) rescue next # rubocop:disable Style/RescueModifier
      damaged = pick([file, edited]).b
      rng.rand(4).times { damaged.setbyte(rng.rand(damaged.bytesize), rng.rand(256)) }
      damaged = damaged[0, rng.rand(damaged.bytesize)] if rng.rand(4).zero?
      File.binwrite(path, damaged)
      quietly { expect(Portage::Cli.run(%w[watch list])).to be_between(0, 1) }
      add_or_leave_alone(damaged)
    end
  end

  def add_or_leave_alone(damaged)
    before = Portage::Cli::Watches.new.all.length
    Portage::Cli::Watches.new.add(query: "bowl", target: "1", currency: "USD")
    expect(Portage::Cli::Watches.new.all.length).to eq(before + 1)
  rescue Portage::Cli::Watches::Error
    expect(File.binread(path)).to eq(damaged)
  end

  it "keeps every watch when separate processes add and remove at once" do
    pids = Array.new(6) do
      fork do
        5.times { Portage::Cli::Watches.new.add(query: "mug", target: "20", currency: "USD") }
        mine = Portage::Cli::Watches.new.add(query: "gone", target: "20", currency: "USD")
        exit!(Portage::Cli::Watches.new.remove(mine["id"]) ? 0 : 1)
      end
    end

    expect(pids.map { |pid| Process.wait2(pid).last.exitstatus }).to all(eq(0))
    expect(Portage::Cli::Watches.new.all.map { |watch| watch["query"] }).to eq(["mug"] * 30)
  end
end
