require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "../../src/constants"
require "crymble-ui/testing/test_renderer"
require "./support/embrace_ui"

include Persistency

# A Field-list section lists its fields in the order they were dropped (their Rank), not in the order of the
# table's columns: the widget reads each field's Rank through the adapter and sorts a section by it.

private def make_app : EmbraceApp
    Fixtures.app(<<-EOT, open: "Allocations")[0]
        Projects
        Project
        Law
        Peace

        Persons
        Person
        Alan
        Denny

        Allocations
        Person_Person | Project_Project | Allocation
        Alan | Law | 100
        Denny | Peace | 100
    EOT
end

# The fields a section shows, in the order it shows them - read from the widget tree on screen.
private def section_fields(ui : EmbraceUI, shape : ShapeState, section : String) : Array(String)
    collect_fields(ui.ui.find("fl_section_#{shape.id}_#{section}"), "fl_field_#{shape.id}_", [] of String)
end

private def collect_fields(widget : CrymbleUI::Widget, prefix : String, found : Array(String)) : Array(String)
    if (id = widget.id) && id.starts_with?(prefix)
        found << id
    else
        widget.children.each { |child| collect_fields(child, prefix, found) }
    end
    found
end

private def field(ui : EmbraceUI, shape : ShapeState, name : String) : String
    ui.fieldlist_field(shape, "Allocations", name).sub("fl_drag_", "fl_field_")
end

describe "Field-list section order" do
    it "lists a section's fields in the order they were dropped, not in the table's column order" do
        app = make_app
        ui = EmbraceUI.new(app, 1600, 1000)
        shape = app.shapes.first
        Fixtures.open_fieldlist(app, ui.renderer)

        # Project is the table's column after Person; dropped first, it is listed first.
        ui.drag ui.fieldlist_field(shape, "Allocations", "Project"), onto: ui.rows_zone(shape)
        ui.drag ui.fieldlist_field(shape, "Allocations", "Person"), onto: ui.rows_zone(shape)
        ui.drag ui.fieldlist_field(shape, "Allocations", "Rank"), onto: ui.unused_zone(shape)

        section_fields(ui, shape, "rows_1").should eq([field(ui, shape, "Project"), field(ui, shape, "Person")])
        ui.fieldlist_section(shape, "Allocations", "Rank").should eq({:unused, 1})
    end
end
