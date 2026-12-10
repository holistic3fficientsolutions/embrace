require "spec"
require "yaml"
require "../lib/crymble-ui/tools/spec_clock"

# THE SPEC CLOCK TRIPWIRE over embrace's spec code: crymble-ui's own (its tools/spec_clock.cr - one reader, one rule
# set, the rules and what it refuses are said there). A spec's verdict must be the same on any machine at any load, so
# spec code reads time only from the library's clock, which a spec build holds and a spec moves with Clock.advance;
# what the check cannot judge it refuses. It reads what `crystal spec` compiles of this repository's spec code: every
# spec/**/*_spec.cr and each file of spec/ or tools/ they require, transitively. Embrace's spec code is what its specs
# compile and its programs (shard.yml's targets) do not - derived here, so a spec-only file anywhere else is caught.
# The rest is production code, which reads its clocks behind one a spec holds (CrymbleUI::Clock) or hands in
# (EmbraceApp#wall_clock).

# shard.yml's programs (YAML::Any#[] is no use here: src/patch.cr makes a Hash's key type strict)
private struct ShardTargets
  include YAML::Serializable
  getter targets : Hash(String, Hash(String, String))
end

describe "embrace's spec clock" do
  # In "/" form: on Windows a native root has backslashes, which Dir.glob reads as escapes - the glob below matched
  # nothing there (Windows CI, v2.7.0: `spec_only` empty, caught by its instrument).
  root = Path[File.expand_path("..", __DIR__)].to_posix.to_s

  it "reads every file only the specs compile" do
    compiled, unresolved = SpecClock.compiled(root)
    unresolved.map(&.to_s).should eq([] of String)
    specs = Dir.glob("#{root}/spec/**/*_spec.cr")
    programs = ShardTargets.from_yaml(File.read("#{root}/shard.yml")).targets.values.map { |t| "#{root}/#{t["main"]}" }
    programs.should_not be_empty # instrument: the targets were read
    spec_only = SpecClock.reached(root, specs) - SpecClock.reached(root, programs)
    spec_only.should contain("tools/scorecard/scenarios.cr") # instrument: a tool a spec requires is spec code
    (spec_only - compiled.keys.to_set).to_a.sort.should eq([] of String)
  end

  it "has no spec code that reads the real clock for its verdict" do
    SpecClock.findings_in(root).map(&.to_s).should eq([] of String)
  end
end
