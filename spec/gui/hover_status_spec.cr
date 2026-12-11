require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"

# The status bar names the field of the grid cell under the mouse - the field the screen shows there NOW, not the one
# it showed when the mouse arrived: a change of what that cell is, under a mouse that rests where it is, reaches the
# status bar, and so does a move onto the same cell of another grid.
#
# The mouse rests on a cell (hover_cell) and stays there: from that hover up to what the status bar is asked, every
# act is a key or the clock - a dialog accepted with Enter, a selection box toggled with Space, a shortcut, a message
# counting down - as a user does it without touching the mouse. A click or a drag would move the mouse onto what it
# presses (the Driver presses without hovering there first), so one that a spec needs comes before the hover.

private PEOPLE = "People\nName | City | Zip | Land\nAnna | Graz | 8010 | AT\nBert | Wien | 1010 | AT\n"

# Records enough to fill the Shape's grid down to its bottom, where a dialog lies over it.
private MANY_PEOPLE = "People\nName | City | Zip | Land\n" + (1..40).map { |i| "P#{i} | Graz | 8010 | AT\n" }.join

describe "the status bar under a resting mouse" do
    it "names the hovered cell's field" do
        ui = EmbraceUI.tables(PEOPLE)
        shape = ui.shape("People")
        ui.hover_cell(shape, 1, "City")
        ui.status.should eq("City")
    end

    it "a field renamed while the mouse rests on its cell: the status bar names the new name" do
        ui = EmbraceUI.tables(PEOPLE)
        shape = ui.shape("People")
        ui.right_click ui.configurator_field(shape, "People", "City")
        ui.context_menu :rename_field
        ui.dialog(:rename) do |d|
            d.fill :name, "Town"
            ui.hover_cell(shape, 1, "City")
            ui.status.should eq("City")
            ui.ui.focused_id.should eq(d.part(:name)) # precondition: the keyboard is already on the name field
            ui.press "Enter"
        end
        ui.cell_text(shape, 1, "Town").should eq("Graz") # the cell text is read by the new field name: the rename took effect
        ui.status.should eq("Town")
    end

    it "the referenced table renamed while the mouse rests on a cell of its field: the status bar follows" do
        ui = EmbraceUI.tables(<<-EOT, open: "People")
            Cities
            Town | Country
            Graz | AT

            People
            Name | Home_Town
            Anna | Graz
            EOT
        shape = ui.shape("People")
        ui.expand(shape, "People", "Home")
        ui.expand(shape, "People", "Home", "Cities")
        ui.select_field(shape, "People", "Home", "Cities", "Country")
        ui.right_click ui.configurator_table(shape, "People", "Home", "Cities")
        ui.context_menu :rename_table
        ui.dialog(:rename) do |d|
            d.fill :name, "Towns"
            ui.hover_cell(shape, 1, {"People", "Home", "Cities", "Country"})
            ui.status.should eq("Home ► Cities:Country")
            ui.ui.focused_id.should eq(d.part(:name)) # precondition: the keyboard is already on the name field
            ui.press "Enter"
        end
        ui.text(ui.configurator_table(shape, "People", "Home", "Towns")).should contain("Towns") # its configurator row shows the new name
        ui.status.should eq("Home ► Towns:Country")
    end

    it "the hovered cell's field deselected while the mouse rests on it: the status bar names what the grid draws there now" do
        ui = EmbraceUI.tables(PEOPLE)
        shape = ui.shape("People")
        # Land's selection box clicked: Land deselected, so City is not the last column and Zip follows it. The keyboard
        # is on Land's box, and four Shift+Tabs walk it back over Zip's row and City's name to City's box.
        ui.click ui.configurator_select_box(shape, "People", "Land")
        4.times { ui.press "Shift+Tab" }
        ui.ui.focused_id.should eq(ui.configurator_select_box(shape, "People", "City")) # precondition
        ui.hover_cell(shape, 1, "City")
        ui.status.should eq("City")
        ui.press "Space"
        ui.configurator_selected?(shape, "People", "City").should be_false
        under = ui.cell_under_pointer(shape)
        under.should eq({1, "Zip"}) # City's column gone: Zip's cell moved under the mouse
        ui.status.should eq("Zip")
    end

    it "a history step back while the mouse rests on a cell: the status bar names the field as that commit has it" do
        ui = EmbraceUI.tables(PEOPLE)
        shape = ui.shape("People")
        ui.shape_menu(shape, :commit)
        count_down(ui, "Committed")
        ui.right_click ui.configurator_field(shape, "People", "City")
        ui.context_menu :rename_field
        ui.dialog(:rename) { |d| d.fill :name, "Town"; d.press :name, "Enter" }
        ui.hover_cell(shape, 1, "Town")
        ui.status.should eq("Town")
        ui.press "Alt+Left" # the keyboard where the rename dialog left it, in the Shape
        ui.cell_text(shape, 1, "City").should eq("Graz") # the cell text is read by the old field name: the commit before the rename
        ui.status.should eq("City")
    end

    it "the mouse moved onto the same cell of another Shape's grid: the status bar names that grid's field" do
        ui = EmbraceUI.new(Fixtures.app_on("A\nX | Y\nx1 | y1\n\nB\nP | Q\np1 | q1\n", ["A", "B"])[0])
        a, b = ui.app.shapes[0], ui.app.shapes[1]
        ui.move_panel(b, 0.0, 450.0) # B's panel off A's grid
        ui.hover_cell(a, 1, "Y")
        ui.status.should eq("Y")
        ui.hover_cell(b, 1, "Q")
        ui.status.should eq("Q")
    end

    # The grids overlap: the one in front is the one under the mouse.
    it "the mouse on a grid in front of another: the status bar names the cell of the grid in front" do
        records = ->(a : String, b : String) { (1..4).map { |i| "#{a}#{i} | #{b}#{i}" }.join("\n") }
        ui = EmbraceUI.new(Fixtures.app_on("A\nX | Y\n#{records.call("x", "y")}\n\nB\nP | Q\n#{records.call("p", "q")}\n", ["A", "B"])[0])
        a, b = ui.app.shapes[0], ui.app.shapes[1]
        ui.hover_cell(b, 3, "Q") # refused if anything covered B's cell there
        ui.cell_under_pointer(a).should_not be_nil # precondition: A's grid draws a cell there too, behind B
        ui.status.should eq("Q")
    end

    # A popup over the grid hides the grid there: what it covers is not under the mouse.
    it "the mouse on a context menu lying over the grid: the status bar names no cell under the menu" do
        ui = EmbraceUI.tables(PEOPLE)
        shape = ui.shape("People")
        ui.hover_cell(shape, 1, "Name")
        ui.context_menu_on(shape, 1, "Name")
        entry = ui.find("ctx_cut_cell")
        draws_cell_at?(ui, shape, entry.viewport_bounds.center).should be_true # precondition
        ui.hover("ctx_cut_cell")
        ui.status.should eq(entry.hover_text || "")
    end

    # A dialog over the grid hides it there, as a popup does.
    it "the mouse on a dialog lying over the grid: the status bar names no cell under the dialog" do
        ui = EmbraceUI.tables(MANY_PEOPLE)
        shape = ui.shape("People")
        ui.menu(:file_load)
        ui.dialog(:load) do |d|
            field = ui.find(d.part(:filename))
            draws_cell_at?(ui, shape, field.viewport_bounds.center).should be_true # precondition
            ui.hover(d.part(:filename))
            ui.status.should eq(field.hover_text || "")
        end
    end

    # A file dialog's list of files (a grid too) lying over the Shape's grid hides it there: the status bar stays
    # empty - no cell of the Shape's grid behind the list, and nothing of the list.
    #
    # The mouse rests on a point of the first entry's name that a cell of the Shape's grid lies behind - not on the
    # entry's centre: both grids space their rows alike, so where the list's rows fall against the Shape's rows is
    # fixed by the dialog's layout, and a row more above the list (Windows lists its drives there) can put the
    # centre of every entry into the gap between two of the Shape's rows.
    it "the mouse on a file dialog's list lying over the grid: the status bar names no cell of the grid behind it" do
        ui = EmbraceUI.tables(MANY_PEOPLE)
        shape = ui.shape("People")
        ui.menu(:file_load)
        ui.dialog(:load) do |d|
            entry = ui.find(d.part(:files)).as(CrymbleUI::VirtualMatrix).widget_showing({1, 0}).not_nil! # the first entry's name
            at = point_over_a_cell(ui, shape, entry.viewport_bounds)
            ui.hover_grid_cell(d.part(:files), 1, 0, at: at) # refused if anything lay over the list there
            draws_cell_at?(ui, shape, at).should be_true # precondition
            ui.status.should eq("")
        end
    end
