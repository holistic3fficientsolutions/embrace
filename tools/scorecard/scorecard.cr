# embrace's scorecard runner (tools/scorecard.sh; crymble-ui's docs/perf/README.md): its scenarios on crymble-ui's
# shared runner, at EmbraceUI's 1400 x 1000, with the library's planted regressions and embrace's own.
require "../../spec/gui/support/fixtures"
require "crymble-ui/testing/scorecard_cli"
require "crymble-ui/testing/scorecard_monitor_off" # the runner starts without the runtime monitor thread
require "crymble-ui/testing/keys"
require "./plants"
require "./scenarios"

# Held for the whole run, as a spec build's is (crymble-ui's src/core/clock.cr): no wall-time timer moves the counters,
# time passes by the scenarios' Clock.advance only
CrymbleUI::Clock.set(Time.instant)
# The measuring process's own clock, probed (Scorecard.fixed_clock): the runner hands it in, the harness reads none
PROBES = CrymbleUI::Scorecard::CLI::Probes.new(clock: -> { CrymbleUI::Scorecard.fixed_clock(-> { Time.instant }) })
exit CrymbleUI::Scorecard::CLI.run(ARGV, STDOUT, EmbraceScenarios::FACTORIES, {1400, 1000},
  CrymbleUI::Scorecard::PLANTS + EmbracePlants::PLANTS, probes: PROBES)
