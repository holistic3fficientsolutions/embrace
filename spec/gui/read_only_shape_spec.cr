require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"

# A SHAPE SHOWING CHANGES IS READ-ONLY. "Show changes" opens a Shape on what the open commit changed; nothing done in
# it writes the document - no gesture in its grid, no command of its menus, its configurator or its dialogs. Each is
# refused, the status bar says why, and nothing moves: what Save would write, the unsaved marker, every Shape's
# history position, and what the refusing Shape itself shows. Each row is one gesture, made as a user makes it; its
# twin - the same gesture in the People Shape the changes were shown from - changes what Save writes, so a guard that
# refuses everything, or an oracle blind to the gesture's write, is red.

# Why, as the status bar says it (ConditionsNotMet adds the "; ignoring command").
private READ_ONLY = "This Shape shows a commit's changes and is read-only - Duplicate Shape (Ctrl+D) gives an editable one; ignoring command"

private DOC = <<-EOT
    Cities
    City
    Graz
    Linz

    People
    Name | Age | Ok | Home_City | Group | Kind | Val
    Al | 1 | | Graz | g | |
    Bo | 2 | | Linz | g | |
    Cy | 3 | | Graz | h | |
    EOT

# The app on DOC with a People Shape, a People observer and a Cities observer; the tables committed, then in the open
# commit Al's Age typed and Bo's Ok made a checkbox (Ctrl+T); "Show changes" clicked on the first People Shape. `all`: the Shape showing changes
# shows every record, not only the changed ones (its toggle).
private def showing_changes(all = true) : {EmbraceUI, ShapeState, ShapeState}
    CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new
    ui = EmbraceUI.new(Fixtures.app_on(DOC, ["People", "People", "Cities"])[0])
    people = ui.app.shapes.first
    ui.shape_menu(people, :commit)
    ui.type_into_cell(people, 1, "Age", "9")
    ui.press_on_cell(people, 2, "Ok", "Ctrl+T")
    count = ui.app.shapes.size
    ui.click("show_diff_#{people.id}")
    ui.app.shapes.size.should eq(count + 1)
    changes = ui.app.shapes.last
    ui.click("diff_toggle_#{changes.id}") if all
    {ui, people, changes}
end

# The writable Shapes: all but the ones showing changes.
private def writable(ui : EmbraceUI) : Array(ShapeState)
    ui.app.shapes.reject(&.diff_target_commit)
end

private NOTHING = ->(ui : EmbraceUI, s : ShapeState) { }

private def regroup(ui : EmbraceUI, s : ShapeState, rows : Array(String), columns = [] of String, aggregates = ["Name"]) : Nil
    ui.arrange(s, rows, columns, aggregates)
end

private def associate_dialog(ui : EmbraceUI, s : ShapeState) : Dialogs::DisAssociateFields
    ui.right_click ui.configurator_table(s, "People")
    ui.context_menu :associate_fields
    ui.app.@dialogs.compact_map(&.as?(Dialogs::DisAssociateFields)).last
end

# Age and Ok associated under Kind (the classification) with Val (the values), as the dialog's Associate does.
private def associate(ui : EmbraceUI, s : ShapeState) : Nil
    dialog = associate_dialog(ui, s)
    p = ui.app.persistency
    fields = p.with_context(s.context) { p.get_field_lids(dialog.table_lid).to_h { |f| {p.display_name(f), f} } }
    dialog.mux_field_lid = fields["Kind"]
    dialog.value_field_lid = fields["Val"]
    dialog.field_selected = dialog.field_lids.map { |f| f == fields["Age"] }
    ui.app.request_rebuild
    ui.ui.settle
    ui.click("#{dialog.id}_associate")
end

private def dissociate(ui : EmbraceUI, s : ShapeState) : Nil
    dialog = associate_dialog(ui, s)
    p = ui.app.persistency
    fields = p.with_context(s.context) { p.get_field_lids(dialog.table_lid).to_h { |f| {p.display_name(f), f} } }
    dialog.mux_field_lid = fields["Kind"]
    dialog.value_field_lid = fields["Val"]
    ui.app.request_rebuild
    ui.ui.settle
    ui.click("#{dialog.id}_dissociate")
end

# A .xlsx sheet to import: Cities, exported.
private def xlsx(ui : EmbraceUI) : String
    path = File.tempname("read_only_shape", ".xlsx")
    p = ui.app.persistency
    p.export(path, p.get_record_lids(MetaFieldLIDs::TableLastTable).find { |t| p.display_name(t) == "Cities" }.not_nil!)
    path
end

