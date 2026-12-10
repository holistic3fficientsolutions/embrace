# web/spec-wasm.sh's spec programs print the reason of each `pending!` - Spec's summary names only the example - on a
# line of its own: "pending reason: REASON (FILE:LINE)".
require "spec"

module Spec::Methods
  def pending!(msg = "Cannot run example", file = __FILE__, line = __LINE__)
    puts "\npending reason: #{msg} (#{file}:#{line})"
    previous_def
  end
end
