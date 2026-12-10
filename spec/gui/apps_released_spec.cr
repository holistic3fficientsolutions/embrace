require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "crymble-ui/testing/test_renderer"
require "./support/embrace_ui"

# AN EXAMPLE'S APPS DO NOT OUTLIVE IT. Every example builds and renders apps; released before the next (crymble-ui's
# shared spec hook), their widgets leave the global theme and zoom Sources' dependents and their layers the registry.
# Kept, every example added one app's worth, and the gui binary's heap grew to ~14 GB by its end - a wall-clock perf
# spec met GC pauses by luck. Each example measures within itself: what it STARTS with (earlier examples' leftovers)
# against one app's worth (what its own app adds) - so it needs no other example's state and survives a split run.
# What an example starts with counts everything earlier examples in its process left - an app a TestRenderer recorded
# (released) and anything no renderer recorded: a red here in a full binary is such a leak, not noise.
private ARS_TEXT = "People\nName | Age\n" + (1..20).map { |i| "N#{i} | #{i}" }.join("\n")

private def ars_counts : {Int32, Int32, Int32}
    {CrymbleUI::Theme.current_source_dependent_count, CrymbleUI::FontSizing.zoom_source_dependent_count,
     CrymbleUI::Layer.registry_size}
end

describe "an example's apps, at the next example" do
    3.times do |i|
        it "are gone: what example #{i + 1} starts with is under half of one app's worth" do
            start = ars_counts
            ui = EmbraceUI.tables(ARS_TEXT)
            ui.renderer.settle_rendering(ui.app)
            after = ars_counts
            worth = {after[0] - start[0], after[1] - start[1], after[2] - start[2]}
            (worth[0] > 20 && worth[2] > 2).should be_true # instrument: an app depends on the theme and owns layers
            {start[0] * 2 < worth[0], start[1] * 2 < worth[1], start[2] * 2 < worth[2]}.should eq({true, true, true}),
                "this example started with #{start} (theme, zoom dependents; registered layers) - one app is #{worth}"
        end
    end
end