# gesture => {how its refusal reaches the user, setup, act}. :reported - the exception reaches the app's
# on_event_exception (Driver#expect_reported); :status - its own handler writes the status bar; a String - the status
# bar's exact text.
private GESTURES = {
    "a value typed (Enter)" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.type_into_cell(s, 2, "Age", "7") }},
    "a value typed, committed by a click elsewhere" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.type_in_cell(s, 2, "Age", "7"); ui.click_cell(s, 3, "Name") }},
    "a value typed into an empty intersection (a new record)" => {:status,
        ->(ui : EmbraceUI, s : ShapeState) { regroup(ui, s, ["Group"], ["Home"]) },
        ->(ui : EmbraceUI, s : ShapeState) { ui.type_into_pivot_cell(s, rows: ["h"], cols: ["Linz"], text: "Di") }},
    "a group header retyped" => {:status,
        ->(ui : EmbraceUI, s : ShapeState) { regroup(ui, s, ["Group"]) },
        ->(ui : EmbraceUI, s : ShapeState) { ui.focus_header_part(s, "h", 0); ui.type_in_grid(s, "k"); ui.press_in_grid(s, "Enter") }},
    "a checkbox toggled (Space)" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.press_on_cell(s, 2, "Ok", "Space") }},
    "a cell cut and pasted (Ctrl+X, Ctrl+V)" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.cut_cell(s, 1, "Name"); ui.paste_cell(s, 2, "Name") }},
    "a cell cut and pasted (the cell menu)" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.context_menu_on(s, 1, "Name"); ui.context_menu(:cut_cell)
        ui.context_menu_on(s, 2, "Name"); ui.context_menu(:paste_cell) }},
    "a group header cut and pasted" => {:status,
        ->(ui : EmbraceUI, s : ShapeState) { regroup(ui, s, ["Group"]) },
        ->(ui : EmbraceUI, s : ShapeState) {
            ui.focus_header_part(s, "h", 0); ui.press_in_grid(s, "Ctrl+X")
            ui.focus_header_part(s, "g", 0); ui.press_in_grid(s, "Ctrl+V") }},
    "a cell dragged (a reorder)" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.drag_cell(s, 1, "Name", 3) }},
    "a value dragged into another group" => {:reported,
        ->(ui : EmbraceUI, s : ShapeState) { regroup(ui, s, ["Group"], ["Name"], ["Age"]) },
        ->(ui : EmbraceUI, s : ShapeState) { ui.drag_cell s, rows: ["h"], cols: ["Cy"], onto_rows: ["g"], onto_cols: ["Cy"] }},
    "a reference picked from its list" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.press_on_cell(s, 1, "Home", "Enter"); ui.press("Down"); ui.press("Enter") }},
    "Insert" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.insert_record(s, 1, "Name") }},
    "Delete" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.delete_record(s, 2, "Name") }},
    "Ctrl+U" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.press_on_cell(s, 2, "Age", "Ctrl+U") }},
    "Ctrl+U on a reference" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.press_on_cell(s, 1, "Home", "Ctrl+U") }},
    "Ctrl+T" => {:status, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.press_on_cell(s, 3, "Ok", "Ctrl+T") }},
    "the cell menu's Set to undefined" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.context_menu_on(s, 2, "Age"); ui.context_menu(:set_undefined) }},
    "the cell menu's Set to true" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.context_menu_on(s, 3, "Ok"); ui.context_menu(:set_true) }},
    "the cell menu's Insert record(s)" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.context_menu_on(s, 2, "Age"); ui.context_menu(:insert_records) }},
    "the cell menu's Delete record(s)" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.context_menu_on(s, 2, "Age"); ui.context_menu(:delete_records) }},
    "the cell menu's Take field names from record" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.context_menu_on(s, 2, "Age"); ui.context_menu(:field_names_from_record) }},
    "the Add record button" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.click("mx_addr_#{s.id}") }},
    "Edit > Add record" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.shape_menu(s, :add_record) }},
    "the Add field button" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.click("mx_addf_#{s.id}") }},
    "the Commit! button" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.click("commit_#{s.id}") }},
    "the Commit! button with a table deferred" => {:reported,
        ->(ui : EmbraceUI, s : ShapeState) {
            ui.click("changes_check_#{s.id}_#{s.table_lid}") },
        ->(ui : EmbraceUI, s : ShapeState) { ui.click("commit_#{s.id}") }},
    "Edit > Commit" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { ui.shape_menu(s, :commit) }},
    "a table added (the table picker)" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.click("addtable_#{s.id}"); ui.dialog(:create) { |d| d.fill :name, "Pets"; d.click :ok } }},
    "a table renamed" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.right_click ui.configurator_table(s, "People"); ui.context_menu :rename_table
        ui.dialog(:rename) { |d| d.fill :name, "Folk"; d.click :ok } }},
    "a table deleted" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.ask_delete_table(s, "People"); ui.answer(ui.questions.first, :ok) }},
    "a field added from the table's menu" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.right_click ui.configurator_table(s, "People"); ui.context_menu :add_field
        ui.dialog(:add_field) { |d| d.fill :name, "Extra"; d.click :ok } }},
    "a field renamed" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.right_click ui.configurator_field(s, "People", "Age"); ui.context_menu :rename_field
        ui.dialog(:rename) { |d| d.fill :name, "Years"; d.click :ok } }},
    "a field deleted" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.ask_delete_field(s, "People", "Age"); ui.answer(ui.questions.first, :ok) }},
    "a field factored out" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.factor_out(s, "People", "Group", "Cities", "City").click(:ok) }},
    "a reference factored in" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.right_click ui.configurator_field(s, "People", "Home"); ui.context_menu :factor_in }},
    "a field moved (configurator drag)" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.drag ui.configurator_drag(s, "People", "Name"), onto: ui.configurator_drop(s, "People", "Age")
        ui.context_menu :move_field }},
    "two fields merged (configurator drag)" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.drag ui.configurator_drag(s, "People", "Kind"), onto: ui.configurator_drop(s, "People", "Val")
        ui.context_menu :merge_fields }},
    "fields associated" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) { associate(ui, s) }},
    "fields dissociated" => {:reported,
        ->(ui : EmbraceUI, s : ShapeState) { associate(ui, ui.app.shapes.first) },
        ->(ui : EmbraceUI, s : ShapeState) { dissociate(ui, s) }},
    "the associate dialog's own Add field" => {:reported, NOTHING, ->(ui : EmbraceUI, s : ShapeState) {
        ui.click("#{associate_dialog(ui, s).id}_add_value")
        ui.dialog(:add_field) { |d| d.fill :name, "Extra"; d.click :ok } }},
    "Paste clipboard as new table" => {"Couldn't paste — #{READ_ONLY}; nothing was added",
        ->(ui : EmbraceUI, s : ShapeState) { CrymbleUI::Widget.clipboard.text = "Xa\tXb\n" },
        ->(ui : EmbraceUI, s : ShapeState) { ui.shape_menu(s, :paste_new_table) }},
}

