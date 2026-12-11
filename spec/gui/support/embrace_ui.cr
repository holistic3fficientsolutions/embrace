require "json"
require "compress/zlib"
require "./fixtures"
require "crymble-ui/testing/driver"

# EmbraceUI - embrace's use-case specs in embrace's words, over crymble-ui's Testing::Driver.
#
#     ui = EmbraceUI.tables("People\nName | City\nAnna | Graz")
#     shape = ui.shape("People")
#     ui.right_click ui.configurator_field(shape, "People", "City")
#     ui.context_menu :rename_field
#     ui.dialog(:rename) { |d| d.fill :name, "Town"; d.click :ok }
#     ui.status.should contain "Town"
#
# A spec names things the way the screen shows them; this file turns those names into the logical
# widget ids embrace carries (GUI::Ids, doc/modules/07-app.md) and raises in the same words when
# a name does not resolve. It never reopens EmbraceApp and reads nothing a user could not see
# (except to FIND a grid cell, whose value it then reads from the screen).
#
# NAME PATHS follow the configurator rows as the user sees them, the Shape's table first:
#     "People", "City"                                    a field of the Shape's table
#     "People", "Home", "Cities", "Country"               through an outward reference (Home -> Cities)
#     "People", "Name", inward("Visits", via: "Mother"), "Day"
#                                                         through an inward one: Visits.Mother -> People.Name
# A field has at most one outward reference, so an outward hop needs only its table; a field can
# be referenced by several fields of one table, so an inward hop names the referencing field too.