end

# The mouse rests on a cell while a message counts down in the status bar: when the message ends, the bar names
# the cell under the mouse - the message hid the hover text, it did not end it.
describe "the status bar under a resting mouse, after a message" do
    it "names the hovered cell's field once a commit's message ends" do
        ui = EmbraceUI.tables(PEOPLE)
        shape = ui.shape("People")
        ui.hover_cell(shape, 1, "City")
        ui.press "Ctrl+O" # Edit > Commit's shortcut, the keyboard on the Shape's grid as the Shape opened it
        count_down(ui, "Committed")
        ui.status.should eq("City")
    end

    it "names the hovered cell's field once the message of a file opened ends" do
        dir = "temp/spec_fixtures/hover-#{Random::Secure.hex(4)}"
        begin
            Dir.mkdir_p(dir)
            persistency = ::Persistency::Default.new
            Fixtures.read_tables(persistency, PEOPLE)
            File.write(File.join(dir, "people.embrace"), persistency.save)
            ui = EmbraceUI.start
            ui.menu(:file_load)
            ui.dialog(:load) { |d| d.open_file(File.join(dir, "people.embrace")) }
            shape = ui.shape("People")
            ui.hover_cell(shape, 1, "City") # the mouse comes to rest while the message counts down
            ui.status.should start_with("(5) Loaded ")
            count_down(ui, ui.status.lchop("(5) "))
            ui.status.should eq("City")
        ensure
            FileUtils.rm_rf(dir)
        end
    end

    it "names the hovered cell's field once a filter's message ends" do
        ui = EmbraceUI.tables(PEOPLE)
        shape = ui.shape("People")
        ui.add_filter(shape, "City")
        ui.click("mx_addr_#{shape.id}") # its City empty: the filter, which shows Graz and Wien, widens
        ui.hover_cell(shape, 1, "City") # the mouse comes to rest while the message counts down
        ui.status.should start_with("(5) ")
        ui.status.should contain("now also shows")
        count_down(ui, ui.status.lchop("(5) "))
        ui.status.should eq("City")
    end