# The rows repeated where the Shape showing changes stands elsewhere: its default changed-only records, after a
# history step back and forward, after a regroup - each step taken before the baseline.
private PERSPECTIVES = {
    "showing only the changed records" => {false, NOTHING},
    "after a history step back and forward" => {true, ->(ui : EmbraceUI, s : ShapeState) {
        ui.history(s, :back); ui.history(s, :forward) }},
    "after a regroup" => {true, ->(ui : EmbraceUI, s : ShapeState) {
        regroup(ui, s, ["Rank"], aggregates: ["Name", "Age", "Ok", "Home"]) }},
}
private REPEATED = ["a value typed (Enter)", "a cell cut and pasted (Ctrl+X, Ctrl+V)", "Insert", "the Add record button", "the Commit! button",
                    "a field factored out"]

# The refusal row: setup, baseline, act, then every oracle - and a value typed in People afterwards lands on the same
# open commit (a refused commit must not have closed it).
private def refused(route, setup, act, all = true, step = NOTHING) : Nil
    ui, people, changes = showing_changes(all)
    step.call(ui, changes)
    setup.call(ui, changes)
    baseline, title, shown = ui.saved_document, ui.window_title, ui.copied(changes)
    positions = writable(ui).map { |s| ui.history_position(s) }
    ui.status.should_not contain(READ_ONLY)
    case route
    when :reported then ui.expect_reported(READ_ONLY) { act.call(ui, changes) }
    else                act.call(ui, changes)
    end
    ui.status.should end_with(route.is_a?(String) ? route : READ_ONLY)
    ui.status.should_not contain("Committed")
    ui.window_title.should eq(title)
    writable(ui).map { |s| ui.history_position(s) }.should eq(positions)
    ui.saved_document.should eq(baseline)
    ui.copied(changes).should eq(shown)
    ui.type_into_cell(people, 3, "Name", "Cyd")
    ui.history_position(people).should eq(positions.first)
end

