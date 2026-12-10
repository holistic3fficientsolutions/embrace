require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"
require "./support/table_probes"
require "crymble-ui/testing/perf_counters"

# WHAT A CELL EDIT COSTS BELOW THE GRIDS: a value write re-derives only the tables that read what it changed. Tables
# of Shapes on a table the edit does not reach re-derive nothing, an edit of an aggregate cell re-derives nothing of
# its own table (it patches), and the model's part of an edit - the write, each Shape's tables catching up, a window
# of cells read - does not grow with the rows (its bytes bounded here; its instructions counted by the scorecard).
# Red while every value write re-derives every table.

private def chains(app : EmbraceApp) : Hash(ShapeState, TableProbes::Chain)
    app.shapes.to_h { |shape| {shape, TableProbes::Chain.of(shape)} }
end

describe "a cell edit on T, with Shapes on an unrelated table U open" do
    it "re-derives none of U's tables, and U's Shapes still show their values" do
        ui = EmbraceUI.new(Fixtures.generated_app(rows: 50, shapes: 1, unrelated: 2))
        t = ui.app.shapes[0]
        ui.type_into_cell(t, 2, "B", "first") # an edit before: the commit it lands in is open from here on
        ui.cell_text(t, 2, "B").should eq("first")
        before = chains(ui.app)
        ui.type_into_cell(t, 4, "B", "edited")
        ui.cell_text(t, 4, "B").should eq("edited") # control: the edit landed
        ui.app.shapes[1..].each do |u|
            ui.cell_text(u, 3, "Y").should eq("y3")
            before[u].rederived(u).should eq([] of String)
        end
    end
end

describe "an edit of an aggregate cell" do
    # The detail layout: every column but Rank is an aggregate, so the edit leaves every Shape's structure alone.
    it "re-derives none of its table's tables, in any of its Shapes" do
        ui = EmbraceUI.new(Fixtures.generated_app(rows: 50, shapes: 3))
        t = ui.app.shapes[0]
        ui.type_into_cell(t, 2, "B", "first")
        before = chains(ui.app)
        ui.type_into_cell(t, 4, "B", "edited")
        ui.app.shapes.each do |shape|
            ui.cell_text(shape, 4, "B").should eq("edited") # each Shape shows it
            before[shape].rederived(shape).should eq([] of String)
        end
    end
end

# The model part of an edit (Fixtures.model_edit: no app rebuild, no grid): the cell B of record 4 written through the
# first Shape's pivot, then a screenful of rows read in each of the three Shapes - the bytes this thread asks the
# collector for (PerfCounters' GC hook: exact, the same in every run). Edits 1 and 2 stay outside the count - whatever
# the first edits pay once (a commit opened, the rows of a record indexed on the first patch) - and edit 3 is counted.
# Its instructions are counted by the scorecard (cell_edit_model_1000 and cell_edit_model_4000, the same edit), not
# here: in a spec process they follow the collector's lazy sweep and the process's hash seed, which only the
# scorecard's closed measuring process holds.
private def edit_bytes(rows : Int32) : Int64
    app = Fixtures.generated_app(rows: rows, shapes: 3)
    edited = app.shapes[0]
    cell = Fixtures.pivot_cell(edited, "b4")
    Fixtures.model_edit(app, edited, cell, "v1")
    Fixtures.model_edit(app, edited, cell, "v2")
    bytes = 0_i64
    CrymbleUI.on_gui_thread do # pinned: the counters refuse a fiber the runtime may move
        counters = CrymbleUI::Testing::PerfCounters.open
        begin
            bytes = counters.measure { Fixtures.model_edit(app, edited, cell, "v3") }.gc_bytes
        ensure
            counters.close
        end
    end
    bytes
end

describe "the model part of a cell edit" do
    # While every write re-derived every table: 15.7 MB against 62.4 MB (today 517,480 B at both sizes).
    it "asks for no more bytes with 4000 rows than with 1000 (three Shapes)" do
        small, large = edit_bytes(1000), edit_bytes(4000)
        puts "    [edit bytes] 1000 rows #{small} B, 4000 rows #{large} B" if ENV["SPEC_VERBOSE"]?
        small.should be > 0 # control: the hook counts (an edit allocates)
        large.should be <= small
    end
end
