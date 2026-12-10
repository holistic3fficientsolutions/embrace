# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

# The Windows GUI-subsystem entry (no console window) now lives in crymble-ui's
# src/platform/windows_gui.cr — activated by building with -Dgui (see
# tools/win-build.bat), which redirects the std streams and sets the GUI
# subsystem before anything can write to the non-existent console. crymble-ui is
# required first below, so that shim runs before any SFML/GL output. A plain
# build (no -Dgui) stays a console app — handy for debugging on Windows.
require "crymble-ui"
require "../../lib/crymble-ui/src/csfml3/wrapper"
require "../persistency"

# Workaround: Crystal 1.19+ type resolution needs explicit alias when
# `private pseudo_enum` is used in Persistency module.
# (A top-level `include GUI` would change lookup scope, so we avoid it here.)
module Interface::Persistency
  include ::Persistency
end
require "../constants"
require "../table_reader" # the demo document

SCREENSHOT_MODE = {{ flag?(:screenshot_mode) }}

require "./shape"
require "./embrace_dialogs"
require "./embrace_context_menus"
require "./embrace_cell_cut"
require "./embrace_file_ops"
require "./recovery"

# design decisions
# - no modal dialogues
# - statusbar is painted by CrymbleUI framework
# - main menubar is part of EmbraceApp.build
# - CrymbleUI handles window management, event dispatch, rendering

include Persistency # bring FieldLID, TableLID, RecordLID, CommitLID into scope

