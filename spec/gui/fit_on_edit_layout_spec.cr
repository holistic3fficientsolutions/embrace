require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "../../src/gui/cell"
require "../support/table_helpers"
require "../../src/constants"
require "crymble-ui/testing/test_renderer"
require "./support/fixtures"
require "./support/embrace_ui"

include Persistency

# A cell sized to the value being typed: the keystroke that moves a line lays the matrix out from inside the edited
# input's change handler (the line writer's one path). The edit must not notice: the value, the caret and the focus
# stay the editor's, and the editor is laid out once per keystroke, at its new size.

# The editor's layouts, counted per instance (probe_layouts). TextInput's perform_layout is its included LeafLayout's,
# not one of its own class body, so the probe chains with `super` (`previous_def` has no definition to chain to).
class CrymbleUI::TextInput
    property probe_layouts : Int32 = 0

    def perform_layout(constraints : CrymbleUI::BoxConstraints, position : CrymbleUI::Vec2)
        @probe_layouts += 1
        super
    end
end

private def make_fit_app : EmbraceApp
    Fixtures.app(<<-EOT, title: "N")[0]
        Notes
        Name | Body
        Al | a considerably longer value than the others
        Bo | b
    EOT
end

describe "typing into a cell sized to its content" do
    original_font = CrymbleUI::Widget.font
    before_each { CrymbleUI::Widget.font = CrymbleUI::Testing::TestFont.new }
    after_each { CrymbleUI::Widget.font = original_font }

    it "keeps the value, the caret and the focus, and lays the editor out once per keystroke that widens it" do
        app = make_fit_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        adapter = shape.matrix_adapter.not_nil!
        app.find("mi_auto_size_#{shape.id}").not_nil!.as(CrymbleUI::MenuItem).trigger_click
        renderer.settle_rendering(app)

        live = adapter.virtual_matrix.not_nil!
        rc = Fixtures.cell_showing(adapter, "b")
        live.set_cursor_from_cell(rc)
        live.on_text_input('W')
        renderer.render_frame(app)
        editor = live.proxy_focused_widget.not_nil!.as(CrymbleUI::TextInput)
        editor.should be(live.active_cells[rc]) # the instrument: the cell IS the editor whose layouts are counted
        widened = 0
        60.times do # past the 42 characters the column holds already
            before = live.active_cells[rc].bounds.width
            value = editor.value + "W"
            editor.probe_layouts = 0
            live.on_text_input('W')
            editor.probe_layouts.should eq(0) # none inside its own change handler
            renderer.render_frame(app)
            next unless live.active_cells[rc].bounds.width > before
            widened += 1
            editor.probe_layouts.should eq(1)
            editor.value.should eq(value)
            editor.cursor_pos.should eq(value.size)
            live.proxy_focused_widget.should be(editor)
            live.focused?.should be_true
        end
        widened.should be > 0
    end
end
