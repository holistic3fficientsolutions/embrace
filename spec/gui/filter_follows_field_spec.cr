require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"
require "./support/table_probes"

# A FILTER STAYS ON ITS FIELD. Every edit that moves the Shape's columns - a field before it unticked in the
# configurator, ticked again (it comes back as the last column), deleted, or taken out by a history step - leaves each
# filter on the field it was added on: the rows it hides, the field its Filter section row names, its ticks and its
# search text. A filter on a field taken out of the Shape ends with it, as the field's place in the field list does:
# every row shows again, and the Filter section lists no filter on it.
#
# Every case first asserts its precondition - the filter hides records, and the edit really moved the filtered
# field's column (the grid's columns, as Copy puts them) - so a fixture that stops doing either fails instead of
# going quietly green.

private DOC = <<-EOT
    People
    Name | Age | Group | Town
    Al | 3 | g | Graz
    Bo | 10 | h | Linz
    Cy | 9 | g | Linz
    Di | 2 | h | Graz
    EOT

private def people : {EmbraceUI, ShapeState}
    CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new
    ui = EmbraceUI.tables(DOC, open: "People")
    {ui, ui.shape("People")}
end

# The grid's records, one TSV line each, as Copy puts them on the clipboard.
private def grid(ui : EmbraceUI, s : ShapeState) : Array(String)
    ui.copied(s).lines
end

# A filter on Group keeping g: Al and Cy show.
private def group_g(ui : EmbraceUI, s : ShapeState) : Nil
    ui.add_filter(s, "Group")
    ui.toggle_filter_value(s, "Group", "h")
    grid(ui, s).should eq(["1\tAl\t3\tg\tGraz", "3\tCy\t9\tg\tLinz"])
end

private def group_g_kept(ui : EmbraceUI, s : ShapeState) : Nil
    ui.filters(s).should eq(["Group"])
    ui.filter_boxes(s, "Group").should eq([{"g (2)", true}, {"h (2)", false}])
end

# Committed, then a field Zip added on the open commit: the Shape shows it last.
private def zip_after_commit(ui : EmbraceUI, s : ShapeState) : Nil
    ui.shape_menu(s, :commit)
    ui.right_click ui.configurator_table(s, "People")
    ui.context_menu :add_field
    ui.dialog(:add_field) { |d| d.fill :name, "Zip"; d.press :name, "Enter" }
    grid(ui, s).first.should eq("1\tAl\t3\tg\tGraz\t")
end

# A filter on Zip, its one value (every record's empty Zip) unticked: it hides every record.
private def zip_hides_all(ui : EmbraceUI, s : ShapeState) : Nil
    ui.add_filter(s, "Zip")
    ui.toggle_filter_all(s, "Zip")
    grid(ui, s).should eq([] of String)
end

# The branch the Shape's Branch box shows, picked there.
private def switch_branch(ui : EmbraceUI, s : ShapeState, name : String) : Nil
    ui.ui.click("branch_#{s.id}")
    ui.ui.type(name)
    ui.ui.press("Enter")
    ui.ui.text("branch_#{s.id}").should eq(name)
end

