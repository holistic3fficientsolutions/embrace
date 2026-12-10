require "spec"

# Only embrace's scorecard runner starts without the runtime's monitor thread (crymble-ui's docs/perf/README.md): its
# main file requires the library's reopen, and nothing an app or a spec compiles does - embrace's sources and specs
# never pull it in (a spec process keeps its monitor)
describe "the scorecard runner's runtime monitor" do
  it "is turned off by the runner's main file, and by no source of embrace or its specs" do
    File.read("tools/scorecard/scorecard.cr").should contain(%(require "crymble-ui/testing/scorecard_monitor_off"))
    sources = (Dir.glob("src/**/*.cr") + Dir.glob("spec/**/*.cr")).map(&.gsub('\\', '/'))
    sources.size.should be > 50 # instrument: the globs matched
    sources.select { |f| File.read(f).matches?(/^\s*require\s+"[^"]*scorecard_monitor_off"/m) }.should be_empty
  end
end
