require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "../support/table_helpers"
require "../../src/constants"
require "crymble-ui/testing/test_renderer"
require "./support/fixtures"
require "./support/embrace_ui"

include Persistency

# Layer 3a: headless GUI specs for the Filter section in a Shape panel.
# Uses crymble-ui's TestRenderer — no SFML, no X11.

private def make_sales_app : EmbraceApp
    Fixtures.app(<<-EOT)[0]
        Sales
        Region | Product | Amount
        north | widget | 10
        south | widget | 20
        north | gadget | 30
        south | gadget | 40
        north | widget | 50
    EOT
end

describe "Filter UI section" do
    it "renders a tree_node titled 'Filter'" do
        app = make_sales_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        node = app.find("filter_#{shape.id}")
        node.should_not be_nil
    end

    it "shows the empty state when no filters are active" do
        app = make_sales_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        # Search the whole tree for a Text widget with the empty-state copy
        empty_widgets = app.find_all { |w| w.is_a?(CrymbleUI::Text) && w.as(CrymbleUI::Text).text.includes?("no filters") }
        empty_widgets.size.should be > 0
    end

    it "after filter_add the empty-state text disappears and a filter row exists" do
        app = make_sales_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        # Sanity: column_names should contain Region after rendering settles
        shape.column_names.should contain("Region")
        region_idx = shape.column_id(shape.column_names.index("Region").not_nil!)
        shape.filter_add(region_idx, Set{"north".as(Cell)})
        app.request_rebuild
        renderer.settle_rendering(app)

        empty_widgets = app.find_all { |w| w.is_a?(CrymbleUI::Text) && w.as(CrymbleUI::Text).text.includes?("no filters") }
        empty_widgets.size.should eq(0)

        filter_row = app.find("filter_row_#{region_idx}_#{shape.id}")
        filter_row.should_not be_nil

        # ✕ remove button is also present
        remove_btn = app.find("filter_remove_#{region_idx}_#{shape.id}")
        remove_btn.should_not be_nil
    end

    it "Clear all button only renders when at least one filter is active" do
        app = make_sales_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first

        app.find("filter_clear_#{shape.id}").should be_nil

        region_idx = shape.column_id(shape.column_names.index("Region").not_nil!)
        shape.filter_add(region_idx, Set{"north".as(Cell)})
        app.request_rebuild
        renderer.settle_rendering(app)

        app.find("filter_clear_#{shape.id}").should_not be_nil
    end

    # --- tristate "all" + text search ---

    it "tristate 'all' checkbox exists in each active filter row" do
        app = make_sales_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        region_idx = shape.column_id(shape.column_names.index("Region").not_nil!)
        shape.filter_add(region_idx, Set{"north".as(Cell)})
        app.request_rebuild
        renderer.settle_rendering(app)

        tri = app.find("filter_all_#{region_idx}_#{shape.id}")
        tri.should_not be_nil
    end

    it "tristate toggles between all-selected and none-selected on click" do
        app = make_sales_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        region_idx = shape.column_id(shape.column_names.index("Region").not_nil!)
        shape.filter_add(region_idx, Set{"north".as(Cell), "south".as(Cell)})
        app.request_rebuild
        renderer.settle_rendering(app)

        tri = app.find("filter_all_#{region_idx}_#{shape.id}").not_nil!.as(CrymbleUI::Checkbox)
        tri.check_state.should eq(CrymbleUI::CheckState::Checked)

        # Partially select (only "north") → should become Indeterminate on next render
        shape.filter_set_values(region_idx, Set{"north".as(Cell)})
        app.request_rebuild
        renderer.settle_rendering(app)
        tri = app.find("filter_all_#{region_idx}_#{shape.id}").not_nil!.as(CrymbleUI::Checkbox)
        tri.check_state.should eq(CrymbleUI::CheckState::Indeterminate)

        # None
        shape.filter_set_values(region_idx, Set(Cell).new)
        app.request_rebuild
        renderer.settle_rendering(app)
        tri = app.find("filter_all_#{region_idx}_#{shape.id}").not_nil!.as(CrymbleUI::Checkbox)
        tri.check_state.should eq(CrymbleUI::CheckState::Unchecked)
    end

    it "text search input renders with placeholder 'search…'" do
        app = make_sales_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        region_idx = shape.column_id(shape.column_names.index("Region").not_nil!)
        shape.filter_add(region_idx, Set(Cell).new)
        app.request_rebuild
        renderer.settle_rendering(app)

        search = app.find("filter_search_#{region_idx}_#{shape.id}")
        search.should_not be_nil
        search.not_nil!.as(CrymbleUI::TextInput).placeholder.should eq("search…")
    end

    it "text search narrows the visible value checkboxes" do
        app = make_sales_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        region_idx = shape.column_id(shape.column_names.index("Region").not_nil!)
        shape.filter_add(region_idx, Set(Cell).new)
        app.request_rebuild
        renderer.settle_rendering(app)

        # Without search: both "north" and "south" value-checkboxes exist
        app.find("filter_value_#{region_idx}_#{"north".hash}_#{shape.id}").should_not be_nil
        app.find("filter_value_#{region_idx}_#{"south".hash}_#{shape.id}").should_not be_nil

        # Set search to "nor" → only "north" should remain
        app.commit_filter_search({shape.id, region_idx}, "nor")
        app.request_rebuild
        renderer.settle_rendering(app)

        app.find("filter_value_#{region_idx}_#{"north".hash}_#{shape.id}").should_not be_nil
        app.find("filter_value_#{region_idx}_#{"south".hash}_#{shape.id}").should be_nil
    end

    it "tristate 'all' with active search operates only on visible values" do
        app = make_sales_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        region_idx = shape.column_id(shape.column_names.index("Region").not_nil!)
        shape.filter_add(region_idx, Set(Cell).new)
        app.request_rebuild
        renderer.settle_rendering(app)

        # Narrow to "nor" — only "north" visible
        app.commit_filter_search({shape.id, region_idx}, "nor")
        app.request_rebuild
        renderer.settle_rendering(app)

        # Trigger the tristate's click callback directly: expect "north" added,
        # "south" untouched.
        tri = app.find("filter_all_#{region_idx}_#{shape.id}").not_nil!.as(CrymbleUI::Checkbox)
        EmbraceUI.new(app, renderer: renderer).click(tri.id.not_nil!) # as a user does: the section opened first
        app.request_rebuild
        renderer.settle_rendering(app)

        shape.filter_state[0].selected_values.should eq(Set{"north".as(Cell)})
    end