end

# Whether the Shape's grid draws a cell at this point - behind whatever lies over it there.
private def draws_cell_at?(ui : EmbraceUI, shape : ShapeState, at : CrymbleUI::Vec2) : Bool
    ui.find(ui.grid(shape)).as(CrymbleUI::VirtualMatrix).active_cells.any? { |_, drawn| drawn.viewport_bounds.contains_point(at) }
end

# A point of `area` that a cell of the Shape's grid is drawn at, inside the grid's own bounds: the centre of the largest overlap of the area with
# one of the grid's cells. Raises when the grid draws no cell under any of the area.
private def point_over_a_cell(ui : EmbraceUI, shape : ShapeState, area : CrymbleUI::Rect) : CrymbleUI::Vec2
    grid = ui.find(ui.grid(shape)).as(CrymbleUI::VirtualMatrix)
    overlaps = grid.active_cells.values.compact_map { |cell| cell.viewport_bounds.intersection(area).try(&.intersection(grid.viewport_bounds)) }
    overlaps.max_by? { |o| o.width * o.height }.try(&.center) || raise "the Shape's grid draws no cell under #{area}"
end

# A status message shows for 5 seconds, counting down; afterwards it is gone.
private def count_down(ui : EmbraceUI, message : String) : Nil
    ui.status.should eq("(5) #{message}")
    4.times { ui.advance(1.0) }
    ui.status.should eq("(1) #{message}")
    ui.advance(1.0)
    ui.status.should_not contain(message)
end