describe "a filter on a field whose column moves" do
    it "stays on its field when a field before it is unticked" do
        ui, s = people
        group_g(ui, s)
        ui.select_field(s, "People", "Age")
        grid(ui, s).should eq(["1\tAl\tg\tGraz", "3\tCy\tg\tLinz"])
        group_g_kept(ui, s)
    end

    it "stays on its field when a field before it is unticked and ticked again, coming back last" do
        ui, s = people
        group_g(ui, s)
        ui.select_field(s, "People", "Age")
        ui.select_field(s, "People", "Age")
        grid(ui, s).should eq(["1\tAl\tg\tGraz\t3", "3\tCy\tg\tLinz\t9"])
        group_g_kept(ui, s)
    end

    it "stays on its field when the field it moved onto is filtered too" do
        ui, s = people
        group_g(ui, s)
        ui.add_filter(s, "Town")
        ui.toggle_filter_value(s, "Town", "Linz")
        grid(ui, s).should eq(["1\tAl\t3\tg\tGraz"])
        ui.select_field(s, "People", "Age")
        grid(ui, s).should eq(["1\tAl\tg\tGraz"])
        ui.filters(s).should eq(["Group", "Town"])
        ui.filter_boxes(s, "Group").should eq([{"g (2)", true}, {"h (2)", false}])
        ui.filter_boxes(s, "Town").should eq([{"Graz (2)", true}, {"Linz (2)", false}])
    end

    it "keeps its search text on its field when a field before it is unticked" do
        ui, s = people
        group_g(ui, s)
        ui.search_filter(s, "Group", "h")
        ui.filter_boxes(s, "Group").should eq([{"h (2)", false}])
        ui.select_field(s, "People", "Age")
        grid(ui, s).should eq(["1\tAl\tg\tGraz", "3\tCy\tg\tLinz"])
        ui.filter_search_text(s, "Group").should eq("h")
        ui.filter_boxes(s, "Group").should eq([{"h (2)", false}])
    end

    it "stays on its field when a field before it is deleted" do
        ui, s = people
        group_g(ui, s)
        ui.ask_delete_field(s, "People", "Age")
        ui.answer("field 'Age'", :ok)
        grid(ui, s).should eq(["1\tAl\tg\tGraz", "3\tCy\tg\tLinz"])
        group_g_kept(ui, s)
    end

    it "stays on its field when a history step takes a field before it out" do
        ui, s = people
        ui.shape_menu(s, :commit)
        ui.right_click ui.configurator_table(s, "People")
        ui.context_menu :add_field
        ui.dialog(:add_field) { |d| d.fill :name, "Zip"; d.press :name, "Enter" }
        ui.select_field(s, "People", "Group")
        ui.select_field(s, "People", "Group")
        grid(ui, s).first.should eq("1\tAl\t3\tGraz\t\tg")
        ui.add_filter(s, "Group")
        ui.toggle_filter_value(s, "Group", "h")
        grid(ui, s).should eq(["1\tAl\t3\tGraz\t\tg", "3\tCy\t9\tLinz\t\tg"])
        ui.history(s, :back)
        grid(ui, s).should eq(["1\tAl\t3\tGraz\tg", "3\tCy\t9\tLinz\tg"])
        group_g_kept(ui, s)
    end

    it "ends with its field when that field is unticked: every row shows again" do
        ui, s = people
        group_g(ui, s)
        ui.select_field(s, "People", "Group")
        grid(ui, s).should eq(["1\tAl\t3\tGraz", "2\tBo\t10\tLinz", "3\tCy\t9\tLinz", "4\tDi\t2\tGraz"])
        ui.filters(s).should eq([] of String)
        ui.filter_notes(s).should contain("(no filters — all rows visible)")
        ui.clear_all_offered?(s).should be_false
    end

    # Filter.apply makes no Filtered for no filter: once the last filter ended with its field, the grid's table has
    # none either - no selection over every row, no table between the pivot and the VirtualTable.
    it "ends with its field when that field is unticked, leaving no Filtered under the grid" do
        ui, s = people
        group_g(ui, s)
        TableProbes::Chain.of(s).filtered.should_not be_nil # precondition: the filter's table is under the grid
        ui.select_field(s, "People", "Group")
        grid(ui, s).should eq(["1\tAl\t3\tGraz", "2\tBo\t10\tLinz", "3\tCy\t9\tLinz", "4\tDi\t2\tGraz"])
        ui.filters(s).should eq([] of String)
        TableProbes::Chain.of(s).filtered.should be_nil
    end

    it "ends with its field when that field is deleted: every row shows again" do
        ui, s = people
        group_g(ui, s)
        ui.ask_delete_field(s, "People", "Group")
        ui.answer("field 'Group'", :ok)
        grid(ui, s).should eq(["1\tAl\t3\tGraz", "2\tBo\t10\tLinz", "3\tCy\t9\tLinz", "4\tDi\t2\tGraz"])
        ui.filters(s).should eq([] of String)
    end

    it "ends with its field when a history step takes that field out: every row shows again" do
        ui, s = people
        zip_after_commit(ui, s)
        zip_hides_all(ui, s)
        ui.history(s, :back)
        grid(ui, s).should eq(["1\tAl\t3\tg\tGraz", "2\tBo\t10\th\tLinz", "3\tCy\t9\tg\tLinz", "4\tDi\t2\th\tGraz"])
        ui.filters(s).should eq([] of String)
    end

    it "ends with its field when the Shape switches to a branch without that field: every row shows again" do
        ui, s = people
        zip_after_commit(ui, s)
        ui.history(s, :back)
        ui.type_into_cell(s, 1, "Age", "4") # on the closed commit: a branch of its own, without Zip
        ui.ui.text("branch_#{s.id}").should_not eq("Mainline") # precondition: the Shape is on the new branch
        grid(ui, s).first.should eq("1\tAl\t4\tg\tGraz")
        switch_branch(ui, s, "Mainline")
        ui.select_field(s, "People", "Zip") # it left the Shape's fields on the other branch
        grid(ui, s).first.should eq("1\tAl\t3\tg\tGraz\t")
        zip_hides_all(ui, s)
        switch_branch(ui, s, s.branch_names[1])
        grid(ui, s).should eq(["1\tAl\t4\tg\tGraz", "2\tBo\t10\th\tLinz", "3\tCy\t9\tg\tLinz", "4\tDi\t2\th\tGraz"])
        ui.filters(s).should eq([] of String)
    end

    it "ends with its field when that field, the last column, is unticked" do
        ui, s = people
        ui.add_filter(s, "Town")
        ui.toggle_filter_value(s, "Town", "Linz")
        grid(ui, s).should eq(["1\tAl\t3\tg\tGraz", "4\tDi\t2\th\tGraz"])
        ui.select_field(s, "People", "Town")
        grid(ui, s).should eq(["1\tAl\t3\tg", "2\tBo\t10\th", "3\tCy\t9\tg", "4\tDi\t2\th"])
        ui.filters(s).should eq([] of String)
    end