end

# A column's values with their counts, each once, in the order the rows first show them - what the value picker
# lists (before it sorts by label) and what "all (n)" counts.
describe "ShapeState#column_distinct_values" do
    it "counts each value of the column once, in first-seen row order" do
        shape = EmbraceUI.new(make_sales_app).app.shapes.first
        names = shape.column_names
        shape.column_distinct_values(names.index("Region").not_nil!).should eq([{"north", 3}, {"south", 2}])
        shape.column_distinct_values(names.index("Product").not_nil!).should eq([{"widget", 3}, {"gadget", 2}])
        shape.column_distinct_values(names.index("Amount").not_nil!).map(&.[1]).should eq([1, 1, 1, 1, 1])
    end
end

# A filter's search text is the Shape's: it ends with the Shape, as its filter does (doc/modules/06-shape.md). A
# Shape's id is "shape_<object_id>", an address a later Shape can be given, which would open with the old search.
describe "Filter search of a closed Shape" do
    {"its title bar", "the Shape menu"}.each do |how|
        it "is gone when the Shape closes through #{how}" do
            ui = EmbraceUI.new(make_sales_app)
            app = ui.app
            shape = app.shapes.first
            region_idx = shape.column_id(shape.column_names.index("Region").not_nil!)
            ui.click("filter_add_#{region_idx}_#{shape.id}")
            ui.type("filter_search_#{region_idx}_#{shape.id}", "nor")
            app.@filter_search.keys.any? { |sid, _| sid == shape.id }.should be_true
            if how == "its title bar"
                ui.find(shape.id).as(CrymbleUI::WindowPanel).close
                ui.renderer.settle_rendering(app)
            else
                ui.shape_menu(shape, :close)
            end
            app.shapes.should_not contain(shape)
            app.@filter_search.keys.any? { |sid, _| sid == shape.id }.should be_false
        end
    end

    it "is gone when a new document replaces the Shapes" do
        ui = EmbraceUI.new(make_sales_app)
        app = ui.app
        shape = app.shapes.first
        region_idx = shape.column_id(shape.column_names.index("Region").not_nil!)
        ui.click("filter_add_#{region_idx}_#{shape.id}")
        ui.type("filter_search_#{region_idx}_#{shape.id}", "nor")
        app.@filter_search.empty?.should be_false
        ui.menu(:file_new_empty)
        ui.questions.each { |q| ui.answer(q, :ok) } # the unsaved changes, if asked about
        app.shapes.should_not contain(shape)
        app.@filter_search.empty?.should be_true
    end
end
