require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "crymble-ui/testing/test_renderer"
require "./support/embrace_ui"

# A CELL EDIT REPAINTS WHAT IT CHANGES, NOT THE WINDOW. An edit rebuilds the app (new widget instances); each instance
# takes its predecessor's layers, so a rebuild with nothing changed repaints nothing, and the frames after an edit
# repaint what it changed - the cell, its ruler strip, the cursor - with no layer on a new buffer. Before the carry an
# edit repainted ~4.6 M px: the window's content layer and the grid's chrome scroll view's five layers whole, on new
# buffers. (The cursor overlay is one widget spanning its layer, so a cursor that moves repaints it whole - an edit's
# Enter moves it: that cost is the overlay's own, see the backlog, and is left out of the "at large" bound below.)
private EKL_TEXT = "People\nName | Town | Age\n" + (1..60).map { |i| "N#{i} | T#{i % 7} | #{10 + i}" }.join("\n")

# Every active layer by a stable key - its owner's path and its role - with its buffer
private def ekl_layers(ui : EmbraceUI) : Hash(String, CrymbleUI::Layer)
    out = {} of String => CrymbleUI::Layer
    CrymbleUI::Layer.active_layers(ui.app.root.not_nil!).each do |l|
        owner = l.owner_widget.not_nil!
        role = owner.layer.same?(l) ? "layer" : (l.id.split('_').first? || "?")
        out["#{owner.path_id}/#{role}"] = l
    end
    out
end

# What the frames until stable after `act` repainted per layer (clear regions + whole clears at the buffer's size),
# and the layers that got a new buffer
private def ekl_repaint(ui : EmbraceUI, &) : {Hash(String, {Int64, Int64}), Array(String)}
    before = ekl_layers(ui).transform_values do |l|
        b = l.backend.as?(CrymbleUI::Testing::TestRenderBackend)
        {b, b.try(&.clear_region_pixels) || 0_i64, b.try(&.clear_count) || 0}
    end
    yield
    ui.renderer.settle_rendering(ui.app)
    px = {} of String => {Int64, Int64}
    fresh = [] of String
    ekl_layers(ui).each do |key, l|
        b = l.backend.as?(CrymbleUI::Testing::TestRenderBackend)
        next unless b
        b0, cpx, cl = before[key]? || {nil, 0_i64, 0}
        same = b.same?(b0)
        fresh << key unless same
        n = b.clear_region_pixels - (same ? cpx : 0_i64) + (b.clear_count - (same ? cl : 0)).to_i64 * b.width * b.height
        px[key] = {n, (l.bounds.width * l.bounds.height).to_i64} if n > 0
    end
    {px, fresh}
end

describe "a cell edit in Embrace" do
    it "repaints nothing on a rebuild with nothing changed" do
        ui = EmbraceUI.tables(EKL_TEXT)
        ui.renderer.settle_rendering(ui.app)
        2.times do |i|
            rebuilds = CrymbleUI::App.rebuild_count
            px, fresh = ekl_repaint(ui) { ui.app.rebuild }
            (CrymbleUI::App.rebuild_count - rebuilds).should eq 1 # instrument: a rebuild
            fresh.should eq([] of String), "rebuild #{i + 1}: new buffers for #{fresh}"
            px.should eq({} of String => {Int64, Int64}), "rebuild #{i + 1} repainted: #{px}"
        end
    end

    it "gives no layer a new buffer and repaints no layer at large" do
        ui = EmbraceUI.tables(EKL_TEXT)
        shape = ui.shape("People")
        ui.renderer.settle_rendering(ui.app)
        grid = ->{ ui.app.find("matrix_grid_#{shape.id}").not_nil!.as(CrymbleUI::VirtualMatrix) }
        3.times do |i|
            width = grid.call.get_col_width(3)
            before = ekl_layers(ui).transform_values do |l|
                b = l.backend.as?(CrymbleUI::Testing::TestRenderBackend)
                {b, b.try(&.clear_region_pixels) || 0_i64, b.try(&.clear_count) || 0}
            end
            old = grid.call
            scroll = old.scroll_offset
            rebuilds = CrymbleUI::App.rebuild_count
            ui.type_into_cell(shape, 5 + i, "Age", "#{70 + i}") # as wide as the values it replaces, near the top
            ui.renderer.settle_rendering(ui.app)
            ui.cell_text(shape, 5 + i, "Age").should eq("#{70 + i}") # instrument: the edit landed
            grid.call.scroll_offset.should eq scroll                   # instrument: nothing scrolled (a scroll repaints the bar)
            (CrymbleUI::App.rebuild_count - rebuilds).should eq 1     # instrument: an edit rebuilds, to new instances
            grid.call.same?(old).should be_false
            grid.call.get_col_width(3).should eq width # instrument: no column changed its width
            fresh = [] of String
            large = [] of String
            ekl_layers(ui).each do |key, l|
                b = l.backend.as?(CrymbleUI::Testing::TestRenderBackend)
                next unless b
                b0, cpx, cl = before[key]? || {nil, 0_i64, 0}
                same = b.same?(b0)
                fresh << key unless same
                px = b.clear_region_pixels - (same ? cpx : 0_i64) + (b.clear_count - (same ? cl : 0)).to_i64 * b.width * b.height
                shown = (l.bounds.width * l.bounds.height).to_i64
                next if key.ends_with?("/cursor") # the cursor moved: the overlay repaints whole (see the header)
                large << "#{key}: #{px} of #{shown} px" if shown > 0 && px * 2 >= shown
            end
            fresh.should eq([] of String), "edit #{i + 1}: new buffers for #{fresh}"
            large.should eq([] of String), "edit #{i + 1}: layers repainted at large: #{large}"
        end
    end
end