class EmbraceApp < CrymbleUI::App
    include FieldlistGrid

    @filename : String? = nil
    # Where the next file dialog starts: the folder of the file last picked in one (file_browser).
    @file_folder = "."
    @persistency = Persistency::Default.new
    @last_save_version = 0

    getter persistency : Persistency::Default
    getter shapes : Array(ShapeState)
    getter filename : String?          # the open document's path (nil = unsaved); drives ^S enablement
    getter last_save_version : Int32   # @persistency.content_version at last successful save; unsaved-changes guard
    # Where the date and the time of day come from (Ctrl+.'s date, a recovery copy's name): the machine's, unless a
    # spec hands in one of its own - a spec's verdict never reads the machine's calendar.
    property wall_clock : -> Time = -> { Time.local }

    # Theme state
    @dark_theme : Bool = true
    # View > "Shape config on one page". ON (default) is the layout embrace has always had:
    # config sits directly above the perspective, so a change and its effect are visible in the
    # same frame — which is what makes a screenshot or a video teach. OFF moves config to its own
    # tab and gives the perspective the whole panel. Session-only, like the theme: opening a file
    # always starts in the teaching layout.
    @shape_config_one_page : Bool = true

    # Statusbar state
    @statusbar_text : String = ""
    @statusbar_color : CrymbleUI::Color = CrymbleUI::Color.white # only used during priority messages
    @statusbar_priority_remaining : Int32 = 0
    @statusbar_priority_text : String = ""
    @statusbar_timer_id : Int32? = nil
    # A defect of the build crymble-ui detected (a miscompile), as its Display error's details: kept for
    # Help > About, where they can be read and copied - a Windows -Dgui build has no console for its STDERR line.
    @defect_details : String? = nil
    @filter_search_timer_id : Int32? = nil # debounce: rebuild the filter chips once after typing pauses
    @last_hover_widget : CrymbleUI::Widget? = nil
    @last_hover_widget_text : String? = nil
    getter hover_text_walks = 0 # test instrument: parent-chain hover_text walks
    getter build_count = 0      # test instrument: full-app build() invocations (rebuild cost audit)

    # Splash overlay — timer starts at first render, NOT at app construction,
    # so the animation isn't missed when startup is slow (e.g. Windows ~1-2s init).
    @splash_start : Time::Instant? = nil
    @splash_timer_id : Int32? = nil
    SPLASH_STAGES = [0.0, 0.4, 0.6, 0.72, 1.2, 1.6]

    # Open shapes
    @shapes = Array(ShapeState).new

    # Background color (dark theme default; toggled by @dark_theme)
    @bg_color : CrymbleUI::Color = CrymbleUI::Color.new(0, 0, 0, 255)

    # About dialog
    @show_about : Bool = false

    # Dialog stack for all dialog types
    @dialogs = Array(Dialogs::Hosted).new

    # Context menu state: {x, y, title, items: Array(CtxItem)}
    # A context-menu entry. `key` names its ACTION and gives its button the logical id ctx_<key> -
    # never its position, which moves as entries are enabled or added.
    record CtxItem, key : String, label : String, shortcut : String?, enabled : Bool, action : Proc(Nil)
    @context_menu : {Float64, Float64, String, Array(CtxItem)}? = nil
    @context_menu_popup : CrymbleUI::Popup? = nil

    # Per-shape deferred-commit state: which tables are UNCHECKED (= should
    # float to the next open commit instead of being committed now). Keyed by
    # {shape_id, table_lid}. Unchecked = present in the set. Cleared on Commit!, and with its Shape (forget_shape).
    @commit_deferred : Set({String, TableLID}) = Set({String, TableLID}).new

    # Per-filter-row text search — narrows which distinct-value checkboxes are visible in the filter
    # UI. Keyed by {shape_id, the filter's column id} (so it follows its field), ephemeral. Each value is a
    # Source(String) the "search…" TextInput adopts via bind: (two-way — an edit writes the Source, no
    # callback/rebuild). A missing key auto-creates + STORES a Source("") (no filter); storing (not a shared default)
    # gives the stable per-key identity bind: needs across rebuilds. Bounded: the Filter section's build drops each
    # key of its Shape that names no filter (removed, cleared, or ended with its field), so a filter added starts with
    # none; and all with the Shape (forget_shape).
    @filter_search : Hash({String, Int32}, CrymbleUI::Source(String)) = Hash({String, Int32}, CrymbleUI::Source(String)).new { |h, k| h[k] = CrymbleUI::Source(String).new("") }

    # The Shape's state the app keeps by its id - its tables deferred from the next commit, its filters' searches -
    # ends with the Shape (close_shape, clear_shapes): the id is "shape_<object_id>", an address a later Shape can
    # be given, which would open with the closed one's selection and searches.
    private def forget_shape(shape : ShapeState) : Nil
        @commit_deferred.reject! { |sid, _| sid == shape.id }
        @filter_search.reject! { |key, _| key[0] == shape.id }
    end

    # Compile-time-embedded logo, served from memory (CWD-independent); the GPU
    # texture is created lazily by the renderer on first draw. Pair with image(...).
    LOGO_IMAGE = embed_image("resources/logo-embrace-h3o.png")
    # Where a defect of the build is to be reported (display text only).
    DEFECT_REPORT_AT = "https://github.com/holistic3fficientsolutions/embrace/issues"
    def initialize
        CrymbleUI::Theme.set(:dark)
        update_bg_color
        @last_save_version = @persistency.content_version
        @persistency.contexts.pop # clear stack
        do_newfile_empty_impl
        shape_add
        @on_event_exception = ->(msg : String) {
            set_statusbar_warning(msg)
            nil
        }
        @on_display_error = ->(msg : String, kind : CrymbleUI::DisplayErrorKind, details : String?) {
            if kind.defect?
                request_rebuild unless details == @defect_details # an open About shows them
                @defect_details = details
                set_statusbar_warning("#{msg} (report at #{DEFECT_REPORT_AT}; Embrace #{Constant::Version}; details: Help > About)")
            else
                set_statusbar_warning(msg)
            end
            nil
        }
        on_hover_change do
            next if @statusbar_priority_remaining > 0 # a message shows; it ends by showing the hover text then
            text = hover_status_text
            next if text == @statusbar_text
            @statusbar_text = text
            find("statusbar").as?(CrymbleUI::StatusBar).try { |sb| sb.text = text } # its colour is the hover text's already
        end
    end

    # The status bar's text for what is under the mouse: the hovered widget's hover text (the nearest up its chain),
    # else the name of the grid cell under the mouse - in the grid the hit test found, so the one in front: never a
    # grid behind another panel or under a popup.
    private def hover_status_text : String
        widget = hovered_widget
        hover_text_for(widget) || grid_cell_name(widget) || ""
    end

    # The name of the cell under the mouse when `widget` is a Shape's grid (a file dialog's grid names none), read
    # afresh: what a cell is changes under a resting mouse (a rename, a column deselected, a history step), so no key
    # short of everything the name reads could memoise it; the read is a lookup.
    private def grid_cell_name(widget : CrymbleUI::Widget?) : String?
        return unless (grid = widget.as?(CrymbleUI::VirtualMatrix)) && (at = @last_mouse_position)
        return unless adapter = grid.adapter.as?(SimpleMatrixAdapter(Cell, BaseCell, FieldlistCell))
        grid.point_to_cell(at).try { |(row, col)| adapter.cell_get_name(row, col) }
    end

    # Memoise the parent-chain hover_text walk by hovered-WIDGET identity. The
    # hover callback fires on EVERY mouse-move (position-dependent widgets need
    # it), but a widget's hover_text is invariant while you stay on it — so the
    # matrix (a single widget) must not re-walk to the root every frame.
    private def hover_text_for(widget : CrymbleUI::Widget?) : String?
        return @last_hover_widget_text if widget.same?(@last_hover_widget)
        @last_hover_widget = widget
        @last_hover_widget_text = find_hover_text(widget)
    end

    private def find_hover_text(widget : CrymbleUI::Widget?) : String?
        @hover_text_walks += 1
        current = widget
        while current
            if ht = current.hover_text
                return ht
            end
            current = current.parent
        end
        nil
    end

    def app_background_color : CrymbleUI::Color?
        @bg_color
    end

    private def update_bg_color
        @bg_color = @dark_theme ? CrymbleUI::Color.new(0, 0, 0, 255) : CrymbleUI::Color.new(240, 240, 240, 255)
    end

    # Use inherited App.request_rebuild — sets @needs_rebuild flag so the
    # framework's event loop calls rebuild at the proper time.


    # The window names the document, with a "*" in front while it has changes not saved:
    # "*book.embrace - H3O Embrace®". The same unsaved test as protect_unsaved_changes; "untitled" as the recovery copy.
    private def window_title : String
        name = @filename.try { |f| File.basename(f) } || "untitled"
        "#{"*" unless @last_save_version == @persistency.content_version}#{name} - H3O Embrace®"
    end

    def build : CrymbleUI::Widget
        @build_count += 1 # test instrument (rebuild cost audit)
        window(window_title, 1200, 900) do
            on_closed { do_quit }

            menubar do
                menu("File") do
                    menu_item("New file (empty)", id: "mi_file_new_empty") { do_newfile_empty }
                    menu_item("New file (demo)", id: "mi_file_new_demo") { do_newfile_demo }
                    menu_item("Load file...", id: "mi_file_load") { do_load }
                    menu_item("Save file as...", id: "mi_file_save_as") { do_save_as }
                    save_item = menu_item("Save file", "^S", id: "mi_file_save") { do_save(@filename.not_nil!) } # greyed while there is no file: its click and ^S do not act
                    save_item.enabled = !@filename.nil?
                    menu_item("Quit", "^Q", id: "mi_file_quit") { do_quit }
                end
                menu("View") do
                    menu_item("New Shape", "^N", id: "mi_view_new_shape") { shape_add }
                    zoom_in_item = menu_item("Zoom in", "^+", id: "mi_view_zoom_in")
                    zoom_in_item.on_click_action = -> { CrymbleUI::FontSizing.zoom_in; root.try &.mark_needs_layout; nil }
                    zoom_out_item = menu_item("Zoom out", "^-", id: "mi_view_zoom_out")
                    zoom_out_item.on_click_action = -> { CrymbleUI::FontSizing.zoom_out; root.try &.mark_needs_layout; nil }
                    menu_item("Shape config on one page",
                        checked: @shape_config_one_page,
                        id: "mi_view_one_page") do
                        @shape_config_one_page = !@shape_config_one_page
                        request_rebuild
                    end
                    menu_item("Dark Theme", checked: @dark_theme, id: "mi_view_dark") do
                        @dark_theme = !@dark_theme
                        CrymbleUI::Theme.set(@dark_theme ? :dark : :light)
                        update_bg_color
                        # Force matrix cells to recreate with new theme colors
                        @shapes.each { |s| s.matrix_adapter.try &.invalidate_all! }
                        request_rebuild
                    end
                end
                menu("Help") do
                    menu_item("About...", id: "mi_help_about") { @show_about = true; request_rebuild }
                end
            end

            # Render shapes as panels
            @shapes.each do |shape|
                next unless shape.open
                build_shape_panel(shape)
            end

            # CPU monitor always on top (debug/development only)
            {% unless flag?(:release) %}
                aligned_layer(align: CrymbleUI::Alignment::TopRight, margin: 4.0, z_index: 1_000_000) do
                    cpu_monitor
                end
            {% end %}

            # About dialog panel
            if @show_about
                window_panel("About Embrace", x: 150.0, y: 20.0, width: 700.0, height: 800.0, id: "about") do
                    on_closed { @show_about = false; request_rebuild }
                    register_shortcut("Escape") { @show_about = false; request_rebuild }
                    register_shortcut("Enter") { @show_about = false; request_rebuild }
                    scroll_view(id: "about_scroll") do
                        vstack(spacing: 5.0, padding: 10.0) do
                            image(LOGO_IMAGE, id: "about_logo", width: 655.0, height: 655.0)
                            text("")
                            text("")
                            text("Version #{Constant::Version}")
                            text("Build version #{Constant::BuildVersion}, #{Constant::BuildMode}")
                            text("Build date #{Constant::BuildDate.to_s("%F")}")
                            text("Compiled with #{Crystal::DESCRIPTION.split("\n", remove_empty: true).join(", ")}")
                            text("Open source under the GNU Affero General Public License v3.")
                            text("Commercial & Enterprise licensing: h3o.de")
                            text("Patent pending")
                            text("H3O Embrace® is a registered trademark")
                            if details = @defect_details
                                text("")
                                text("This build has a known defect - please report it at #{DEFECT_REPORT_AT} with:")
                                text(details) # as crymble-ui gives them; the version and build are above
                                button("Copy defect details", id: "about_copy_defect") do
                                    CrymbleUI::Widget.clipboard.text = defect_report(details)
                                    set_statusbar_info("Defect details copied")
                                end
                            end
                            text("")
                            text("Using:")
                            text("CrymbleUI (version #{CrymbleUI::VERSION}, MIT license)")
                            # ASKED, not hardcoded: crymbleui knows what it was built with - SFML on the
                            # desktop, a canvas in the browser - and the font it embeds, so it owns what
                            # must be said about them (a hardcoded font line once went stale the day the
                            # font gained a DejaVu glyph under the Bitstream Vera licence).
                            CrymbleUI.backend_notices.each { |line| text(line) }
                            text("crexcel (version #{Crexcel::VERSION}, MIT license)")
                            text("xlsx-parser (version #{XlsxParser::VERSION}, MIT license)")
                            text("")
                            button("Close") { @show_about = false; request_rebuild }
                        end
                    end
                end
            end

            # Render all active dialogs
            @dialogs.each do |dialog|
                next unless dialog.open?
                build_dialog(dialog)
            end
            @dialogs.reject! { |d| !d.open? }

            # Context menu: shown as Window overlay Popup (click-outside-to-close)
            # The popup is added/removed from the Window overlay list, not the DSL tree,
            # so notify_overlays_of_click triggers on_click_outside correctly.
            if ctx = @context_menu
                unless @context_menu_popup
                    cx, cy, title, items = ctx
                    popup_w = CrymbleUI::Popup.new(padding: 4.0, id: "context_menu")
                    popup_w.target_x = cx
                    popup_w.target_y = cy
                    popup_bg = CrymbleUI::Theme.current.popup_background
                    # Build items as 1-column RecursiveGrid (gives tight width to all children)
                    rows = Array(Array(CrymbleUI::Widget)).new
                    unless title.empty?
                        muted = CrymbleUI::Theme.current.text_default
                        muted = CrymbleUI::Color.new(muted.r, muted.g, muted.b, (muted.a // 2).to_u8)
                        title_w = CrymbleUI::Text.new(title, color: muted, font_scale: -1)
                        sep = CrymbleUI::Separator.new
                        rows << [title_w.as(CrymbleUI::Widget), CrymbleUI::Text.new("").as(CrymbleUI::Widget)]
                        rows << [sep.as(CrymbleUI::Widget), CrymbleUI::Text.new("").as(CrymbleUI::Widget)]
                    end
                    # Calculate max label width for shortcut alignment
                    max_label_w = items.max_of(&.label.size) * 8.0 + 16.0
                    items.each do |item|
                        b = CrymbleUI::Button.new(item.label, padding: 2.0,
                            background_color: popup_bg, border_color: popup_bg,
                            text_color: CrymbleUI::Theme.current.text_default,
                            text_align: CrymbleUI::TextAlign::Left,
                            id: "ctx_#{item.key}") do
                            dismiss_context_menu
                            item.action.call
                            request_rebuild
                        end
                        b.enabled = item.enabled
                        sc = CrymbleUI::Text.new(item.shortcut || "", font_scale: -1,
                            color: CrymbleUI::Theme.current.text_default)
                        sc.enabled = item.enabled
                        rows << [b.as(CrymbleUI::Widget), sc.as(CrymbleUI::Widget)]
                    end
                    grid = CrymbleUI::RecursiveGrid.new(content: rows, spacing: 1.0)
                    popup_w.add_child(grid)
                    popup_w.on_click_outside_callback = ->() {
                        dismiss_context_menu
                    }
                    @context_menu_popup = popup_w
                    find_window.try &.add_overlay(popup_w)
                end
            end

            display_text = if @statusbar_priority_remaining > 0
                "(#{@statusbar_priority_remaining}) #{@statusbar_priority_text}"
            else
                @statusbar_text
            end
            display_color = if @statusbar_priority_remaining > 0
                @statusbar_color
            else
                CrymbleUI::Theme.current.statusbar_text
            end
            statusbar(display_text, id: "statusbar", text_color: display_color)
        end
    end

    # === Shape Panel Builder ===

    # Resolve the focused shape's matrix cursor for a keyboard cell-op and
    # yield {adapter, vm, cursor_rc}. No-ops when the shape has no matrix yet
    # (e.g. no table selected). Runs at key-press time, so it reads the live
    # cursor.
    private def with_cell_cursor(shape : ShapeState) : Nil
        adapter = shape.matrix_adapter
        return unless adapter
        vm = adapter.virtual_matrix
        return unless vm
        yield adapter, vm, vm.cursor_rc
    end

    # Ctrl+.: today's date, "YYYYMMDD ", typed into the Shape's grid as if typed - at the caret while a cell is
    # edited, starting an edit on the cursor's cell - through crymbleui's one text path (FocusManager#type_text,
    # traced, ending at the input barrier: on a drill-down cell it drills once). Only while the keyboard is in that
    # grid (the grid, or a cell editor inside it); the Shape's other fields - and a reference cell's open list,
    # an overlay - take none.
    private def type_date(shape : ShapeState) : Nil
        with_cell_cursor(shape) do |_adapter, vm, _rc|
            keyboard = CrymbleUI::Widget.focus_manager
            holder = keyboard.focused_widget
            while holder && !holder.same?(vm)
                holder = holder.parent
            end
            keyboard.type_text(@wall_clock.call.to_s("%Y%m%d "), self) if holder
        end
    end

    # Run a cursor cell mutation (a keyboard shortcut: Ins, Del, Ctrl+V, Ctrl+U, Ctrl+T). The data layer's "can't
    # do that here" (ConditionsNotMet) says why in the status bar - as typing, a pick, a drag and the context menu
    # do; always reconcile + repaint after.
    private def cell_op(shape : ShapeState)
        yield
    rescue ex : ConditionsNotMet
        set_statusbar_warning(ex.message || "")
    ensure
        shape.update(true)
        request_rebuild
    end

    # A Shape panel's size. EMBRACE_SHAPE_PANEL_WIDTH / _HEIGHT shrink it (read once: a Shape panel is built on every
    # rebuild, and every getenv scans the whole environment); a spec sets it here, so small-viewport regression
    # scenarios (e.g. Amanita rank blank when the matrix overflows) reproduce without manual resizing.
    class_property shape_panel_size : {Float64, Float64} = {ENV["EMBRACE_SHAPE_PANEL_WIDTH"]?.try(&.to_f) || 1100.0,
                                                           ENV["EMBRACE_SHAPE_PANEL_HEIGHT"]?.try(&.to_f) || 750.0}

    private def shape_panel_size : {Float64, Float64}
        EmbraceApp.shape_panel_size
    end

    # A new Shape opens one step (20 px right and down) past the newest open Shape, as far as the window has room:
    # an axis without room keeps its first place, and past the room the steps start over at the first - hiding the
    # Shape there and leaving the next ones a strip at their right end (for one or two only their close X); Ctrl+Tab
    # reaches them. The newest's step is clamped to the room there
    # is now, so a window resized between two openings does not put the next on it (unless the room changed axis).
    # Counted when the Shape opens - in the live window, or at the app's first build in the window being built - a
    # later resize does not re-cascade (crymbleui keeps each panel inside the window).
    private def place_shape(shape : ShapeState) : Nil
        area = (root || current_window.not_nil!).as(CrymbleUI::Window).panel_area_bounds
        width, height = shape_panel_size
        across = cascade_steps(area.right - width - 20.0)
        down = cascade_steps(area.bottom - height - 40.0)
        n = {across, down}.select(&.> 1).min? || 1
        newest = @shapes.select(&.placed?).max_by?(&.slot)
        step = newest ? (Math.min(newest.cascade.not_nil![:step], n - 1) + 1) % n : 0
        origin = {x: across > 1 ? 20.0 + 20.0 * step : 20.0, y: down > 1 ? 40.0 + 20.0 * step : 40.0}
        shape.open_at(newest ? newest.slot + 1 : 0, step, origin)
    end

    # The places a 20 px step has in `room` - the first included, so at least one.
    private def cascade_steps(room : Float64) : Int32
        Math.max(1, (room / 20.0).floor.to_i + 1)
    end

    private def build_shape_panel(shape : ShapeState) : Nil
        shape.update
        shape.matrix_adapter.try do |a|
            a.on_data_changed = ->(structural : Bool) { request_rebuild(blocks_input: structural); nil }
            a.on_refused = ->(message : String) { set_statusbar_warning(message); nil }
            a.on_cell_edit = ->(row : Int32, col : Int32) { cell_edit_started(shape, {row, col}); nil }
        end
        shape.on_info = ->(message : String) { set_statusbar_info(message); nil }
        place_shape(shape) unless shape.placed?
        panel_width, panel_height = shape_panel_size
        # The keyboard's home in a Shape is its grid (its table picker while it has none): where the keyboard lands
        # when the Shape opens, or is entered with no memory of a widget there.
        home = shape.matrix_adapter ? "matrix_grid_#{shape.id}" : "tablepick_#{shape.id}"
        window_panel(shape.display_title, **shape.cascade.not_nil![:origin], width: panel_width, height: panel_height, id: shape.id, home_focus: home) do
            on_closed { close_shape(shape) }
            register_shortcut("Alt+Left") { shape.navigate_history(-1); request_rebuild }
            register_shortcut("Alt+Right") { shape.navigate_history(1); request_rebuild }

            # Cell-op keyboard shortcuts: embrace owns the cell-op
            # meaning; these fire on the matrix cursor when the editor declines
            # the key (QuickEntry) — see with_cell_cursor. Mirror the cell
            # context-menu handlers; cell_op swallows ConditionsNotMet so a
            # shortcut on an unsuitable cursor cell (header / aggregate / wrong
            # type) no-ops cleanly.
            register_shortcut("Ctrl+X") do
                with_cell_cursor(shape) do |adapter, vm, rc|
                    arm_cut(shape, rc) if adapter.cell_has_content?(rc[0], rc[1])
                end
            end
            register_shortcut("Ctrl+V") do
                with_cell_cursor(shape) { |_adapter, _vm, rc| paste_cut(shape, rc) }
            end
            register_shortcut("Insert") do
                with_cell_cursor(shape) { |adapter, _vm, rc| cell_op(shape) { adapter.cell_insert(rc) } }
            end
            register_shortcut("Delete") do
                with_cell_cursor(shape) { |adapter, _vm, rc| cell_op(shape) { adapter.cell_delete(rc) } }
            end
            register_shortcut("Ctrl+U") do
                with_cell_cursor(shape) { |adapter, _vm, rc| cell_op(shape) { adapter.cell_set_undefined(rc) } }
            end
            register_shortcut("Ctrl+T") do
                with_cell_cursor(shape) { |adapter, _vm, rc| cell_op(shape) { adapter.cell_assign(rc, true) } }
            end
            register_shortcut("Ctrl+.") { type_date(shape) }

            # Shape menubar
            menubar do
                menu("Edit") do
                    menu_item("Commit", "^O", id: "mi_commit_#{shape.id}") { shape.do_commit; set_statusbar_info("Committed"); request_rebuild }
                    # Scoped id: find_by_id returns the FIRST match, and several Shapes
                    # can be open. The label names the scope too, because the cell
                    # context menu already carries an unrelated "Cut cell"/"Paste cell"
                    # pair that never touches the system clipboard.
                    menu_item("Copy Shape to clipboard", id: "mi_copy_tsv_#{shape.id}") do
                        copy_shape_to_clipboard(shape)
                        request_rebuild
                    end
                    # A new table is a Shape act: it lands on THIS Shape's branch (each Shape
                    # carries its own position; the document has none worth writing on).
                    # Never greyed on an empty clipboard — the clipboard API has no
                    # cheap "is there anything?" query, so gating this would mean a
                    # full fetch on every rebuild. Always enabled, warn on click.
                    menu_item("Paste clipboard as new table", id: "mi_paste_new_table_#{shape.id}") do
                        paste_clipboard_as_new_table(shape)
                        request_rebuild
                    end
                    menu_item("Import xlsx sheet as new table...", id: "mi_import_xlsx_#{shape.id}") do
                        dialog = Dialogs::ImportTable.new("Import xlsx sheet as new table...", "*.xlsx") do |filename, tablename|
                            import_document(shape, filename, tablename)
                            request_rebuild
                        end
                        add_dialog(dialog)
                    end
                    menu_item("Add record", "^R", id: "mi_add_record_#{shape.id}") { shape.add_record; request_rebuild }
                end
                menu("View") do
                    # Its ^M is its click (a shown shortcut takes the chord before the library's maximize built-in);
                    # the panel in front maximizes through its own act, as the built-in's does (a disabled one does not)
                    maximize_item = menu_item("(De-)Maximize", "^M", id: "mi_maximize_#{shape.id}")
                    maximize_item.on_click_action = -> {
                        root.try(&.find_topmost_panel).try { |panel| panel.act { panel.toggle_maximize } }
                        nil
                    }
                    menu_item("Duplicate Shape", "^D", id: "mi_duplicate_#{shape.id}") do
                        new_shape = shape.dup_shape("Shape")
                        @shapes << new_shape
                        request_rebuild
                    end
                    menu_item("Close Shape", "^W", id: "mi_close_#{shape.id}") { close_shape(shape) }
                    # Scoped id: find_by_id returns the FIRST match and several Shapes can be
                    # open, so an unscoped id would toggle whichever one happened to build first.
                    auto_item = menu_item("Auto-size perspective cells",
                                          checked: shape.auto_size_cells,
                                          id: "mi_auto_size_#{shape.id}") do
                        shape.auto_size_cells = !shape.auto_size_cells
                        # Announce: the matrix carries its computed sizes across a rebuild, so
                        # without this, unticking would leave them in place.
                        shape.matrix_adapter.try &.invalidate_all!
                        request_rebuild
                    end
                    auto_item.hover_text = "Size columns and rows to their content — while this is on, they cannot be dragged"

                end
            end

            vstack(spacing: 5.0, padding: 5.0) do
                if @shape_config_one_page
                    # History above everything, as it has always been.
                    build_history_section(shape)

                    separator
                end

                if @shape_config_one_page
                    # One page: config above the perspective, so changing a field and seeing the
                    # grid answer happens in one frame and one screenshot.
                    build_config_sections(shape)

                    separator

                    # Matrix (data grid) — fills remaining panel space
                    expanded do
                        build_matrix_section(shape)
                    end
                else
                    # Tab mode: the perspective gets the whole panel; the history goes on the Config
                    # tab with the rest. Both pages are built, so the Config tab's widgets stay
                    # findable - but a widget that is not shown does not act (crymble-ui), so while
                    # the perspective is forward its buttons do nothing. What must keep working
                    # there is the panel's: the history's chords are this panel's actions
                    # (Alt+Left / Alt+Right, registered above), as are the cell ops' and the menubar's.
                    expanded do
                        tabs(id: "shape_tabs_#{shape.id}") do
                            tab("Perspective") do
                                expanded do
                                    # No "Perspective" tree node here: the tab is already
                                    # labelled, and a second label saying the same word costs a
                                    # line of the grid's height to say nothing.
                                    build_matrix_section(shape, framed: false)
                                end
                            end
                            tab("Config") do
                                # Everything scrolls together, history included, under one
                                # scrollbar: the changes table is a RecursiveGrid (plain widgets),
                                # not a VirtualMatrix with a scrollbar of its own.
                                expanded do
                                    # keep_content_width: this column of controls scrolls
                                    # vertically, so it cannot scroll sideways — without the
                                    # floor the panel shrinks past the config and squeezes it to
                                    # stubs ("Allocations" down to "Allo"). One page keeps its
                                    # floor because nothing cuts the chain there; this puts it
                                    # back for the tab.
                                    scroll_view(id: "shape_config_scroll_#{shape.id}",
                                                spacing: 5.0, keep_content_width: true) do
                                        build_history_section(shape, open: true)
                                        separator
                                        build_config_sections(shape, open: true)
                                    end
                                end
                            end
                        end
                    end
                end

                # Diff-Shape only: flat list of records that exist at parent
                # but not at open commit, shown below the main matrix.
                if shape.diff_target_commit
                    build_diff_deleted_section(shape)
                end
            end
        end
    end

    # The config half of a Shape panel, in one place: the one-page layout and the config tab must
    # show the same things in the same order, and two copies would drift the first time one gains
    # a section.
    # `open`: in tab mode every section starts open. The Config tab has the whole panel, so a
    # section that needs a click before it says anything is just a click. They stay collapsible —
    # TreeNode reconciles, so a section the user folds away stays folded.
    private def build_config_sections(shape : ShapeState, open : Bool = false) : Nil
        build_table_section(shape) # always open, in either layout
        separator
        build_configurator_section(shape, open: open)
        separator
        build_fieldlist_section(shape, open: open)
        separator
        build_filter_section(shape, open: open)
    end

    # A row of controls in the Shape panel, its label first: a flow, so it wraps where the panel is narrower than
    # it and never widens the panel past its widest unbreakable item (a control, or a glued group - an hstack).
    # Each wrapped row centres its children, so a label sits level with the taller controls beside it.
    private def control_row(spacing : Float64 = 5.0, &block) : Nil
        flow(hspacing: spacing, &block)
        nil
    end

    private def build_history_section(shape : ShapeState, open : Bool = false) : Nil
        tn = tree_node("History selection", expanded: open, id: "history_#{shape.id}") do
            control_row do
                text("Branch:")
                branch_names = shape.branch_names
                if branch_names.size > 0
                    combo_box(items: branch_names, selected: shape.commit_leaf_rank, width: 120.0, id: "branch_#{shape.id}") do |index|
                        shape.select_branch(index)
                        request_rebuild
                    end
                end

                commit_idx = shape.current_commit_index
                path_size = shape.commit_path.size

                # "< 1/5 >" is one unbreakable item: the row never wraps inside it
                hstack(spacing: 5.0) do
                    nav_back = button("<", padding: 3.0, id: "hist_back_#{shape.id}") { shape.navigate_history(-1); request_rebuild }
                    nav_back.enabled = commit_idx > 0

                    text("#{commit_idx + 1}/#{path_size} #{shape.is_last_commit? ? "(open)" : "(closed)"}", id: "hist_pos_#{shape.id}")

                    nav_fwd = button(">", padding: 3.0, id: "hist_fwd_#{shape.id}") { shape.navigate_history(1); request_rebuild }
                    nav_fwd.enabled = !shape.is_last_commit?
                end

                button("Commit!", padding: 3.0, id: "commit_#{shape.id}") do
                    # Gather the table LIDs the user unchecked for this shape
                    # — those will float forward instead of being committed.
                    defer_tables = @commit_deferred.select { |sid, _| sid == shape.id }.map { |_, tlid| tlid }.to_set
                    shape.do_commit(defer_tables)
                    # Reset this shape's selection state post-commit.
                    @commit_deferred.reject! { |sid, _| sid == shape.id }
                    if defer_tables.empty?
                        set_statusbar_info("Committed")
                    else
                        set_statusbar_info("Committed (#{defer_tables.size} table#{defer_tables.size == 1 ? "" : "s"} deferred)")
                    end
                    request_rebuild
                end

                # "Show changes" spawns a read-only diff-Shape: cells whose
                # value at the open commit differs from the parent commit are
                # highlighted; a separate section below lists records that
                # existed at the parent but not at the open commit.
                if shape.is_last_commit?
                    show_diff = button("Show changes", padding: 3.0, id: "show_diff_#{shape.id}") do
                        if diff = shape.spawn_diff_shape
                            @shapes << diff
                            request_rebuild
                        else
                            set_statusbar_warning("No open commit to diff against")
                        end
                    end
                    show_diff.hover_text = "Open a read-only diff-Shape: highlights cells whose value differs from the parent commit; lists records deleted in this commit separately"
                end
                # Diff-Shape: toggle "Only changed" vs "Show all records"
                if shape.diff_target_commit
                    label = shape.diff_show_changed_only ? "Show all records" : "Only changed"
                    toggle = button(label, padding: 3.0, id: "diff_toggle_#{shape.id}") do
                        shape.diff_show_changed_only = !shape.diff_show_changed_only
                        request_rebuild
                    end
                    toggle.hover_text = "Toggle between showing only records with writes in this commit and all records"
                end
            end

            # Pending-changes summary: one row per touched table, sorted by
            # name, with columns (checkbox+name | +R | +F | cells | → Shape).
            # A layer-free recursive_grid, NOT a matrix in its own scroll_view: the whole Config
            # tab scrolls as one page, and a second scrolling layer inside it would put the rows
            # in a coordinate space of their own (crymbleui docs/RENDERING_LAWS.md).
            if shape.is_last_commit?
                # read-only, and the pop is in an `ensure` (Persistency#with_context): a raise
                # inside the read used to leave the stack one frame deeper for the session.
                changes = @persistency.with_context(shape.context) { @persistency.changes_in_open_commit }
                non_empty = changes.select { |_, tc| !tc.empty? }
                # Resolve table names once + sort alphabetically (case-insensitive).
                named_changes = non_empty.map do |table_lid, tc|
                    {table_lid, @persistency.display_name(table_lid), tc} # blank -> "(unnamed)"
                end.sort_by { |_, name, _| name.downcase }
                # Tristate "commit all changes" header — only shown when ≥2 change rows.
                if named_changes.size >= 2
                    captured_shape_id = shape.id
                    deferred_count = named_changes.count { |t, _, _| @commit_deferred.includes?({captured_shape_id, t}) }
                    tri_state = if deferred_count == 0
                        CrymbleUI::CheckState::Checked
                    elsif deferred_count == named_changes.size
                        CrymbleUI::CheckState::Unchecked
                    else
                        CrymbleUI::CheckState::Indeterminate
                    end
                    captured_table_lids = named_changes.map { |t, _, _| t }
                    checkbox("commit all changes", state: tri_state, id: "changes_check_all_#{captured_shape_id}") do
                        if tri_state == CrymbleUI::CheckState::Checked
                            # Defer everything for this shape.
                            captured_table_lids.each { |t| @commit_deferred.add({captured_shape_id, t}) }
                        else
                            # Commit everything: clear all deferred entries for this shape.
                            captured_table_lids.each { |t| @commit_deferred.delete({captured_shape_id, t}) }
                        end
                        request_rebuild
                    end
                end
                # A layer-free grid, deliberately: RecursiveGrid aligns its columns like a
                # VirtualMatrix but is plain widgets, so inside the Config tab's scroll area it
                # needs no scrollbar of its own and its cells are reachable by `find` instead of
                # only through the matrix's virtualised active_cells.
                recursive_grid(id: "changes_#{shape.id}", spacing: 4.0) do
                    rows = [] of Array(CrymbleUI::Widget)
                    rows << ["", "Table", "Records", "Fields", "Cells", ""].map do |h|
                        text(h, color: CrymbleUI::Theme.current.input_placeholder).as(CrymbleUI::Widget)
                    end
                    named_changes.each do |table_lid, table_name, tc|
                        captured_table_lid = table_lid
                        captured_shape = shape
                        captured_shape_id = shape.id
                        checked = !@commit_deferred.includes?({captured_shape_id, captured_table_lid})
                        # git-style +/- for records and fields. Cells stay as a single counter —
                        # value-edit semantics don't have a natural add/remove split.
                        r_str = format_added_removed(tc.records_added, tc.records_removed)
                        f_str = format_added_removed(tc.fields_added, tc.fields_removed)
                        c_str = tc.cells_changed > 0 ? tc.cells_changed.to_s : ""
                        rows << [
                            CrymbleUI::Checkbox.new(text: "", checked: checked, id: "changes_check_#{captured_shape_id}_#{captured_table_lid}") do
                                if checked
                                    @commit_deferred.add({captured_shape_id, captured_table_lid})
                                else
                                    @commit_deferred.delete({captured_shape_id, captured_table_lid})
                                end
                                request_rebuild
                            end.as(CrymbleUI::Widget),
                            text(table_name).as(CrymbleUI::Widget),
                            text(r_str).as(CrymbleUI::Widget),
                            text(f_str).as(CrymbleUI::Widget),
                            text(c_str).as(CrymbleUI::Widget),
                            CrymbleUI::Button.new("→ Shape", padding: 3.0, id: "changes_to_shape_#{captured_shape_id}_#{captured_table_lid}") do
                                shape_add_for_table(captured_shape, captured_table_lid)
                            end.as(CrymbleUI::Widget),
                        ]
                    end
                    rows
                end
            end
        end
        tn.children.first?.try &.hover_text = "Select history branch and/or generation in it ('H' in Shape)"
    end

    private def build_table_section(shape : ShapeState, open : Bool = true) : Nil
        tn = tree_node("Table selection", expanded: open, id: "table_#{shape.id}") do
            picker = shape.widget_table_picker
            control_row do
                text("Table:")
                cb = combo_box(items: picker.names, selected: picker.lid_index, width: 200.0, id: "tablepick_#{shape.id}") do |index|
                    picker.select_index(index)
                    shape.update(true)
                    request_rebuild
                end
                cb.on_right_click_handler = ->(pos : CrymbleUI::Vec2) {
                    if (tlid = picker.lid) && (root = shape.vhtree_adapter)
                        table_name = picker.names[picker.lid_index]? || "?"
                        show_table_context_menu(shape, root, tlid, table_name, pos)
                    end
                    nil
                }

                if picker.allow_create?
                    button("Add table...", padding: 3.0, id: "addtable_#{shape.id}") do
                        captured_shape = shape
                        captured_picker = picker
                        dialog = Dialogs::Creator.new("Add table") do |name|
                            captured_picker.add_table(name)
                            captured_shape.update(true)
                            request_rebuild
                        end
                        add_dialog(dialog)
                    end
                end
            end
        end
        tn.children.first?.try &.hover_text = "Select initial table for upcoming exploration"
    end

    private def build_configurator_section(shape : ShapeState, open : Bool = false) : Nil
        tn = tree_node("Configuration", expanded: open, id: "config_#{shape.id}") do
            if shape.vhtree_adapter
                build_vhtree(shape)
            else
                text("(select a table first)")
            end
        end
        tn.children.first?.try &.hover_text = "Explore linked tables inside structure and select relevant fields ('S' in Shape)"
    end

    private def build_vhtree(shape : ShapeState) : Nil
        layout = VHTreeLayout.new(id: "vhtree_#{shape.id}")
        widget(layout)
        with_container(layout) do
            shape.dfs_tree do |node, level|
                layout.add_node_info(node, level)
                row_id = "#{shape.id}_#{node.key}" # logical: survives rebuilds, renames, reselects
                is_draggable = node.drag
                is_drop_target = !node.is_pseudo_field? && (node.is_table? ? node.is_expandable? : true)
                captured_node = node
                captured_shape = shape

                # Compute row background color for this node
                selected = node.is_selected?
                is_sel = (selected == true || selected == Some)
                row_bg = is_sel ? VHTreeLayout.selected_bg : VHTreeLayout.unselected_bg

                # Right-click handler for context menus + hover text
                right_click = make_vhtree_right_click_handler(captured_shape, captured_node)
                display = node.get_display_texts[1]? || ""
                hover = if node.is_a?(SimpleVHTreeAdapter)
                    a = node.as(SimpleVHTreeAdapter)
                    a.is_table? ? "table '#{display}'" : (a.is_pseudo_field? ? "pseudofield '#{display}'" : "field '#{display}'")
                else
                    display
                end

                if is_drop_target && is_draggable
                    dz = drop_zone(accept_types: ["vhtree_field"], on_drop: ->(data : CrymbleUI::DragData, pos : CrymbleUI::Vec2) {
                        handle_vhtree_drop(captured_shape, data, captured_node, pos)
                    }, background_color: row_bg, id: "cfg_dz_#{row_id}") do
                        draggable(data: VHTreeDragData.new(node.as(SimpleVHTreeAdapter)), id: "cfg_drag_#{row_id}") do
                            build_vhtree_row_content(shape, node, row_id, level)
                        end
                    end
                    dz.on_right_click_handler = right_click
                    dz.hover_text = hover
                elsif is_drop_target
                    dz = drop_zone(accept_types: ["vhtree_field"], on_drop: ->(data : CrymbleUI::DragData, pos : CrymbleUI::Vec2) {
                        handle_vhtree_drop(captured_shape, data, captured_node, pos)
                    }, background_color: row_bg, id: "cfg_dz_#{row_id}") do
                        build_vhtree_row_content(shape, node, row_id, level)
                    end
                    dz.on_right_click_handler = right_click
                    dz.hover_text = hover
                elsif is_draggable
                    dz = drop_zone(accept_types: [] of String, background_color: row_bg, id: "cfg_dz_#{row_id}") do
                        draggable(data: VHTreeDragData.new(node.as(SimpleVHTreeAdapter)), id: "cfg_drag_#{row_id}") do
                            build_vhtree_row_content(shape, node, row_id, level)
                        end
                    end
                    dz.on_right_click_handler = right_click
                    dz.hover_text = hover
                else
                    dz = drop_zone(accept_types: [] of String, background_color: row_bg, id: "cfg_dz_#{row_id}") do
                        build_vhtree_row_content(shape, node, row_id, level)
                    end
                    dz.on_right_click_handler = right_click
                    dz.hover_text = hover
                end
            end
        end
    end

    VHTREE_BTN_PAD = 2.0

    # `row_id`: the row's logical id suffix, computed once per row by build_vhtree.
    private def build_vhtree_row_content(shape : ShapeState, node : Interface::GUI::VHTreeAdapter, row_id : String, level : Int32 = 0) : Nil
        selectable = node.is_selectable?
        selected = node.is_selected?
        is_sel = (selected == true || selected == Some)
        check_state = case selected
                      when true then CrymbleUI::CheckState::Checked
                      when Some then CrymbleUI::CheckState::Indeterminate
                      else           CrymbleUI::CheckState::Unchecked
                      end
        row_bg = is_sel ? VHTreeLayout.selected_bg : VHTreeLayout.unselected_bg
        text_color = selectable ? VHTreeLayout.text_color : VHTreeLayout.text_color_dim
        hstack(spacing: 0.0, background_color: row_bg) do
            texts = node.get_display_texts

            # Expand/collapse arrow — only in referenced-table columns (halflevel > 0)
            # Field nodes with ► prefix get a clickable arrow; all other rows get a spacer
            has_arrow_prefix = texts.size >= 1 && (texts[0].includes?("►") || texts[0].includes?("◄"))
            if level // 2 > 0
                if has_arrow_prefix
                    arrow_char = texts[0].includes?("►") ? "►" : "◄"
                    button(arrow_char, padding: VHTREE_BTN_PAD,
                        text_color: text_color,
                        background_color: row_bg, border_color: row_bg,
                        id: "cfg_exp_#{row_id}") do
                        node.toggle_expand
                        shape.update(true)
                        request_rebuild
                    end
                else
                    # Spacer with same width as arrow button for alignment
                    button(" ", padding: VHTREE_BTN_PAD,
                        text_color: row_bg,
                        background_color: row_bg, border_color: row_bg,
                        id: "cfg_spc_#{row_id}") do
                    end
                end
            end

            # Selection checkbox (always shown; disabled when not selectable)
            cb = checkbox("", state: check_state, id: "cfg_sel_#{row_id}") do
                node.toggle_select
                shape.update(true)
                request_rebuild
            end
            cb.enabled = selectable

            # Name: in columns with arrow column, skip prefix (arrow handles it)
            name = if texts.size >= 2
                       level // 2 > 0 ? texts[1] : "#{texts[0]}#{texts[1]}"
                     elsif texts.size == 1
                       texts[0]
                     else
                       ""
                     end
            expanded do
                button(name, padding: VHTREE_BTN_PAD,
                    text_color: text_color,
                    text_align: CrymbleUI::TextAlign::Left,
                    background_color: row_bg, border_color: row_bg,
                    id: "cfg_name_#{row_id}") do
                    if selectable
                        node.toggle_select
                        shape.update(true)
                        request_rebuild
                    end
                end
            end

            # Links postfix (e.g., "◄0,►1 +") — also handles expand/collapse
            if texts.size >= 3 && texts[2] != ""
                button(texts[2], padding: VHTREE_BTN_PAD,
                    text_color: text_color,
                    background_color: row_bg, border_color: row_bg,
                    id: "cfg_links_#{row_id}") do
                    if node.is_expandable?
                        node.toggle_expand
                        shape.update(true)
                        request_rebuild
                    end
                end
            end
        end
    end

    private def build_fieldlist_section(shape : ShapeState, open : Bool = false) : Nil
        tn = tree_node("Field list", expanded: open, id: "fieldlist_#{shape.id}") do
            if adapter = shape.fieldlist_adapter
                vstack(spacing: 5.0) do
                    control_row do
                        button("Empty", padding: 3.0, id: "fl_empty_#{shape.id}") { shape.fieldlist_empty!; request_rebuild }
                        button("Normalize", padding: 3.0, id: "fl_norm_#{shape.id}") { shape.fieldlist_normalize!; request_rebuild }
                    end
                    control_row do
                        text("Mirror...")
                        button("horizontal", padding: 3.0, id: "fl_mirh_#{shape.id}") { shape.fieldlist_mirror_horizontal!; request_rebuild }
                        button("vertical", padding: 3.0, id: "fl_mirv_#{shape.id}") { shape.fieldlist_mirror_vertical!; request_rebuild }
                        button("diagonal", padding: 3.0, id: "fl_mird_#{shape.id}") { shape.fieldlist_mirror_diagonal!; request_rebuild }
                        checkbox("including aggregate?", checked: shape.mirror_aggregates, id: "fl_miragg_#{shape.id}") do
                            shape.mirror_aggregates = !shape.mirror_aggregates
                            request_rebuild
                        end
                    end
                    # Fieldlist grid (Milestone 1: simple table)
                    build_fieldlist_grid(shape, adapter)
                end
            else
                text("(select a table first)")
            end
        end
        tn.children.first?.try &.hover_text = "Configure roles of selected relevant fields for upcoming perspective"
    end

    private def build_filter_section(shape : ShapeState, open : Bool = false) : Nil
        tn = tree_node("Filter", expanded: open, id: "filter_#{shape.id}") do
            if shape.matrix_adapter
                names = shape.column_names
                filters = shape.filters # each with its column's position now; a filter whose field left is gone
                @filter_search.reject! { |(id, column), _| id == shape.id && filters.none? { |cf, _| cf.column_id == column } } # and its search text with it
                vstack(spacing: 5.0) do
                    # Header row: clear all (a stable place, right after the label), then a button per column, wrapping
                    control_row do
                        text("Add filter:")
                        if !filters.empty?
                            button("Clear all", padding: 3.0, id: "filter_clear_#{shape.id}") do
                                shape.filter_clear!
                                request_rebuild
                            end
                        end
                        shape.column_ids.each_with_index do |column_id, i|
                            col_name = names[i]
                            next if filters.any? { |cf, _| cf.column_id == column_id }
                            next if col_name.empty?
                            button(col_name, padding: 3.0, id: "filter_add_#{column_id}_#{shape.id}") do
                                # Default: all values selected (no rows hidden until user narrows)
                                all_values = shape.column_distinct_values(i).map(&.[0]).to_set
                                shape.filter_add(column_id, all_values)
                                request_rebuild
                            end
                        end
                    end
                    if filters.empty?
                        text("(no filters — all rows visible)")
                    else
                        # One section per active filter: column name + remove button, then
                        # per-value checkboxes chunked into rows so long value sets wrap.
                        filters.each do |cf, column|
                            col_name = names[column]
                            # Sort lexicographically by label so the picker is predictable
                            distinct = shape.column_distinct_values(column)
                                .map { |v, n| {v, n, shape.filter_value_label(column, v)} }.sort_by(&.[2].downcase)
                            total_count = distinct.size
                            search_key = {shape.id, cf.column_id}
                            search_source = @filter_search[search_key] # persistent per-key Source (block-default creates once)
                            # Narrow visible values by case-insensitive substring match.
                            search_lc = search_source.get.downcase
                            visible = search_lc.empty? ? distinct : distinct.select(&.[2].downcase.includes?(search_lc))
                            # Tristate state across visible values.
                            visible_values = visible.map(&.[0]).to_set
                            selected_visible = cf.selected_values & visible_values
                            tri_state = if selected_visible.empty?
                                CrymbleUI::CheckState::Unchecked
                            elsif selected_visible.size == visible_values.size
                                CrymbleUI::CheckState::Checked
                            else
                                CrymbleUI::CheckState::Indeterminate
                            end
                            tri_label = search_lc.empty? ? "all (#{total_count})" : "all (#{visible.size}/#{total_count})"
                            captured_column = cf.column_id
                            captured_visible_values = visible_values
                            vstack(spacing: 2.0, id: "filter_row_#{cf.column_id}_#{shape.id}") do
                                control_row(8.0) do
                                    button("remove “#{col_name}” filter",
                                           padding: 3.0,
                                           id: "filter_remove_#{cf.column_id}_#{shape.id}") do
                                        shape.filter_remove(captured_column)
                                        request_rebuild
                                    end
                                    # Two-way bound: the input adopts the per-key Source, so a keystroke writes
                                    # the search value directly (no seed, no manual write-back). on_event only
                                    # carries the debounce side-effect. Every value move is a Change - Escape's
                                    # revert of the shared cell too - so a Change is what re-narrows.
                                    text_input(bind: search_source, width: 160.0, placeholder: "search…",
                                               id: "filter_search_#{cf.column_id}_#{shape.id}",
                                               on_event: ->(_v : String, ev : CrymbleUI::TextInputEvent) {
                                                   # Debounce: the chip narrowing is a full-app rebuild (~82ms);
                                                   # it waits for a typing pause. The input echoes chars immediately
                                                   # (its own render). See debounce_filter_search.
                                                   debounce_filter_search if ev.change?
                                                   nil
                                               })
                                end
                                # Adaptive wrap: flow packs as many checkboxes per row as fit
                                # the panel width, reflows on resize. Tristate "all" is the
                                # first chip so it wraps naturally with the rest.
                                flow(hspacing: 8.0, vspacing: 4.0) do
                                    checkbox(tri_label, state: tri_state,
                                             id: "filter_all_#{cf.column_id}_#{shape.id}") do
                                        current = shape.filter_state.values_of(captured_column)
                                        if tri_state == CrymbleUI::CheckState::Checked
                                            # Deselect all visible (leave hidden-but-selected alone)
                                            captured_visible_values.each { |v| current.delete(v) }
                                        else
                                            # Select all visible (add to existing)
                                            captured_visible_values.each { |v| current.add(v) }
                                        end
                                        shape.filter_set_values(captured_column, current)
                                        request_rebuild
                                    end
                                    visible.each do |value, count, shown|
                                        is_checked = cf.selected_values.includes?(value)
                                        label = "#{shown} (#{count})"
                                        checkbox(label, checked: is_checked,
                                                 id: "filter_value_#{cf.column_id}_#{value.hash}_#{shape.id}") do
                                            cur = shape.filter_state.values_of(captured_column)
                                            if cur.includes?(value)
                                                cur.delete(value)
                                            else
                                                cur.add(value)
                                            end
                                            shape.filter_set_values(captured_column, cur)
                                            request_rebuild
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            else
                text("(select a table first)")
            end
        end
        tn.children.first?.try &.hover_text = "Narrow rows by column values (autofilter: OR within column, AND between columns)"
    end

    # Filter-search typing debounce. A rebuild reconstructs the whole app (~82ms — a per-keystroke
    # freeze); the search only narrows the chip list, so coalesce rapid keystrokes into ONE rebuild
    # ~150ms after typing pauses. Mirrors the statusbar timer idiom (cancel pending, reschedule).
    # STOPGAP until the framework makes a rebuild cheap.
    private def debounce_filter_search : Nil
        if old = @filter_search_timer_id
            CrymbleUI::Widget.scheduler.cancel(old)
        end
        @filter_search_timer_id = CrymbleUI::Widget.scheduler.schedule(150.milliseconds, repeating: false) do
            @filter_search_timer_id = nil
            request_rebuild
        end
    end

    # `framed`: whether to wrap the grid in its own "Perspective" tree node. On one page it earns
    # its heading — it is one section among several. On its own tab the tab is already labelled
    # "Perspective", and repeating the word costs a line of the grid's height to say nothing.
    private def build_matrix_section(shape : ShapeState, framed : Bool = true) : Nil
        unless framed
            build_matrix_body(shape)
            return
        end
        tn = tree_node("Perspective", expanded: true, id: "matrix_#{shape.id}") do
            build_matrix_body(shape)
        end
        tn.children.first?.try &.hover_text = "(Editable) perspective of prior selections ('P' and 'E' in Shape)"
    end

    # The grid and its toolbar, without any heading of their own — shared by the framed
    # (one-page) and bare (own-tab) forms so the two cannot drift apart.
    private def build_matrix_body(shape : ShapeState) : Nil
        if shape.matrix_adapter
            vstack(spacing: 5.0) do
                control_row do
                    # "Add field" and its named variant "..." are one unbreakable item
                    hstack(spacing: 5.0) do
                        button("Add field", padding: 3.0, id: "mx_addf_#{shape.id}") { shape.add_field_simple; request_rebuild }
                        button("...", padding: 3.0, id: "mx_addf_dlg_#{shape.id}") do
                            dialog = Dialogs::AddField.new("Add new field", shape.persistency, shape.context) do |name, ref_field_lid|
                                shape.add_field_custom(name, ref_field_lid)
                                request_rebuild
                            end
                            add_dialog(dialog)
                        end
                    end
                    button("Add record", padding: 3.0, id: "mx_addr_#{shape.id}") { shape.add_record; request_rebuild }
                end

                # Matrix grid via VirtualMatrix (virtual scrolling, sticky headers, cursor nav)
            captured_shape = shape
            expanded do
                vm = widget(CrymbleUI::VirtualMatrix.new(
                    adapter: shape.matrix_adapter.not_nil!,
                    id: "matrix_grid_#{shape.id}",
                ))
                shape.matrix_adapter.try &.virtual_matrix = vm.as(CrymbleUI::VirtualMatrix)
                # Content sizing and the refusal travel together — offering a drag
                # whose result the next re-measure overwrites would be a lie.
                vm.as(CrymbleUI::VirtualMatrix).auto_size = shape.auto_size_cells
                # NOT `interactive_resize = !auto_size_cells` any more: the refusal is the
                # matrix's own, and it is per LINE. A sticky line — embrace's
                # record-label column — is never content-sized, so a drag there sticks and is
                # offered; a column the mode measures still refuses, because that drag really
                # would be overwritten. `interactive_resize` stays what it always was: a hard
                # veto for a consumer that wants no resizing at all.
                # The cut marker survives the rebuild - while the cut still holds (live_cut! ends a stale one)
                if cut_cell = live_cut!(shape)
                    vm.as(CrymbleUI::VirtualMatrix).drag_source_cell = cut_cell
                end
                vm.on_right_click_handler = ->(pos : CrymbleUI::Vec2) {
                    show_cell_context_menu(captured_shape, pos)
                    nil
                }
                vm.as(CrymbleUI::VirtualMatrix).on_cell_drop_handler = -> {
                    captured_shape.update(true)
                    request_rebuild
                    nil
                }
                # Double-click on a Drilldown cell (aggregate over >1 basic rows)
                # spawns a new Shape with filters pre-populated from the cell's
                # cluster keys. Returns true to suppress the default proxy
                # forwarding (which would try to open edit/combo mode).
                vm.as(CrymbleUI::VirtualMatrix).on_cell_activate = ->(rc : Tuple(Int32, Int32)) {
                    shape_drill_from_cell(captured_shape, rc) != nil
                }
            end
            end # vstack
        else
            text("(select a table first)")
        end
    end

    # Format a (added, removed) count pair as "+a/-r", "+a", "-r", or "" when
    # both are zero. Used in the History changes summary, mirroring git's
    # +12/-3 notation alongside filenames.
    private def format_added_removed(added : Int32, removed : Int32) : String
        return "" if added == 0 && removed == 0
        return "+#{added}" if removed == 0
        return "-#{removed}" if added == 0
        "+#{added}/-#{removed}"
    end

    # Renders a flat read-only list of records that exist at the parent commit
    # but not at the open commit — i.e. records deleted during this commit.
    # Only meaningful on a diff-Shape; build_shape_panel guards the call.
    private def build_diff_deleted_section(shape : ShapeState) : Nil
        deleted = shape.diff_deleted_records
        label = "Records deleted (#{deleted.try(&.size) || 0})"
        expanded_default = deleted && !deleted.empty?
        tn = tree_node(label, expanded: expanded_default ? true : false, id: "diff_deleted_#{shape.id}") do
            if deleted && !deleted.empty?
                # Stable field order: the order persistency.get_field_lids returned
                # at parent context when the deleted map was built (Crystal Hash
                # preserves insertion order).
                deleted.each do |(rec_lid, field_values)|
                    hstack(spacing: 8.0, id: "diff_deleted_row_#{shape.id}_#{rec_lid.to_s}") do
                        field_values.each do |_fid, val|
                            text(val.to_s)
                        end
                    end
                end
            else
                text("(none — no records were deleted in this commit)")
            end
        end
        tn.children.first?.try &.hover_text = "Records present at the parent commit but absent at the open commit — deletions this commit"
    end

    # === Shape Management ===

    # shape_add, file ops, dialog/context menu helpers → extracted files
    # === Splash Overlay ===

    def overlay_primitives(window_width : Float64, window_height : Float64) : Array(CrymbleUI::DrawPrimitive)?
        # Lazy-start the splash timer on first render so it survives slow init. Its time is the library's clock
        # (CrymbleUI::Clock): wall time in the app, the time a spec or the scorecard moves in theirs.
        splash_start = (@splash_start ||= CrymbleUI::Clock.now)
        delta = (CrymbleUI::Clock.now - splash_start).total_seconds
        return nil if delta >= SPLASH_STAGES.last

        # Start splash animation timer on first call (scheduler not available in initialize)
        start_splash_timer(splash_start) if @splash_timer_id.nil?

        # Find current stage
        stage = SPLASH_STAGES.bsearch_index { |x| x > delta } || SPLASH_STAGES.size
        stage -= 1
        v1 = SPLASH_STAGES[stage]
        v2 = SPLASH_STAGES[stage + 1]?
        gain = v2 ? (delta - v1) / (v2 - v1) : 0.0

        # Calculate alpha values for logo and flash
        alpha1 = alpha2 = 0
        case stage
        when 0 then alpha1 = (255 * gain).to_i32     # Logo fade in
        when 1 then alpha1 = 255; alpha2 = (255 * gain).to_i32  # Logo + white flash in
        when 2 then alpha1 = 255; alpha2 = (255 * (1 - gain)).to_i32  # Logo + white flash out
        when 3 then alpha1 = 255                       # Logo hold
        when 4 then alpha1 = (255 * (1 - gain)).to_i32 # Logo fade out
        end

        prims = [] of CrymbleUI::DrawPrimitive

        # Logo image centered on screen
        if alpha1 > 0
            # Logo is 800x800, display at generous size; centred on whole pixels (crymbleui draws an overlay as handed,
            # and on the window an edge exactly through a pixel centre lands on a row each driver chooses)
            logo_w, logo_h = 600.0, 600.0
            logo_x = CrymbleUI::PixelSnap.snap((window_width - logo_w) / 2.0)
            logo_y = CrymbleUI::PixelSnap.snap((window_height - logo_h) / 2.0)
            color = CrymbleUI::Color.new(255_u8, 255_u8, 255_u8, alpha1.clamp(0, 255).to_u8)
            prims << CrymbleUI::DrawImage.new(LOGO_IMAGE,
                CrymbleUI::Rect.new(logo_x, logo_y, logo_w, logo_h), color)
        end

        # White flash overlay (full screen)
        if alpha2 > 0
            color = CrymbleUI::Color.new(255_u8, 255_u8, 255_u8, alpha2.clamp(0, 255).to_u8)
            prims << CrymbleUI::FillRect.new(
                CrymbleUI::Rect.new(0.0, 0.0, window_width, window_height), color)
        end

        prims.empty? ? nil : prims
    end

    # Its own method: the block closes over splash_start (and self), and a method holding a closure makes its context
    # on every call - overlay_primitives is asked on every frame, the splash's and every one after it
    private def start_splash_timer(splash_start : Time::Instant) : Nil
        @splash_timer_id = CrymbleUI::Widget.scheduler.schedule(Time::Span.new(nanoseconds: 33_000_000), repeating: true) do
            if (CrymbleUI::Clock.now - splash_start).total_seconds >= SPLASH_STAGES.last
                if tid = @splash_timer_id
                    CrymbleUI::Widget.scheduler.cancel(tid)
                    @splash_timer_id = nil
                    # Force one clean redraw without overlay
                    root.try &.mark_needs_render
                end
            end
        end
    end

    # What a defect report says: the build, then crymble-ui's details (the fault and the compiler).
    private def defect_report(details : String) : String
        "Embrace #{Constant::Version} (build #{Constant::BuildVersion}, #{Constant::BuildMode}); #{details}"
    end

    # === Statusbar ===

    private def statusbar_info_color; CrymbleUI::Theme.current["statusbar.info"]; end
    private def statusbar_warning_color; CrymbleUI::Theme.current["statusbar.warning"]; end

    protected def set_statusbar_info(text : String)
        set_statusbar_priority(text, statusbar_info_color, 5)
    end

    protected def set_statusbar_warning(text : String)
        set_statusbar_priority(text, statusbar_warning_color, 5)
    end

    private def set_statusbar_priority(text : String, color : CrymbleUI::Color, duration : Int32)
        @statusbar_priority_text = text
        @statusbar_color = color
        @statusbar_priority_remaining = duration

        # Cancel old timer
        if old_tid = @statusbar_timer_id
            CrymbleUI::Widget.scheduler.cancel(old_tid)
        end

        show_statusbar # now - not at the timer's first tick, a second later, or at an unrelated rebuild

        # Schedule countdown via global scheduler (wakes SFML event loop)
        @statusbar_timer_id = CrymbleUI::Widget.scheduler.schedule(Time::Span.new(seconds: 1), repeating: true) do
            @statusbar_priority_remaining -= 1
            if @statusbar_priority_remaining <= 0
                @statusbar_priority_remaining = 0
                @statusbar_text = hover_status_text # what is under the mouse now: the message hid it, it may have changed
                if tid = @statusbar_timer_id
                    CrymbleUI::Widget.scheduler.cancel(tid)
                    @statusbar_timer_id = nil
                end
            end
            show_statusbar
        end
    end

    # Update the statusbar widget directly, no rebuild - the message while one counts down, else the hover text: a
    # changed text re-lays the bar out (its measure reads it; an equal text costs nothing), the colour re-renders it.
    private def show_statusbar : Nil
        return unless sb = find("statusbar").as?(CrymbleUI::StatusBar)
        if @statusbar_priority_remaining > 0
            sb.text = "(#{@statusbar_priority_remaining}) #{@statusbar_priority_text}"
            sb.text_color = @statusbar_color
        else
            sb.text = @statusbar_text
            sb.text_color = CrymbleUI::Theme.current.statusbar_text
        end
    end

end
