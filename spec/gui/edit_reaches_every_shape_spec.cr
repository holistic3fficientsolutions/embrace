require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"

include Persistency

# A value written in one Shape reaches every Shape that shows it on the same commit, whatever its kind - another
# detail grid, a row pivot, a column pivot, a filtered one, one on the table that references it - and the pending
# changes each of them lists; a Shape on another table stays as it was. Whatever a re-derive caches (the table's
# query, the pivot's tree, the changes summary), no stale value may show.

private DOCUMENT = <<-EOT
    Cities
    City
    Graz
    Linz

    People
    Name | Home_City
    Al | Graz
    Bo | Linz
    Cy | Graz

    Animals
    Kind
    cat
    EOT

private record Shapes, edited : ShapeState, detail : ShapeState, rows : ShapeState, columns : ShapeState,
    filtered : ShapeState, cities : ShapeState, animals : ShapeState

# Seven Shapes on one open commit, nothing pending yet: four kinds on People, a filtered one, Cities (People's
# reference reads it), Animals
private def shapes : {EmbraceUI, Shapes}
    app = EmbraceApp.new
    p = app.persistency
    lids = Fixtures.read_tables(p, DOCUMENT)
    p.close_and_add_commit # the document sealed; the commit after it is open and shared
    on = ->(t : String) { ShapeState.new(t, p, p.context.clone, lids[t].as(TableLID)) }
    s = Shapes.new(on.call("People"), on.call("People"), on.call("People"), on.call("People"), on.call("People"),
        on.call("Cities"), on.call("Animals"))
    app.shapes.clear
    app.shapes.concat([s.edited, s.detail, s.rows, s.columns, s.filtered, s.cities, s.animals])
    Fixtures.pivot(s.rows, ["Name"], aggregates: ["Home"])
    Fixtures.pivot(s.columns, [] of String, columns: ["Home"], aggregates: ["Name"])
    s.filtered.filter_add(s.filtered.column_id(s.filtered.column_names.index!("Name")), Set{"Bo".as(Cell), "Bea".as(Cell)})
    app.request_rebuild
    ui = EmbraceUI.new(app)
    ui.ui.settle
    {ui, s}
end

# The cells count a Shape's pending changes list for a table (its history section), "" when the table is not listed
private def cells_changed(ui : EmbraceUI, shape : ShapeState, table : String) : String
    grid = ui.app.find("changes_#{shape.id}") || return ""
    texts = grid.find_all(&.is_a?(CrymbleUI::Text)).map(&.as(CrymbleUI::Text).text)
    (at = texts.index(table)) ? texts[at + 3] : ""
end

describe "a value written in one Shape" do
    it "shows in every Shape on its commit, of every kind; a Shape on another table stays" do
        ui, s = shapes
        ui.pivot_text(s.rows, ["Bo"], field: "Home").should eq("Linz") # controls: each shows the value before
        ui.pivot_text(s.columns, [] of String, ["Linz"]).should eq("Bo")
        ui.cell_text(s.filtered, 2, "Name").should eq("Bo")
        ui.type_into_cell(s.edited, 2, "Name", "Bea")
        commit = s.edited.context.current_commit
        {s.detail, s.rows, s.columns, s.filtered, s.cities, s.animals}.each { |o| o.context.current_commit.should eq(commit) }
        ui.cell_text(s.edited, 2, "Name").should eq("Bea")
        ui.cell_text(s.detail, 2, "Name").should eq("Bea")
        ui.pivot_text(s.rows, ["Bea"], field: "Home").should eq("Linz")
        ui.pivot_text(s.columns, [] of String, ["Linz"]).should eq("Bea")
        ui.cell_text(s.filtered, 2, "Name").should eq("Bea")
        ui.cell_text(s.animals, 1, "Kind").should eq("cat")
    end

    it "a referenced value written in its own table's Shape shows in the referencing Shapes" do
        ui, s = shapes
        ui.type_into_cell(s.cities, 2, "City", "Lienz")
        ui.cell_text(s.detail, 2, "Home").should eq("Lienz")
        ui.pivot_text(s.rows, ["Bo"], field: "Home").should eq("Lienz")
        ui.pivot_text(s.columns, [] of String, ["Lienz"]).should eq("Bo")
    end

    it "is counted in every Shape's pending changes on its commit, each write once" do
        ui, s = shapes
        ui.type_into_cell(s.edited, 2, "Name", "Bea")
        {s.edited, s.detail, s.rows, s.columns, s.filtered, s.animals}.each { |o| cells_changed(ui, o, "People").should eq("1") }
        ui.type_into_cell(s.detail, 3, "Name", "Cyd") # written in another of them
        {s.edited, s.detail, s.rows, s.columns, s.filtered, s.animals}.each { |o| cells_changed(ui, o, "People").should eq("2") }
        ui.type_into_cell(s.cities, 1, "City", "Gratz")
        {s.edited, s.cities}.each { |o| cells_changed(ui, o, "Cities").should eq("1") }
    end

    it "does not reach a Shape that stayed on an older commit" do
        ui, s = shapes
        ui.type_into_cell(s.edited, 2, "Name", "Bea")
        ui.shape_menu(s.edited, :commit) # the edited Shape moves on; the others stay on the commit holding "Bea"
        ui.type_into_cell(s.edited, 2, "Name", "Bob")
        ui.cell_text(s.edited, 2, "Name").should eq("Bob")
        ui.cell_text(s.detail, 2, "Name").should eq("Bea")
        ui.pivot_text(s.rows, ["Bea"], field: "Home").should eq("Linz")
        ui.pivot_text(s.columns, [] of String, ["Linz"]).should eq("Bea")
    end
end