end

# A record added: the status line names the field each tick is in, wherever its column moved to.
describe "a filter on a field whose column moved, widened by a record added" do
    {"unticked" => 1, "unticked and ticked again, coming back last" => 2}.each do |edit, clicks|
        it "is named in the status line when a field before it was #{edit}" do
            ui, s = people
            group_g(ui, s)
            clicks.times { ui.select_field(s, "People", "Age") }
            grid(ui, s).first.should eq(clicks == 1 ? "1\tAl\tg\tGraz" : "1\tAl\tg\tGraz\t3") # precondition: Group moved
            ui.click("mx_addr_#{s.id}")
            ui.status.should end_with("Filter Group now also shows (empty), so the new record is visible")
            ui.filter_boxes(s, "Group").should eq([{"(empty) (1)", true}, {"g (2)", true}, {"h (2)", false}])
        end
    end
end

describe "a filter on a field whose column moves, among the Shape's other edits" do
    it "is not on a field unticked and ticked again: a filter added there starts with no search text" do
        ui, s = people
        group_g(ui, s)
        ui.search_filter(s, "Group", "h")
        ui.select_field(s, "People", "Group")
        ui.filters(s).should eq([] of String)
        ui.select_field(s, "People", "Group")
        ui.filters(s).should eq([] of String)
        grid(ui, s).size.should eq(4)
        ui.add_filter(s, "Group")
        ui.filter_search_text(s, "Group").should eq("")
        ui.filter_boxes(s, "Group").should eq([{"g (2)", true}, {"h (2)", true}])
    end

    it "stays on its field in a duplicate of the Shape when a field before it is unticked there" do
        ui, s = people
        group_g(ui, s)
        ui.shape_menu(s, :duplicate)
        d = ui.app.shapes.last
        d.should_not be(s)
        grid(ui, d).should eq(["1\tAl\t3\tg\tGraz", "3\tCy\t9\tg\tLinz"])
        ui.select_field(d, "People", "Age")
        grid(ui, d).should eq(["1\tAl\tg\tGraz", "3\tCy\tg\tLinz"])
        group_g_kept(ui, d)
        grid(ui, s).should eq(["1\tAl\t3\tg\tGraz", "3\tCy\t9\tg\tLinz"]) # the original keeps its columns
    end

    it "stays on its field in a drilled Shape when a field before it is unticked there" do
        ui, s = people
        Fixtures.open_fieldlist(ui.app, ui.renderer)
        ui.drag ui.fieldlist_field(s, "People", "Rank"), onto: ui.unused_zone(s)
        ui.drag ui.fieldlist_field(s, "People", "Group"), onto: ui.rows_zone(s)
        ui.pivot_text(s, ["g"], field: "Name").should eq("#2") # precondition: a drill-down cell
        ui.click_pivot_cell(s, ["g"], "Name")
        ui.ui.press("Enter")
        ui.app.shapes.size.should eq(2)
        d = ui.app.shapes.last
        grid(ui, d).should eq(["1\tg\tAl\t3\tGraz", "3\tg\tCy\t9\tLinz"]) # Group stays the row field
        ui.filters(d).should eq(["Group"])
        ui.select_field(d, "People", "Age")
        grid(ui, d).should eq(["1\tg\tAl\tGraz", "3\tg\tCy\tLinz"])
        ui.filters(d).should eq(["Group"])
    end

    it "ends when the Shape switches to another table" do
        CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new
        ui = EmbraceUI.tables(REF_DOC, open: "People")
        s = ui.shape("People")
        ui.add_filter(s, "Name")
        ui.toggle_filter_value(s, "Name", "Al")
        grid(ui, s).size.should eq(3)
        ui.ui.type("tablepick_#{s.id}", "Cities")
        ui.ui.press("Enter")
        grid(ui, s).should eq(["1\tRome\tItaly", "2\tOslo\tNorway"])
        ui.filters(s).should eq([] of String)
    end
