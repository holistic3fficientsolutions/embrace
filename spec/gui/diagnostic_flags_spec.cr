require "../spec_helper"
require "./support/fixtures"
require "crymble-ui/testing/env_reads"
require "crymble-ui/testing/scorecard_counters"
require "crymble-ui/testing/scorecard_cli"
require "crymble-ui/testing/keys"
require "../../tools/scorecard/scenarios"

# Embrace reads no environment variable on a frame's path - crymble-ui's diagnostic flags are read once
# (CrymbleUI::Diagnostics), and so are embrace's: every getenv scans the whole environment, a read per frame or per
# rebuild a cost proportional to its size (crymble-ui's spec/core/diagnostic_flags_spec.cr). A spec sets the Shape
# panel's size through EmbraceApp.shape_panel_size, never through ENV.

# The live counters plus how many environment reads the process made
private class EnvReadsSource
    include CrymbleUI::Scorecard::CounterSource

    getter names : Array(String)

    def initialize
        @live = CrymbleUI::Scorecard::LiveSource.new
        @names = @live.names + ["env.reads"]
    end

    # the live counters' edge kept: the reads' count is not the window's own work, so it stays outside the live sample
    def read(values : Slice(Int64), edge : CrymbleUI::Scorecard::Edge) : Nil
        values[@names.size - 1] = CrymbleUI::Testing::EnvReads.count.to_i64 if edge.opens?
        @live.read(values[0, @names.size - 1], edge)
        values[@names.size - 1] = CrymbleUI::Testing::EnvReads.count.to_i64 if edge.closes?
    end

    def close : Nil
        @live.close
    end
end

describe "embrace's environment reads" do
    # Every scorecard scenario's cycles (a cell edit, typing, hover, scroll, a branch switch with its rebuilds, the
    # spawns), as the runner measures them: one block, its environment reads beside the ledger
    EmbraceScenarios::FACTORIES.each_key do |name|
        it "reads no environment variable while #{name} runs" do
            CrymbleUI.on_gui_thread do # pinned: the live counters refuse a fiber the runtime may move
                renderer = CrymbleUI::Testing::TestRenderer.new(1400, 1000, pixels: false)
                source = EnvReadsSource.new
                begin
                    result = CrymbleUI::Scorecard.measure(EmbraceScenarios::FACTORIES[name].call(renderer), source, blocks: 1)
                ensure
                    source.close
                end
                result.invalid.should be_nil
                result.per_cycle["env.reads"].should eq(0)
            end
        end
    end

    it "sizes a Shape panel by EmbraceApp.shape_panel_size, read from the environment once" do
        EmbraceApp.shape_panel_size.should eq({ENV["EMBRACE_SHAPE_PANEL_WIDTH"]?.try(&.to_f) || 1100.0,
                                               ENV["EMBRACE_SHAPE_PANEL_HEIGHT"]?.try(&.to_f) || 750.0})
        saved = EmbraceApp.shape_panel_size
        EmbraceApp.shape_panel_size = {640.0, 480.0}
        begin
            app = Fixtures.generated_app(rows: 20, shapes: 1)
            renderer = CrymbleUI::Testing::TestRenderer.new(1400, 1000)
            CrymbleUI::Widget.app = app
            app.build_tree
            renderer.settle_rendering(app)
            panels = [] of CrymbleUI::WindowPanel
            walk = uninitialized CrymbleUI::Widget -> Nil
            walk = ->(w : CrymbleUI::Widget) { w.as?(CrymbleUI::WindowPanel).try { |p| panels << p }; w.children.each { |c| walk.call(c) }; nil }
            walk.call(app.root.not_nil!)
            panels.size.should eq(1)
            panel = panels.first
            {panel.bounds.width, panel.bounds.height}.should eq({640.0, 480.0})
        ensure
            EmbraceApp.shape_panel_size = saved
        end
    end
end