describe "a Shape showing changes" do
    # The oracle: reads alone - a history step, the toggle, a regroup, a menu opened and closed, a dialog opened and
    # cancelled - leave what Save writes as it was.
    it "is read by an oracle that reads do not move" do
        ui, _people, changes = showing_changes
        baseline = ui.saved_document
        ui.saved_document.should eq(baseline)
        ui.history(changes, :back); ui.history(changes, :forward)
        ui.click("diff_toggle_#{changes.id}"); ui.click("diff_toggle_#{changes.id}")
        regroup(ui, changes, ["Group"])
        ui.right_click ui.configurator_field(changes, "People", "Age"); ui.close_menu
        ui.click("#{associate_dialog(ui, changes).id}_done")
        ui.saved_document.should eq(baseline)
    end

    GESTURES.each do |gesture, (route, setup, act)|
        it "refuses #{gesture}, says why, and nothing moves" do
            refused(route, setup, act)
        end

        it "lets #{gesture} write in the Shape the changes were shown from" do
            ui, people, _changes = showing_changes
            setup.call(ui, people)
            baseline = ui.saved_document
            act.call(ui, people)
            ui.status.should_not contain(READ_ONLY)
            ui.saved_document.should_not eq(baseline)
        end
    end

    PERSPECTIVES.each do |where, (all, step)|
        REPEATED.each do |gesture|
            route, setup, act = GESTURES[gesture]
            it "refuses #{gesture} #{where}" do
                refused(route, setup, act, all, step)
            end
        end
    end

    # A refused add ticks nothing in the Shape's filter (here the Rank filter of the changed records): an add in its
    # editable duplicate, which starts with the same filter, still has the new rank to tick.
    it "refuses Add record showing only the changed records, leaving its Rank filter as it was" do
        ui, _people, changes = showing_changes(false)
        ui.expect_reported(READ_ONLY) { ui.click("mx_addr_#{changes.id}") }
        ui.shape_menu(changes, :duplicate)
        copy = ui.app.shapes.last
        ui.click("mx_addr_#{copy.id}")
        ui.status.should end_with("Filter Rank now also shows 4, so the new record is visible")
    end

    it "refuses an Import from its menu" do
        ui, _people, changes = showing_changes
        sheet = xlsx(ui)
        baseline = ui.saved_document
        ui.shape_menu(changes, :import_xlsx)
        ui.dialog(:import) { |d| d.fill :file, sheet; d.fill :table, "Cities"; d.click :ok }
        ui.status.should end_with("Couldn't import #{sheet} — #{READ_ONLY}; nothing was added")
        ui.saved_document.should eq(baseline)
    ensure
        sheet.try { |p| File.delete?(p) }
    end

    it "lets an Import write from the Shape the changes were shown from" do
        ui, people, _changes = showing_changes
        sheet = xlsx(ui)
        baseline = ui.saved_document
        ui.shape_menu(people, :import_xlsx)
        ui.dialog(:import) { |d| d.fill :file, sheet; d.fill :table, "Cities"; d.click :ok }
        ui.saved_document.should_not eq(baseline)
    ensure
        sheet.try { |p| File.delete?(p) }
    end

    # A Shape started from it writes - on the same open commit as People.
    {
        "Duplicate Shape" => ->(ui : EmbraceUI, s : ShapeState) { ui.shape_menu(s, :duplicate) },
        "-> Shape (its pending changes)" => ->(ui : EmbraceUI, s : ShapeState) {
            ui.click("changes_to_shape_#{s.id}_#{s.table_lid}") },
        "a Drill" => ->(ui : EmbraceUI, s : ShapeState) {
            regroup(ui, s, ["Group"], aggregates: ["Age"])
            r, c = Fixtures.cell_showing(s.matrix_adapter.not_nil!, "g")
            ui.ui.double_click_cell(ui.grid(s), r, c + 1) },
    }.each do |start, open|
        it "starts an editable Shape with #{start}" do
            ui, people, changes = showing_changes
            count = ui.app.shapes.size
            open.call(ui, changes)
            ui.app.shapes.size.should eq(count + 1)
            started = ui.app.shapes.last
            started.diff_target_commit.should be_nil
            at = ui.history_position(people)
            ui.type_into_cell(started, 1, "Name", "Alf")
            ui.status.should_not contain(READ_ONLY)
            ui.cell_text(people, 1, "Name").should eq("Alf")
            ui.history_position(people).should eq(at)
        end
    end

    it "shows changes again in another read-only Shape" do
        ui, _people, changes = showing_changes
        baseline = ui.saved_document
        ui.click("show_diff_#{changes.id}")
        again = ui.app.shapes.last
        again.should_not be(changes)
        ui.saved_document.should eq(baseline)
        ui.type_into_cell(again, 1, "Age", "8")
        ui.status.should end_with(READ_ONLY)
        ui.saved_document.should eq(baseline)
    end
end