class EmbraceUI
    # The Driver every act of these helpers - and of a spec through `ui.ui` - goes through. A user acts only on what
    # the screen shows (crymble-ui: a widget that is not shown does not act), so before an act its target is REVEALED
    # as a user reveals it: outermost first, a section that keeps it collapsed opened by a click on its header, a tab
    # strip that keeps its page hidden switched by a click on that page's tab - the Driver's own clicks, never around
    # them. What to open is derived from the target's chain (Widget#acts_within, Widget#shows?), so no spec names it.
    # Only an act reveals: a read (can_drop?, text, checked?, cell_text, ...) answers for the screen as it is.
    class Driver < CrymbleUI::Testing::Driver
        def click(id : String) : Nil
            super(reveal(id))
        end

        def right_click(id : String) : Nil
            super(reveal(id))
        end

        def drag(id : String, onto target_id : String) : Nil
            super(reveal(id), onto: reveal(target_id))
        end

        def type(id : String, text : String) : Nil
            super(reveal(id), text)
        end

        def press(chord : String, on id : String? = nil) : Nil
            super(chord, on: id.try { |target| reveal(target) })
        end

        def hover(id : String) : Nil
            super(reveal(id))
        end

        def wheel(id : String, notches : Float64, ctrl : Bool = false, shift : Bool = false) : Nil
            super(reveal(id), notches, ctrl, shift)
        end

        def focus_cell(matrix_id : String, row : Int32, col : Int32) : Nil
            super(reveal(matrix_id), row, col)
        end

        def click_cell(matrix_id : String, row : Int32, col : Int32) : Nil
            super(reveal(matrix_id), row, col)
        end

        def double_click_cell(matrix_id : String, row : Int32, col : Int32) : Nil
            super(reveal(matrix_id), row, col)
        end

        def right_click_cell(matrix_id : String, row : Int32, col : Int32) : Nil
            super(reveal(matrix_id), row, col)
        end

        def drag_cell(matrix_id : String, row : Int32, col : Int32, onto : {String, Int32, Int32}) : Nil
            super(reveal(matrix_id), row, col, onto: {reveal(onto[0]), onto[1], onto[2]})
        end

        # THE REVEAL: while something up the target's chain keeps it hidden, the outermost such container is opened
        # through its own handle; each click may rebuild the tree, so the chain is read afresh after it. Returns `id`.
        def reveal(id : String) : String
            opened = [] of String
            while hidden = outermost_hidden(find(id))
                handle = handle_of(*hidden, id)
                raise ArgumentError.new("clicking \"#{handle}\" did not reveal \"#{id}\"") if opened.includes?(handle)
                opened << handle
                click(handle)
            end
            id
        end

        # The outermost {container, child} of `widget`'s chain where the container keeps the child hidden
        private def outermost_hidden(widget : CrymbleUI::Widget) : {CrymbleUI::Widget, CrymbleUI::Widget}?
            found = nil
            node = widget
            while up = node.acts_within
                parent = node.parent
                found = {parent, node} if parent && !parent.shows?(node)
                node = up
            end
            found
        end

        # The id of what a user clicks to make `container` show `child`: a section's header, a page's tab
        private def handle_of(container : CrymbleUI::Widget, child : CrymbleUI::Widget, id : String) : String
            own = container.id || raise ArgumentError.new("\"#{id}\" is hidden by a #{container.class.name} with no id")
            case container
            when CrymbleUI::TreeNode then "#{own}_header"
            when CrymbleUI::Tabs     then "#{own}_tab_#{container.pages.index!(&.same?(child))}"
            else
                raise ArgumentError.new("\"#{id}\" is hidden by #{container.class.name} \"#{own}\", which has no handle known here")
            end
        end
    end

    # One inward hop of a name path: the referencing table and its field that points back.
    record Inward, table : String, via : String do
        def to_s(io : IO) : Nil
            io << "inward(" << table.inspect << ", via: " << via.inspect << ")"
        end
    end

    alias Segment = String | Inward

    getter ui : Driver
    delegate click, right_click, drag, type, press, keys, text, present?, enabled?, checked?, focused_id,
        find, advance, hover, renderer, to: @ui

    # Drive this app. A spec that built its app with Fixtures keeps its renderer size here, and reads
    # `ui.renderer` - never a second renderer on one app: a spec that settled the app with its own renderer passes it.
    def initialize(@app : EmbraceApp, width : Int32 = 1400, height : Int32 = 1000,
                   renderer : CrymbleUI::Testing::TestRenderer? = nil)
        @ui = Driver.new(@app, width, height, renderer)
    end

    def app : EmbraceApp
        @app
    end

    # === Starting points ===

    # The app as it starts: its opening document, nothing unsaved.
    def self.start : EmbraceUI
        new(EmbraceApp.new)
    end

    # An app with these tables (TableReader text; a referenced table comes first), one Shape on
    # `open` - the first table unless named (Fixtures.app).
    def self.tables(text : String, open : String? = nil) : EmbraceUI
        new(Fixtures.app(text, open: open)[0])
    end

    # The open Shape showing this table (the only one - with several, use app.shapes).
    def shape(table : String) : ShapeState
        on = @app.shapes.select { |s| table_of(s) == table }
        return on.first if on.size == 1
        raise ArgumentError.new("#{on.size} Shapes show '#{table}'; open: #{@app.shapes.map(&.display_title).join("; ")}")
    end

    private def table_of(shape : ShapeState) : String?
        shape.table_lid.try { |lid| @app.persistency.display_name(lid) }
    end

    # === Menus, context menus, dialogs ===

    # A main-menu item: menu(:file_load), menu(:view_new_shape) (doc/modules/07-app.md, mi_*).
    def menu(item : Symbol) : Nil
        act("mi_#{item}", "no menu item :#{item}")
    end

    # A Shape's menu item: shape_menu(shape, :commit), (:copy_tsv), (:add_record), ...
    def shape_menu(shape : ShapeState, item : Symbol) : Nil
        act("mi_#{item}_#{shape.id}", "Shape '#{table_of(shape)}' has no menu item :#{item}")
    end

    # The open context menu's entry for this action (rename_field, delete_table, cut_cell, ...).
    def context_menu(action : Symbol) : Nil
        raise ArgumentError.new("no context menu is open (asked for :#{action})") unless @ui.present?("context_menu")
        return @ui.click("ctx_#{action}") if @ui.present?("ctx_#{action}")
        offered = @ui.find("context_menu").find_all { |w| w.id.try(&.starts_with?("ctx_")) || false }
            .compact_map(&.id).map(&.lchop("ctx_"))
        raise ArgumentError.new("the open context menu has no :#{action}; it offers: #{offered.join(", ")}")
    end

    # Close the open context menu, as Escape does. Needed before opening another one: a menu opens
    # at the clicked row, so the next row's centre can lie inside it - a real click would land on the
    # menu there, and an act by id (no hit test) does not dismiss it.
    def close_menu : Nil
        @ui.press("Escape")
        raise ArgumentError.new("the context menu is still open after Escape") if @ui.present?("context_menu")
    end

    DIALOG_KINDS = {load: "dirbrowser_", save_as: "dirbrowser_", rename: "creator_", create: "creator_",
                    import: "importtable_", add_field: "addfield_", factor_out: "factorout_"}

    # A rename and a create are both a Creator: the user tells them apart by the "Old name: ..." row only a rename shows.
    CREATOR_KINDS = {rename: true, create: false}

    # The one open dialog of this kind - load, save_as, rename, create, import, add_field, factor_out.
    def dialog(kind : Symbol, & : Dialog ->) : Nil
        prefix = DIALOG_KINDS[kind]? || raise ArgumentError.new("no dialog kind :#{kind}; kinds: #{DIALOG_KINDS.keys.join(", ")}")
        widget = begin
            @ui.only(prefix)
        rescue ex : ArgumentError
            raise ArgumentError.new("no single :#{kind} dialog is open (#{ex.message})")
        end
        id = widget.id.not_nil!
        if (rename = CREATOR_KINDS[kind]?) && @ui.text(id).includes?("Old name: ") != rename
            raise ArgumentError.new("no single :#{kind} dialog is open (the open #{prefix} dialog is a #{rename ? "create" : "rename"})")
        end
        yield Dialog.new(@ui, id)
    end

    # A dialog's parts by name: d.type(:name, "x"), d.click(:ok), d.press(:name, "Enter"), d.open_file("sub/x.embrace").
    class Dialog
        # The dialog's panel id
        getter id : String

        def initialize(@ui : EmbraceUI::Driver, @id : String)
        end

        def click(part : Symbol) : Nil
            @ui.click("#{@id}_#{part}")
        end

        # Type at the end of what the field holds.
        def type(part : Symbol, text : String) : Nil
            @ui.type("#{@id}_#{part}", text)
        end

        # Replace what the field holds, as a user does: select all, then type.
        def fill(part : Symbol, text : String) : Nil
            @ui.press("Ctrl+A", on: "#{@id}_#{part}")
            @ui.type("#{@id}_#{part}", text)
        end

        # A key chord with the keyboard on one of its parts: d.press(:name, "Enter").
        def press(name : Symbol, chord : String) : Nil
            @ui.press(chord, on: part(name))
        end

        # A part's widget id, for reading it: ui.ui.text(d.part(:name)).
        def part(name : Symbol) : String
            "#{@id}_#{name}"
        end

        def open_file(path : String) : Nil
            @ui.open_file("#{@id}_files", path)
        end
    end

    # === Questions - an Ok / Cancel panel: delete, overwrite, unsaved changes ===

    # The open questions' titles, front first.
    def questions : Array(String)
        question_panels.map(&.title)
    end

    # The one open question whose title contains `text` (raises on none or several).
    def question(text : String) : CrymbleUI::WindowPanel
        found = question_panels.select(&.title.includes?(text))
        return found.first if found.size == 1
        raise ArgumentError.new("#{found.empty? ? "no" : found.size} question(s) with \"#{text}\"; open: #{questions.inspect}")
    end

    # Answer that question as a user does: brought forward first, then its button.
    def answer(text : String, button : Symbol) : Nil
        bring_forward(text)
        @ui.click(question_button(text, button))
    end

    # Bring that question to the front as a user can: by its title bar, or - all of it covered (a question asked
    # from a Shape is behind it once the Shape is used again) - by Ctrl+Tab. Raises when neither reaches it.
    def bring_forward(text : String) : Nil
        bring_panel_forward(question(text).id.not_nil!, "the question \"#{text}\"")
    end

    # Bring that dialog to the front, the same way.
    def bring_forward(dialog : Dialog) : Nil
        bring_panel_forward(dialog.id, "the dialog #{dialog.id}")
    end

    private def bring_panel_forward(id : String, what : String) : Nil
        begin
            @ui.press_title(id)
        rescue ArgumentError
            @app.root.not_nil!.find_all_panels.size.times do
                break if @app.root.not_nil!.find_topmost_panel.try(&.id) == id
                @ui.press("Ctrl+Tab")
            end
        end
        front = @app.root.not_nil!.find_topmost_panel.try(&.id)
        raise ArgumentError.new("could not bring #{what} forward (front: #{front})") unless front == id
    end

    # A question's :ok / :cancel button id - to compare with focused_id.
    def question_button(text : String, button : Symbol) : String
        label = {ok: "Ok", cancel: "Cancel"}[button]? || raise ArgumentError.new("a question has :ok and :cancel, not :#{button}")
        question(text).find_all { |w| w.is_a?(CrymbleUI::Button) && w.label == label }.first.id.not_nil!
    end

    private def question_panels : Array(CrymbleUI::WindowPanel)
        @app.root.not_nil!.find_all_panels
            .reject(&.closed)
            .select { |panel| %w(Ok Cancel).all? { |label| panel.find_all { |w| w.is_a?(CrymbleUI::Button) && w.label == label }.size == 1 } }
            .select { |panel| panel.find_all { |w| w.focusable? && !w.is_a?(CrymbleUI::Button) }.empty? } # buttons only
            .sort_by { |panel| -panel.z_index }
    end

    # Ask to delete a field / a table, from the Shape's configurator - the question stays open.
    def ask_delete_field(shape : ShapeState, *path : Segment) : Nil
        right_click configurator_field(shape, *path)
        context_menu :delete_field
    end

    def ask_delete_table(shape : ShapeState, table : String) : Nil
        right_click configurator_table(shape, table)
        context_menu :delete_table
    end

    # A new Factor out dialog on the field, its target picked: table, then field (both combos filter as typed).
    def factor_out(shape : ShapeState, table : String, field : String, to_table : String, to_field : String) : Dialog
        before = panel_ids.select(&.starts_with?("factorout_"))
        right_click configurator_field(shape, table, field)
        context_menu :factor_out
        id = panel_ids.find { |i| i.starts_with?("factorout_") && !before.includes?(i) }
        dialog = Dialog.new(@ui, id || raise ArgumentError.new("no new Factor out dialog opened"))
        dialog.type :table, to_table
        @ui.press("Enter")
        dialog.type :field, to_field
        @ui.press("Enter")
        raise ArgumentError.new("Factor out has no target picked") unless @ui.enabled?(dialog.part(:ok)) # precondition
        dialog
    end

    # === Panels - where they lie and which is in front ===

    # An open panel by id (a dialog's, a question's, a Shape's).
    def panel(id : String) : CrymbleUI::WindowPanel
        @app.root.not_nil!.find_all_panels.find { |p| p.id == id && !p.closed } ||
            raise ArgumentError.new("no open panel \"#{id}\"; open: #{panel_ids.inspect}")
    end

    # The panel in front.
    def front : String?
        @app.root.not_nil!.find_topmost_panel.try(&.id)
    end

    # `older` is reached by its title bar while `newer` is open in front of it: pressed there, it comes to the front,
    # and `newer` stays open.
    def reachable_under(older : String, newer : String) : Nil
        raise ArgumentError.new("precondition: \"#{newer}\" in front, not \"#{front}\"") unless front == newer
        @ui.press_title older
        raise ArgumentError.new("\"#{older}\" pressed by its title bar, but \"#{front}\" is in front") unless front == older
        panel(newer)
    end

    private def panel_ids : Array(String)
        @app.root.not_nil!.find_all_panels.reject(&.closed).compact_map(&.id)
    end

    # === The configurator (by name path) ===

    # A configurator row's handle - right-click it for its context menu.
    def configurator_field(shape : ShapeState, *path : Segment) : String
        "cfg_name_#{shape.id}_#{key(shape, path)}"
    end

    def configurator_table(shape : ShapeState, *path : Segment) : String
        configurator_field(shape, *path)
    end

    # A configurator row's selection box - for a key pressed on it (Space).
    def configurator_select_box(shape : ShapeState, *path : Segment) : String
        "cfg_sel_#{shape.id}_#{key(shape, path)}"
    end

    # Tick or untick a configurator row's selection box.
    def select_field(shape : ShapeState, *path : Segment) : Nil
        @ui.click(configurator_select_box(shape, *path))
    end

    # Whether a configurator row's selection box is ticked - read from the box the user sees.
    def configurator_selected?(shape : ShapeState, *path : Segment) : Bool
        @ui.checked?(configurator_select_box(shape, *path))
    end

    def expand(shape : ShapeState, *path : Segment) : Nil
        @ui.click("cfg_links_#{shape.id}_#{key(shape, path)}")
    end

    # A reference field's arrow in a referenced table: ► outward, ◄ back to the table above.
    def configurator_arrow(shape : ShapeState, *path : Segment) : String
        "cfg_exp_#{shape.id}_#{key(shape, path)}"
    end

    # A configurator row to drag, and one to drop onto (moving or merging fields).
    def configurator_drag(shape : ShapeState, *path : Segment) : String
        "cfg_drag_#{shape.id}_#{key(shape, path)}"
    end

    def configurator_drop(shape : ShapeState, *path : Segment) : String
        "cfg_dz_#{shape.id}_#{key(shape, path)}"
    end

    # === The fieldlist ===

    # A field in the fieldlist - drag it onto a zone.
    def fieldlist_field(shape : ShapeState, *path : Segment) : String
        "fl_drag_#{shape.id}_#{key(shape, path)}"
    end

    {% for section in %w(columns rows aggregates unused) %}
        # The {{section.id}} section's drop zone at `level` (counted from 1, as the hover text shows it).
        def {{section.id}}_zone(shape : ShapeState, level : Int32 = 1) : String
            "fl_zone_#{shape.id}_{{section.id}}_#{level}"
        end
    {% end %}

    # The zone that opens a new level: the fieldlist always draws one empty level below the used ones
    # (a new line, for Aggregates), so it is the last zone of the section. Unused has one level only.
    {% for section in %w(columns rows aggregates) %}
        def new_{{section.id}}_level(shape : ShapeState) : String
            {{section.id}}_zone(shape, last_level(shape, "{{section.id}}"))
        end
    {% end %}

    # Which section and level (from 1) show the field - read from the widgets on screen:
    # fieldlist_section(shape, "People", "City") # => {:rows, 1}
    def fieldlist_section(shape : ShapeState, *path : Segment) : {Symbol, Int32}
        field = @ui.find("fl_field_#{shape.id}_#{key(shape, path)}")
        prefix = "fl_section_#{shape.id}_"
        current = field.parent
        while current
            if (id = current.id) && id.starts_with?(prefix)
                section, level = id.lchop(prefix).split('_')
                return {section_symbol(section), level.to_i}
            end
            current = current.parent
        end
        raise ArgumentError.new("#{describe(path)} is shown in no fieldlist section")
    end

    # === Grid cells (the detail layout: one record per row) ===

    # Type into the cell of the record with this Rank and this field, and commit it with Enter.
    def type_into_cell(shape : ShapeState, rank : Int32, field : String | Tuple, text : String) : Nil
        type_in_cell(shape, rank, field, text)
        @ui.press("Enter", on: grid(shape))
    end

    # Rest the mouse on the cell of the record with this Rank and this field: the app's real hover path
    # (App#update_hover) at the centre of the cell's widget, as crymble-ui's Driver#hover hovers a widget - which
    # refuses a grid, since a grid hovers by position. The pointer then stays there until a later act that moves the mouse (a Driver hover, a click, a drag) takes it elsewhere.
    # Raises when the cell is out of view or something else sits on top of it.
    def hover_cell(shape : ShapeState, rank : Int32, field : String | Tuple) : Nil
        r, c = cell(shape, rank, field)
        rest_on(grid(shape), {r, c}, "Shape '#{table_of(shape)}'")
    end

    # Rest the mouse, as hover_cell does, on the cell (row, col) of a grid that is not a Shape's - a dialog's file
    # list: d.part(:files). At the cell's centre, or at `at`, a point the cell's widget covers.
    def hover_grid_cell(grid_id : String, row : Int32, col : Int32, at : CrymbleUI::Vec2? = nil) : Nil
        rest_on(grid_id, {row, col}, "grid \"#{grid_id}\"", at)
    end

    private def rest_on(grid_id : String, rc : {Int32, Int32}, what : String, at : CrymbleUI::Vec2? = nil) : Nil
        vm = find(grid_id).as(CrymbleUI::VirtualMatrix)
        shown = vm.widget_showing(rc) || raise ArgumentError.new("#{what} does not show cell #{rc[0]},#{rc[1]}")
        bounds = shown.viewport_bounds
        if at && !bounds.contains_point(at)
            raise ArgumentError.new("#{at} lies outside cell #{rc[0]},#{rc[1]} of #{what} (#{bounds})")
        end
        at ||= bounds.center
        node = @app.root.try(&.hit_test(at))
        while node && !node.same?(vm)
            node = node.parent
        end
        raise ArgumentError.new("cell #{rc[0]},#{rc[1]} of #{what} is covered at #{at}") unless node
        @pointer = at
        @app.update_hover(at)
        @ui.settle
    end

    # Where hover_cell (or hover_grid_cell) left the mouse resting. Only they set it: the app keeps its own last mouse
    # position private, so a later act that moves the mouse - a Driver hover, a click or a drag - leaves this point
    # behind, and cell_under_pointer answers for where hover_cell put the mouse, not for where it is.
    @pointer : CrymbleUI::Vec2? = nil

    # The record's cell, as {Rank, field}, that the Shape's grid DRAWS under the resting mouse (hover_cell) - read
    # from where its cells are drawn now, so after a change of the grid it is the cell that moved under the mouse,
    # whatever the columns' widths; nil where the grid draws no cell there. The grid may lie behind another panel.
    # Valid while the mouse rests where hover_cell left it: only keys and the clock since (see @pointer).
    def cell_under_pointer(shape : ShapeState) : {Int32, String}?
        at = @pointer || raise ArgumentError.new("the mouse rests on no cell yet - hover_cell first")
        vm = find(grid(shape)).as(CrymbleUI::VirtualMatrix)
        vm.active_cells.each { |(r, c), drawn| return record_cell(shape, r, c) if drawn.viewport_bounds.contains_point(at) }
        nil
    end

    # What the grid shows in that cell.
    def cell_text(shape : ShapeState, rank : Int32, field : String | Tuple) : String
        r, c = cell(shape, rank, field)
        @ui.cell_text(grid(shape), r, c)
    end

    # Drag the record's cell in this field onto the row of the record with Rank `onto_rank` (a move
    # reorders the records).
    def drag_cell(shape : ShapeState, rank : Int32, field : String | Tuple, onto_rank : Int32) : Nil
        drag(shape, cell(shape, rank, field), cell(shape, onto_rank, field))
    end

    # Ctrl+X on the record's cell in this field: the cell is marked, to be moved by a paste.
    def cut_cell(shape : ShapeState, rank : Int32, field : String | Tuple) : Nil
        on_cell(shape, rank, field) { @ui.press("Ctrl+X", on: grid(shape)) }
    end

    # Ctrl+V on the record's cell in this field: the cut cell moves here.
    def paste_cell(shape : ShapeState, rank : Int32, field : String | Tuple) : Nil
        on_cell(shape, rank, field) { @ui.press("Ctrl+V", on: grid(shape)) }
    end

    # A key or chord on the Shape's grid, at its cursor cell.
    def press_in_grid(shape : ShapeState, chord : String) : Nil
        @ui.press(chord, on: grid(shape))
    end

    # Text typed into the Shape's grid, at its cursor cell - an edit begun, nothing committed.
    def type_in_grid(shape : ShapeState, text : String) : Nil
        @ui.type(grid(shape), text)
    end

    # The grid's cursor on the `part`-th grid cell of the header showing `text` - a header spanning several
    # rows or columns has one part per cell it spans, the first its top-left.
    def focus_header_part(shape : ShapeState, text : String, part : Int32) : Nil
        rows, cols = shape.matrix_adapter.not_nil!.size
        parts = (0...rows).flat_map { |r| (0...cols).map { |c| {r, c} } }.select do |rc|
            shape.matrix_adapter.not_nil!.cell_get_header_info(rc) && shown(shape, rc[0], rc[1]) == text
        end
        r, c = parts[part]? || raise ArgumentError.new("the header #{text.inspect} has #{parts.size} parts in Shape '#{table_of(shape)}'")
        @ui.focus_cell(grid(shape), r, c)
    end

    # The header the cut marker is on, by its text - nil when no header is marked.
    def cut_marked_header(shape : ShapeState) : String?
        vm = @ui.find(grid(shape)).as(CrymbleUI::VirtualMatrix)
        return nil if vm.drag_source_provisional?
        cell = vm.drag_source_cell || return nil
        pivot_view(shape).headers.find { |top, _| top == cell }.try(&.[1])
    end

    # Put the grid's cursor on the record's cell (focused, brought into view) - nothing else.
    def focus_cell(shape : ShapeState, rank : Int32, field : String | Tuple) : Nil
        on_cell(shape, rank, field) { }
    end

    # Right-click the record's cell: its context menu opens (then `context_menu :action`).
    def context_menu_on(shape : ShapeState, rank : Int32, field : String | Tuple) : Nil
        r, c = cell(shape, rank, field)
        @ui.right_click_cell(grid(shape), r, c)
    end

    # Click the record's cell, as the mouse does.
    def click_cell(shape : ShapeState, rank : Int32, field : String | Tuple) : Nil
        r, c = cell(shape, rank, field)
        @ui.click_cell(grid(shape), r, c)
    end

    # Delete on the record's cell (the record goes), as the Delete key does on a cell nothing is typed in.
    def delete_record(shape : ShapeState, rank : Int32, field : String | Tuple) : Nil
        on_cell(shape, rank, field) { @ui.press("Delete", on: grid(shape)) }
    end

    # Press a key or chord on the record's cell (Enter, Escape, Ctrl+T, ...).
    def press_on_cell(shape : ShapeState, rank : Int32, field : String | Tuple, chord : String) : Nil
        on_cell(shape, rank, field) { @ui.press(chord, on: grid(shape)) }
    end

    # Drag the record's cell onto another Shape's record cell - its centre, where a drop lands; refused as the
    # Driver refuses (covered, off screen, or the grid does not take it).
    def drag_cell(shape : ShapeState, rank : Int32, field : String | Tuple, *, onto other : ShapeState,
                  onto_rank : Int32, onto_field : String | Tuple) : Nil
        from, to = cell(shape, rank, field), cell(other, onto_rank, onto_field)
        @ui.drag_cell(grid(shape), from[0], from[1], onto: {grid(other), to[0], to[1]})
    end

    # Move the Shape's panel by (dx, dy): a real drag of its title bar.
    def move_panel(shape : ShapeState, dx : Float64, dy : Float64) : Nil
        panel = @ui.find(shape.id).as(CrymbleUI::WindowPanel)
        at = panel.viewport_bounds
        x, y = at.x + 60.0, at.y + panel.title_bar_height / 2 # in the title bar, clear of its left-hand buttons
        @ui.renderer.simulate_drag(x, y, x + dx, y + dy)
        @ui.settle
    end

    # Drag the record's cell off every grid and let go over nothing: a drag that drops nowhere.
    def drag_away(shape : ShapeState, rank : Int32, field : String | Tuple) : Nil
        r, c = cell(shape, rank, field)
        @ui.focus_cell(grid(shape), r, c)
        from = @ui.find(grid(shape)).as(CrymbleUI::VirtualMatrix).active_cells[{r, c}].viewport_bounds.center
        @ui.renderer.simulate_drag(from.x, from.y, @ui.renderer.backend.width - 4.0, @ui.renderer.backend.height - 4.0)
        @ui.settle
    end

    # Insert on the record's cell (a new record there), as the Insert key does.
    def insert_record(shape : ShapeState, rank : Int32, field : String | Tuple) : Nil
        on_cell(shape, rank, field) { @ui.press("Insert", on: grid(shape)) }
    end

    # Type into the cell WITHOUT committing - the editor stays open. Reading a cell's text afterwards moves
    # the cursor (and so commits); read the cut marker (cut_marked) first.
    def type_in_cell(shape : ShapeState, rank : Int32, field : String | Tuple, text : String) : Nil
        on_cell(shape, rank, field) { type_in_grid(shape, text) }
    end

    # The cell the cut marker is on, as {Rank, field} - nil when no cell is marked. Read from the grid:
    # the committed (non-provisional) drag source its overlay draws. (The grid's state, not the drawn
    # pixels: a cancel that forgot to repaint the overlay would not show here.)
    def cut_marked(shape : ShapeState) : {Int32, String}?
        vm = @ui.find(grid(shape)).as(CrymbleUI::VirtualMatrix)
        return nil if vm.drag_source_provisional?
        vm.drag_source_cell.try { |(r, c)| record_cell(shape, r, c) }
    end

    # === Grid cells (a pivot) ===
    #
    # A pivot's data cell is named by ALL the header texts in its row and in its column, as displayed,
    # outermost first - an aggregate's name header included whenever the grid shows one; a header
    # spanning several rows or columns counts once:
    #     ui.pivot_text(shape, rows: ["A"], cols: ["Al"])    Group A, Name Al

    record PivotCell, rows : Array(String), cols : Array(String) do
        def to_s(io : IO) : Nil
            io << "rows: " << rows << ", cols: " << cols
        end
    end

    # Drag one pivot cell onto another.
    def drag_cell(shape : ShapeState, rows : Array(String), cols : Array(String),
                  onto_rows : Array(String), onto_cols : Array(String)) : Nil
        drag(shape, pivot_cell(shape, PivotCell.new(rows, cols)), pivot_cell(shape, PivotCell.new(onto_rows, onto_cols)))
    end

    # Drag one pivot cell onto the header cell showing `onto_header`.
    def drag_cell(shape : ShapeState, rows : Array(String), cols : Array(String), onto_header : String) : Nil
        headers = pivot_view(shape).headers
        to = one(shape, headers.select { |_, text| text == onto_header }, "header", onto_header.inspect, "Headers") do
            headers.map { |_, text| text.inspect }.uniq
        end
        drag(shape, pivot_cell(shape, PivotCell.new(rows, cols)), to[0])
    end

    # What the grid shows in that pivot cell.
    def pivot_text(shape : ShapeState, rows : Array(String), cols : Array(String)) : String
        r, c = pivot_cell(shape, PivotCell.new(rows, cols))
        @ui.cell_text(grid(shape), r, c)
    end

    # A pivot cell named by its row headers and its column's field - for aggregate columns, which carry no header
    # when no field is on the column axis. An empty intersection has no Rank header yet - one row header fewer:
    #     ui.pivot_text(shape, ["b1", "Bob"], field: "feedback")       # empty; a record typed there: ["b1", "Bob", "4"]
    def pivot_text(shape : ShapeState, rows : Array(String), *, field : String | Tuple) : String
        r, c = pivot_cell(shape, rows, field)
        @ui.cell_text(grid(shape), r, c)
    end

    # Click that pivot cell, as the mouse does - the grid's cursor and the keyboard land there.
    def click_pivot_cell(shape : ShapeState, rows : Array(String), field : String | Tuple) : Nil
        r, c = pivot_cell(shape, rows, field)
        @ui.click_cell(grid(shape), r, c)
    end

    # Type into the pivot cell named by its row and column headers, as type_into_pivot_cell below does.
    def type_into_pivot_cell(shape : ShapeState, *, rows : Array(String), cols : Array(String), text : String) : Nil
        type_at(shape, pivot_cell(shape, PivotCell.new(rows, cols)), text)
    end

    # Type into that pivot cell as a user does: a real click on it, the keys to whatever then holds the keyboard
    # (never focused by the harness), and Enter.
    def type_into_pivot_cell(shape : ShapeState, rows : Array(String), field : String | Tuple, text : String) : Nil
        type_at(shape, pivot_cell(shape, rows, field), text)
    end

    private def type_at(shape : ShapeState, at : {Int32, Int32}, text : String) : Nil
        @ui.click_cell(grid(shape), at[0], at[1])
        @ui.type(text)
        @ui.press("Enter")
    end

    # Where the grid's cursor is: {Rank, field} in the detail layout, else a PivotCell. Read it before
    # a cell's text - reading one brings that cell into view, cursor and all.
    # In the detail layout it names fields of the Shape's own table, the form cell_text takes back.
    def cursor_cell(shape : ShapeState) : {Int32, String} | PivotCell
        at = @ui.cursor(grid(shape))
        unless shape.detail_layout?
            return pivot_view(shape).cells.find { |rc, _| rc == at }.try(&.[1]) ||
                   raise ArgumentError.new("the cursor is on a header cell of Shape '#{table_of(shape)}'")
        end
        record_cell(shape, at[0], at[1])
    end

    # === History ===

    # One commit back (:back, the "<" button) or forward (:forward, ">") in the Shape's history.
    def history(shape : ShapeState, step : Symbol) : Nil
        case step
        when :back    then act("hist_back_#{shape.id}", "Shape '#{table_of(shape)}' shows no history buttons")
        when :forward then act("hist_fwd_#{shape.id}", "Shape '#{table_of(shape)}' shows no history buttons")
        else               raise ArgumentError.new("a history step is :back or :forward, not :#{step}")
        end
    end

    # === Arrangement ===

    # The field list arranged - rows, columns and aggregates, as dragging the fields there does - and the grid
    # refreshed.
    def arrange(shape : ShapeState, rows : Array(String), columns = [] of String, aggregates = [] of String) : Nil
        Fixtures.pivot(shape, rows, columns, aggregates)
        Fixtures.refresh(@app, renderer, shape)
    end

    # === Filters ===
    # A filter is named by its column, as the Filter section names it: "Age", "Home ► Cities:Country". Every act opens
    # the Filter section first when it is closed.

    # "Add filter: <field>" clicked: a filter on the field with every value ticked.
    def add_filter(shape : ShapeState, field : String) : Nil
        buttons = filter_widgets(shape, "filter_add_").select { |w| w.is_a?(CrymbleUI::Button) && w.as(CrymbleUI::Button).text == field }
        one(shape, buttons, "\"Add filter:\" button", field.inspect, "The Filter section offers") do
            filter_widgets(shape, "filter_add_").compact_map { |w| w.as?(CrymbleUI::Button).try(&.text) }
        end.tap { |button| @ui.click(button.id.not_nil!) }
    end

    # A filter's checkbox for the value showing this text ("Graz", "(empty)") clicked: ticked if it was not, else
    # unticked.
    def toggle_filter_value(shape : ShapeState, field : String, shown : String) : Nil
        boxes = value_boxes(shape, field)
        one(shape, boxes.select(&.text.starts_with?("#{shown} (")), "filter value", shown.inspect, "The filter on #{field} lists") do
            boxes.map(&.text)
        end.tap { |box| @ui.click(box.id.not_nil!) }
    end

    # A filter's "all" box clicked: unticks every value it lists when all are ticked, else ticks them all.
    def toggle_filter_all(shape : ShapeState, field : String) : Nil
        @ui.click(filter_part(shape, field, "filter_all_"))
    end

    # Text typed into a filter's search box, as a user types it; the boxes narrow once typing pauses (the debounce).
    def search_filter(shape : ShapeState, field : String, text : String) : Nil
        @ui.type(filter_part(shape, field, "filter_search_"), text)
        @ui.advance(1.0)
    end

    # Every value box of a filter, as the Filter section shows it: {label, ticked} in the order listed. Their number is
    # checked against the "all (n)" box's count, so a section that lists nothing cannot pass for one with no values.
    def filter_boxes(shape : ShapeState, field : String) : Array({String, Bool})
        boxes = value_boxes(shape, field).map { |box| {box.text, @ui.checked?(box.id.not_nil!)} }
        all = @ui.text(filter_part(shape, field, "filter_all_"))
        listed = all[/\Aall \((\d+)/, 1].to_i
        raise ArgumentError.new("the filter on #{field} counts #{listed} values (#{all.inspect}) but lists #{boxes.size}") unless listed == boxes.size
        boxes
    end

    private def value_boxes(shape : ShapeState, field : String) : Array(CrymbleUI::Checkbox)
        filter_row(shape, field).find_all { |w| w.is_a?(CrymbleUI::Checkbox) && (w.id.try(&.starts_with?("filter_value_")) || false) }
            .map(&.as(CrymbleUI::Checkbox))
    end

    # The text a filter's search box shows.
    def filter_search_text(shape : ShapeState, field : String) : String
        @ui.text(filter_part(shape, field, "filter_search_"))
    end

    # The fields the Filter section shows a filter on, in its order - read from each filter's remove button.
    def filters(shape : ShapeState) : Array(String)
        filter_widgets(shape, "filter_remove_").compact_map { |w| w.as?(CrymbleUI::Button).try(&.text[/\Aremove “(.*)” filter\z/, 1]?) }
    end

    # The plain texts the Filter section shows, in tree order: "Add filter:", and "(no filters — all rows visible)"
    # while it lists no filter.
    def filter_notes(shape : ShapeState) : Array(String)
        @ui.find("filter_#{shape.id}").find_all { |w| w.is_a?(CrymbleUI::Text) }.map(&.as(CrymbleUI::Text).text)
    end

    # Whether the Filter section offers "Clear all".
    def clear_all_offered?(shape : ShapeState) : Bool
        !filter_widgets(shape, "filter_clear_").empty?
    end

    # A filter's row in the Filter section: the one its remove button names the field in; raises naming the filters
    # there are. Found by what the user reads, so no column number of the app's decides which filter a spec acts on.
    private def filter_row(shape : ShapeState, field : String) : CrymbleUI::Widget
        rows = filter_widgets(shape, "filter_row_").select do |row|
            row.find_all { |w| w.as?(CrymbleUI::Button).try(&.text.==("remove “#{field}” filter")) || false }.size == 1
        end
        return rows.first if rows.size == 1
        present = filters(shape)
        raise ArgumentError.new("Shape '#{table_of(shape)}' has no filter on #{field}; filters: #{present.empty? ? "none" : present.join(", ")}")
    end

    # The id of a filter row's part: its "all" box, its search box.
    private def filter_part(shape : ShapeState, field : String, prefix : String) : String
        parts = filter_row(shape, field).find_all { |w| w.id.try(&.starts_with?(prefix)) || false }
        one(shape, parts, prefix, field, "The filter's parts") { parts.compact_map(&.id) }.id.not_nil!
    end

    # The Filter section's widgets of the Shape whose id starts so, in tree order.
    private def filter_widgets(shape : ShapeState, prefix : String) : Array(CrymbleUI::Widget)
        @app.find_all { |w| (id = w.id) && id.starts_with?(prefix) && id.ends_with?("_#{shape.id}") || false }
    end

    # === What the user sees of the document ===

    # What Save writes, canonical: the document's JSON with its keys sorted and its empty objects dropped - a first
    # read of a never-written cell adds an empty entry to the store's maps, and that is no change of the document.
    def saved_document : String
        path = File.tempname("embrace_ui", ".embrace")
        @app.save_document(path) || raise ArgumentError.new("Save failed: #{status}")
        json = File.open(path) { |f| Compress::Zlib::Reader.open(f, &.gets_to_end) }
        canonical(JSON.parse(json)).to_json
    ensure
        path.try { |p| File.delete?(p) }
    end

    private def canonical(any : JSON::Any) : JSON::Any?
        if hash = any.as_h?
            kept = hash.keys.sort.compact_map { |k| canonical(hash[k]).try { |v| {k, v} } }.to_h
            kept.empty? ? nil : JSON::Any.new(kept)
        elsif array = any.as_a?
            JSON::Any.new(array.map { |v| canonical(v) || JSON::Any.new({} of String => JSON::Any) })
        else
            any
        end
    end

    # What Save writes, but the global id each LID gets at random ("y"): what two apps given the same gestures write
    # alike - the oracle comparing one app's document with another's.
    def saved_data : Hash(String, JSON::Any)
        JSON.parse(saved_document).as_h.reject("y")
    end

    # The window's title as the app builds it now (a save renames it and clears its unsaved "*" at the next rebuild).
    def window_title : String
        @app.request_rebuild
        @ui.settle
        @app.root.as(CrymbleUI::Window).title
    end

    # A Shape's grid as Edit > Copy as TSV puts it on the clipboard.
    def copied(shape : ShapeState) : String
        shape_menu(shape, :copy_tsv)
        CrymbleUI::Widget.clipboard.text.to_s
    end

    # A Shape's position in its history, as its History section shows it ("2/2 (open)").
    def history_position(shape : ShapeState) : String
        @ui.text("hist_pos_#{shape.id}")
    end

    # An act the app refuses: its exception reaches the status bar, as real input's does, and must
    # match `message` (crymble-ui Driver#expect_reported).
    def expect_reported(message : Regex | String, &) : Nil
        @ui.expect_reported(message) { yield }
    end

    # The status bar's text.
    def status : String
        @ui.text("statusbar")
    end

    # === Resolution ===

    # The configurator row a name path names, as its key; raises listing the valid paths.
    private def key(shape : ShapeState, path) : String
        segments = path.to_a.map(&.as(Segment))
        all = named_rows(shape)
        one(shape, all.select { |row_path, _| row_path == segments }, "configurator row", describe(segments), "Valid paths") do
            all.map { |row_path, _| row_path.map(&.to_s).join(", ") }
        end[1]
    end

    # The one match, else an ArgumentError saying there is none or how many, listing what there is -
    # the listing built only then.
    private def one(shape : ShapeState, matches : Array(T), what : String, name : String, title : String,
                    & : -> Array(String)) : T forall T
        return matches.first if matches.size == 1
        reason = matches.empty? ? "no #{what}" : "#{matches.size} #{what}s"
        raise ArgumentError.new("#{reason} #{name} in Shape '#{table_of(shape)}'. #{title}:\n  " + yield.join("\n  "))
    end

    # Every configurator row of the Shape as {name path, key}, in tree order.
    private def named_rows(shape : ShapeState) : Array({Array(Segment), String})
        stack = [] of Segment
        Fixtures.tree_rows(shape).map do |node, level|
            stack = stack[0, level]
            stack << segment(shape, node)
            {stack.dup, node.key}
        end
    end

    # A row's name: its label; a table reached through an INWARD reference (VHTreeAdapter#inward_via)
    # also names the referencing field of that table - taken from the tree, not from the ◄ drawn.
    private def segment(shape : ShapeState, node) : Segment
        label = node.get_display_texts[1]
        return label unless via = node.inward_via
        Inward.new(label, shape.persistency.with_context(shape.context) { shape.persistency.display_name(via) })
    end

    # The id of the Shape's grid - to compare with focused_id
    def grid(shape : ShapeState) : String
        "matrix_grid_#{shape.id}"
    end

    # Grid cell {r, c} of the detail layout as {Rank, field of the Shape's own table}.
    private def record_cell(shape : ShapeState, r : Int32, c : Int32) : {Int32, String}
        path = named_rows(shape).find { |_, key| key == shape.cell_key(r, c) }.try(&.[0]) ||
               raise ArgumentError.new("grid cell #{r},#{c} is on no field's column")
        unless path.size == 2 && path[0] == table_of(shape)
            raise ArgumentError.new("grid cell #{r},#{c} is on #{describe(path)}, not a field of the Shape's own table")
        end
        {shape.cell_value(r, columns(shape).index("Rank").not_nil!).as(Int64).to_i32, path[1].to_s}
    end

    # The record's cell in this field, focused (brought into view, the cursor on it), then the act.
    private def on_cell(shape : ShapeState, rank : Int32, field : String | Tuple, &) : Nil
        r, c = cell(shape, rank, field)
        @ui.focus_cell(grid(shape), r, c)
        yield
    end

    private def drag(shape : ShapeState, from : {Int32, Int32}, to : {Int32, Int32}) : Nil
        @ui.drag_cell(grid(shape), from[0], from[1], onto: {grid(shape), to[0], to[1]})
    end

    private def cell(shape : ShapeState, rank : Int32, field : String | Tuple) : {Int32, Int32}
        raise ArgumentError.new("Shape '#{table_of(shape)}' is not in the detail layout (one record per row)") unless shape.detail_layout?
        want = field.is_a?(String) ? key(shape, {table_of(shape).not_nil!, field}) : key(shape, field)
        rows = shape.matrix_adapter.not_nil!.size[0]
        keys = columns(shape)
        rank_col = keys.index("Rank") || raise ArgumentError.new("Shape '#{table_of(shape)}' shows no Rank column")
        col = keys.index(want) || raise ArgumentError.new("Shape '#{table_of(shape)}' shows no column #{field}")
        row = (0...rows).find { |r| shape.cell_value(r, rank_col) == rank.to_i64 } ||
              raise ArgumentError.new("Shape '#{table_of(shape)}' shows no record with Rank #{rank}")
        {row, col}
    end

    # Each grid column's key, from the first of its cells that is not dead.
    private def columns(shape : ShapeState) : Array(String?)
        rows, cols = shape.matrix_adapter.not_nil!.size
        (0...cols).map { |c| (0...rows).each.compact_map { |r| shape.cell_key(r, c) }.first? }
    end

    # The data cell on these row headers in the field's column; raises listing what the grid shows.
    private def pivot_cell(shape : ShapeState, rows : Array(String), field : String | Tuple) : {Int32, Int32}
        raise ArgumentError.new("Shape '#{table_of(shape)}' is in the detail layout; name a cell by Rank and field") if shape.detail_layout?
        want = field.is_a?(String) ? key(shape, {table_of(shape).not_nil!, field}) : key(shape, field)
        keys = columns(shape)
        cells = pivot_view(shape).cells
        name = "rows: #{rows}, field: #{field}"
        one(shape, cells.select { |(_, c), n| n.rows == rows && keys[c]? == want }, "cell", name, "Cells") do
            cells.map { |(_, c), n| "rows: #{n.rows}, column #{keys[c]?}" }.uniq
        end[0]
    end

    # The data cell a PivotCell names; raises listing the names the grid shows.
    private def pivot_cell(shape : ShapeState, name : PivotCell) : {Int32, Int32}
        raise ArgumentError.new("Shape '#{table_of(shape)}' is in the detail layout; name a cell by Rank and field") if shape.detail_layout?
        cells = pivot_view(shape).cells
        one(shape, cells.select { |_, n| n == name }, "cell", name.to_s, "Cells") { cells.map { |_, n| n.to_s }.uniq }[0]
    end

    # A pivot as the screen names it: every data cell with its PivotCell, every header cell with its
    # text - a spanned header once, by its top-left. Each row's and each column's headers are read
    # once, so naming the whole grid costs one pass over it.
    record PivotView, cells : Array({ {Int32, Int32}, PivotCell }), headers : Array({ {Int32, Int32}, String })

    private def pivot_view(shape : ShapeState) : PivotView
        adapter = shape.matrix_adapter.not_nil!
        rows, cols = adapter.size
        top = {} of {Int32, Int32} => {Int32, Int32} # header cell -> its merge's top-left
        rows.times { |r| cols.times { |c| top[{r, c}] = adapter.cell_get_bounding_box({r, c})[0] if adapter.cell_get_header_info({r, c}) } }
        text = top.values.uniq.to_h { |(r, c)| { {r, c}, shown(shape, r, c) } }
        along = ->(line : Array({Int32, Int32})) { line.compact_map { |rc| top[rc]? }.uniq.map { |t| text[t] } }
        row_names = (0...rows).map { |r| along.call((0...cols).map { |c| {r, c} }) }
        col_names = (0...cols).map { |c| along.call((0...rows).map { |r| {r, c} }) }
        cells = (0...rows).flat_map do |r|
            (0...cols).reject { |c| top.has_key?({r, c}) }.map { |c| { {r, c}, PivotCell.new(row_names[r], col_names[c]) } }
        end
        PivotView.new(cells, text.to_a)
    end

    # What a cell shows, read from the pivot (never the adapter's recording cell_read).
    private def shown(shape : ShapeState, r : Int32, c : Int32) : String
        shape.matrix_adapter.not_nil!.display_string(shape.cell_value(r, c))
    end

    private def last_level(shape : ShapeState, section : String) : Int32
        level = 0
        while @ui.present?("fl_zone_#{shape.id}_#{section}_#{level + 1}")
            level += 1
        end
        raise ArgumentError.new("Shape '#{table_of(shape)}' shows no #{section} zone") if level == 0
        level
    end

    private def section_symbol(word : String) : Symbol
        case word
        when "columns"    then :columns
        when "rows"       then :rows
        when "aggregates" then :aggregates
        when "unused"     then :unused
        else                   raise ArgumentError.new("unknown fieldlist section '#{word}'")
        end
    end

    private def act(id : String, missing : String) : Nil
        raise ArgumentError.new(missing) unless @ui.present?(id)
        @ui.click(id)
    end

    private def describe(path) : String
        path.to_a.map(&.to_s).join(" > ")
    end
end

def inward(table : String, via : String) : EmbraceUI::Inward
    EmbraceUI::Inward.new(table, via)
end
