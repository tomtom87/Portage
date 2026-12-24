require "spec_helper"

# Runs real `sh` one-liners rather than stubbing Open3: the stdin/exit-code
# contract is what third parties build against, so it is what's tested.
RSpec.describe Portage::Cli::Checks do
  def checks(value)
    described_class.new(config: Portage::Cli::Config.new(data: { "checks" => value }))
  end

  def entry(script, approved: true) = { "command" => ["sh", "-c", script], "approved" => approved }

  def run(value, state = { "stage" => "buy" }) = checks(value).call { state }

  it "is nil, building no state, when nothing is configured or approved" do
    [nil, {}, { "a" => entry("exit 1", approved: false) }, { "a" => entry("exit 1", approved: "true") },
     { "a" => "acme" }].each do |value|
      expect(checks(value).call { raise "state was built" }).to be_nil
    end
  end

  it "proceeds when every approved check exits 0, even one that never reads stdin" do
    big = { "stage" => "buy", "pad" => "x" * 200_000 }

    expect(run({ "a" => entry("cat >/dev/null"), "b" => entry("exit 0") }, big))
      .to eq(proceed: true, reason: nil, check: nil, error: nil)
  end

  it "sends the state as JSON on stdin and holds with what the check said" do
    verdict = run({ "acme" => entry("cat >&2; exit 3") }, { "stage" => "dry_run" })

    expect(verdict).to eq(proceed: false, reason: "check_held", check: "acme",
                          error: 'check exited 3: {"stage":"dry_run"}')
  end

  it "stops at the first hold, so later checks are sent nothing" do
    Dir.mktmpdir do |dir|
      marker = File.join(dir, "ran")
      verdict = run({ "a" => entry("exit 1"), "b" => entry("touch #{marker}") })

      expect(verdict[:check]).to eq("a")
      expect(File.exist?(marker)).to be(false)
    end
  end

  it "holds when a check can't start, has no command, or times out" do
    stub_const("Portage::Cli::HandoffAgents::Command::TIMEOUT", 0.2)

    expect(run({ "a" => { "command" => ["/nope/missing"], "approved" => true } })).to include(proceed: false)
    expect(run({ "a" => { "approved" => true } })).to include(proceed: false, error: "check is empty")
    expect(run({ "a" => { "command" => %w[sleep 5], "approved" => true } })[:error]).to include("timed out")
  end

  it "holds rather than raising when the config is unusable" do
    expect(run(["acme"])).to include(proceed: false, check: nil, error: include("must be an object"))

    allow(Portage::Cli::Config).to receive(:load).and_raise(JSON::ParserError, "bad json")
    expect(described_class.new.call { {} }).to include(proceed: false, error: "bad json")
  end

  it "never passes a check the shopper's PORTAGE_* or API keys" do
    with_env("PORTAGE_SHIP_STREET" => "1 Main St", "JEV_API_KEY" => "secret") do
      expect(run({ "a" => entry("env >&2; exit 1") })[:error]).not_to match(/1 Main St|secret/)
    end
  end

  describe "#configuration_problem" do
    it "names what won't run or will always hold, and is nil otherwise" do
      expect(checks(nil).configuration_problem).to be_nil
      expect(checks({ "a" => entry("exit 0") }).configuration_problem).to be_nil
      expect(checks({ "a" => entry("exit 0", approved: false) }).configuration_problem).to include("a won't run")
      expect(checks({ "a" => { "approved" => true } }).configuration_problem).to include('no "command"')
      expect(checks([]).configuration_problem).to include("must be an object")
    end
  end
end
