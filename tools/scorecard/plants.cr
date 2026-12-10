require "crymble-ui/testing/scorecard_plants"

# embrace's planted regression, the scorecard's positive control for the diff spawn scenarios (tools/scorecard.sh
# --controls; crymble-ui's docs/perf/README.md): a build with -Dscorecard_plant_core makes spawn_diff_shape read the
# whole table into rows REWALKS times for every record - the quadratic re-walk the diff spawn once had, repeated so its
# cost on the 5-record demo stands clear of a frame's instruction tolerance (once per record it moved spawn_diff_frame
# by +55 k against a tolerance of 49 k). It targets the scenarios named spawn_diff_* (no counter tells a diff spawn
# from a dup) and sends their instructions and GC bytes OVER (the bytes' tolerance is 2 x their spread, 0: each walk's
# rows show); every other scenario must stay unchanged in that family. Inert without the flag.
module EmbracePlants
  PLANTS = [CrymbleUI::Scorecard::Plant.new("core", ["cpu.instructions", "cpu.gc_bytes"], "name:spawn_diff_")]
end

{% if flag?(:scorecard_plant_core) %}
  class ShapeState
    REWALKS = 4

    def spawn_diff_shape : ShapeState?
      diff = previous_def
      if (table = @table_lid)
        @persistency.with_context(@context) do
          records = @persistency.get_record_lids(table)
          fields = @persistency.get_field_lids(table)
          (records.size * REWALKS).times { records.map { |r| fields.map { |f| @persistency.get_value(f, r) } } } # each walk's rows built, then dropped
        end
      end
      diff
    end
  end
{% end %}
