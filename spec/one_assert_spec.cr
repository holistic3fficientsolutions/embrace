require "spec"

# embrace has ONE assert, crymble-ui's (src/patch.cr requires it): a second `assert` macro would take the call sites
# its require order gives it, and raise what it raises. Forward slashes throughout (Dir.glob, as context_stack_guard)
private ROOT = File.expand_path("..", __DIR__).gsub('\\', '/')

describe "the assert macro" do
  it "is defined once, in crymble-ui, over all of embrace's and crymble-ui's code a core program can compile" do
    sources = %w(src spec tools web lib/crymble-ui/src lib/crymble-ui/spec lib/crymble-ui/tools).flat_map { |dir| Dir.glob("#{ROOT}/#{dir}/**/*.cr") }
    sources.size.should be > 50 # instrument: the globs matched
    defining = sources.map(&.gsub('\\', '/')).select { |f| File.read(f).matches?(/^\s*macro\s+assert\b/m) }
    defining.map(&.lchop("#{ROOT}/")).should eq ["lib/crymble-ui/src/core/assert.cr"]
  end
end
