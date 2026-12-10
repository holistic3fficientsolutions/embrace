#!/usr/bin/env bash
# embrace's scorecard: crymble-ui's runner (lib/crymble-ui/tools/scorecard.sh, its docs/perf/README.md) on this repo -
# tools/scorecard/scorecard.cr, perf/budgets.yml, perf/scorecard.md. Every option is the runner's.
exec "$(dirname "$0")/../lib/crymble-ui/tools/scorecard.sh" --root "$(cd "$(dirname "$0")/.." && pwd)" "$@"