end

# A Shape's columns past its own table: People reach Cities through Home. A field moved across that reference, a
# referenced table collapsed or unticked, moves the columns after it.
private REF_DOC = <<-EOT
    Cities
    City | Country
    Rome | Italy
    Oslo | Norway

    People
    Name | Zone | Group | Home_City
    Al | a | g | Rome
    Bo | b | h | Oslo
    Cy | b | g | Oslo
    Di | a | h | Rome
    EOT

private def people_with_homes : {EmbraceUI, ShapeState}
    CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new
    ui = EmbraceUI.tables(REF_DOC, open: "People")
    s = ui.shape("People")
    ui.expand(s, "People", "Home")
    ui.expand(s, "People", "Home", "Cities")
    {ui, s}
end

# Group unticked and ticked again: it comes back as the last column, after the fields a reference reaches.
private def group_last(ui : EmbraceUI, s : ShapeState) : Nil
    ui.select_field(s, "People", "Group")
    ui.select_field(s, "People", "Group")
end

private def group_g_on(ui : EmbraceUI, s : ShapeState, kept : Array(String)) : Nil
    ui.add_filter(s, "Group")
    ui.toggle_filter_value(s, "Group", "h")
    grid(ui, s).should eq(kept)
end

describe "a filter on a field whose column moves across a reference" do
    it "stays on its field when a field before it moves outwards across the reference" do
        ui, s = people_with_homes
        group_g_on(ui, s, ["1\tAl\ta\tg\tRome", "3\tCy\tb\tg\tOslo"])
        ui.drag ui.configurator_drag(s, "People", "Zone"), onto: ui.configurator_drop(s, "People", "Home", "Cities")
        grid(ui, s).should eq(["1\tAl\tg\tRome\ta", "3\tCy\tg\tOslo\tb"])
        group_g_kept(ui, s)
    end

    it "stays on its field when a field before it moves inwards across the reference" do
        ui, s = people_with_homes
        ui.select_field(s, "People", "Home", "Cities", "Country")
        group_last(ui, s)
        group_g_on(ui, s, ["1\tAl\ta\tRome\tItaly\tg", "3\tCy\tb\tOslo\tNorway\tg"])
        ui.drag ui.configurator_drag(s, "People", "Home", "Cities", "Country"), onto: ui.configurator_drop(s, "People")
        grid(ui, s).should eq(["1\tAl\ta\tRome\tg\tItaly", "3\tCy\tb\tOslo\tg\tNorway"])
        group_g_kept(ui, s)
    end

    it "stays on its field when the referenced table, with a field ticked, is collapsed" do
        ui, s = people_with_homes
        ui.select_field(s, "People", "Home", "Cities", "Country")
        group_last(ui, s)
        group_g_on(ui, s, ["1\tAl\ta\tRome\tItaly\tg", "3\tCy\tb\tOslo\tNorway\tg"])
        ui.expand(s, "People", "Home")
        grid(ui, s).should eq(["1\tAl\ta\tRome\tg", "3\tCy\tb\tOslo\tg"])
        group_g_kept(ui, s)
    end

    it "stays on its field when the referenced table, its fields ticked, is unticked" do
        ui, s = people_with_homes
        ui.select_field(s, "People", "Home", "Cities") # ticks every field of Cities
        group_last(ui, s)
        group_g_on(ui, s, ["1\t1\tAl\ta\tRome\tRome\tItaly\tg", "3\t2\tCy\tb\tOslo\tOslo\tNorway\tg"])
        ui.select_field(s, "People", "Home", "Cities")
        grid(ui, s).should eq(["1\tAl\ta\tRome\tg", "3\tCy\tb\tOslo\tg"])
        group_g_kept(ui, s)
    end

    it "ends with its field when that field's table, reached through the reference, is collapsed" do
        ui, s = people_with_homes
        ui.select_field(s, "People", "Home", "Cities", "Country")
        ui.add_filter(s, "Home ► Cities:Country")
        ui.toggle_filter_value(s, "Home ► Cities:Country", "Norway")
        grid(ui, s).should eq(["1\tAl\ta\tg\tRome\tItaly", "4\tDi\ta\th\tRome\tItaly"])
        ui.expand(s, "People", "Home")
        grid(ui, s).should eq(["1\tAl\ta\tg\tRome", "2\tBo\tb\th\tOslo", "3\tCy\tb\tg\tOslo", "4\tDi\ta\th\tRome"])
        ui.filters(s).should eq([] of String)
    end

    it "ends with its field when that field, reached through the reference, moves inwards" do
        ui, s = people_with_homes
        ui.select_field(s, "People", "Home", "Cities", "Country")
        ui.add_filter(s, "Home ► Cities:Country")
        ui.toggle_filter_value(s, "Home ► Cities:Country", "Norway")
        grid(ui, s).should eq(["1\tAl\ta\tg\tRome\tItaly", "4\tDi\ta\th\tRome\tItaly"])
        ui.drag ui.configurator_drag(s, "People", "Home", "Cities", "Country"), onto: ui.configurator_drop(s, "People")
        grid(ui, s).size.should eq(4)
        ui.filters(s).should eq([] of String)
    end
end

# The diff Shape shows the changed records by a filter on its table's Rank. With Rank unticked there is no Rank to
# filter by, and no other field takes its place.
describe "the changes a diff Shape shows" do
    it "are not filtered by another field when its Rank is unticked" do
        ui, s = people
        ui.shape_menu(s, :commit)
        ui.type_into_cell(s, 2, "Age", "11")
        ui.ui.click("show_diff_#{s.id}")
        d = ui.app.shapes.last
        d.should_not be(s)
        grid(ui, d).should eq(["2\tBo\t11\th\tLinz"])
        ui.select_field(d, "People", "Rank")
        grid(ui, d).should eq(["#4\t#4/Σ25\t#4\t#4"]) # without Rank its rows are one aggregate: all four records
    end
end
