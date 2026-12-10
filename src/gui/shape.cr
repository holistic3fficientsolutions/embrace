# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

require "../global"
require "../tsv"
require "../table/pivot"
require "../table/filter"
require "../persistency"
require "../virtualtable"
require "../fieldlist"
require "crymble-ui"
require "./theme_colors" # registers embrace's app-owned Theme color tokens at load

# the used widgets:
require "./tablefieldpicker"
require "./matrix"
require "./vhtree"
require "./ids"
require "./fieldlist"
require "./cell"

# the windows:
require "./dialogues"
require "./placed"

include Persistency

# === VHTree Drag Data ===

class VHTreeDragData < CrymbleUI::DragData
    getter adapter : SimpleVHTreeAdapter
    def initialize(@adapter); end
    def data_type : String; "vhtree_field"; end
    def display_text : String?; @adapter.get_display_texts[1]?; end
end

# === VHTree Adapter === (the interface is Interface::GUI::VHTreeAdapter, gui/vhtree.cr)

class SimpleVHTreeAdapter
    include Interface::GUI::VHTreeAdapter
    @children2adapter = Hash(Table::VirtualTable::Tree, SimpleVHTreeAdapter).new
    @configurator : Table::VirtualTable::Configurator(Cell, BaseCell)
    protected getter node : Table::VirtualTable::Tree

    def initialize(@configurator, @context : Persistency::Context, node : Table::VirtualTable::Tree? = nil)
        @node = node || @configurator.tree
    end

    def key : String
        GUI::Ids.path_key(@node)
    end

    def inward_via : FieldLID?
        return nil unless is_table? && (parent = @node.parent) && parent.parent
        edge = @node.edge_to_parent
        edge.as?(FieldLID) unless @configurator.is_incoming[@node]
    end

    def each(&block : Interface::GUI::VHTreeAdapter ->)
        @node.each do |_, child|
            if !(own = @children2adapter[child]?)
                own = @children2adapter[child] = SimpleVHTreeAdapter.new(@configurator, @context, child)
            end
            yield(own)
        end
    end

    def get_reference : Interface::GUI::VHTreeAdapter?
        node2 = @configurator.get_reference(@node)
        node2 ? SimpleVHTreeAdapter.new(@configurator, @context, node2) : nil
    end

    def get_display_texts : Array(String)
        @configurator.display_name[@node].to_a
    end

    def is_selected? : Bool | SomeStruct
        @configurator.is_selected?(@node)
    end

    def is_selectable? : Bool
        @configurator.is_selectable?(@node)
    end

    def is_expandable? : Bool
        @configurator.is_expandable?(@node)
    end

    def toggle_select : Nil
        @configurator.toggle_select(@node)
    end

    # A field added to this node's table (its menu's Add field...), selected so the Shape shows it.
    def add_field(name : String, refers_to : FieldLID?) : Nil
        @configurator.add_field(@node, name, refers_to)
    end

    def toggle_expand : Nil
        @configurator.toggle_expand(@node)
    end

    def drag : Bool
        is_field_node = (@configurator.level[@node] % 2 != 0)
        is_selectable = @configurator.is_selectable?(@node)
        is_real_field = !@node.value.is_a?(Table::VirtualTable::PseudoFields)
        is_field_node && is_selectable && is_real_field
    end

    def is_moveable?(from : Interface::GUI::VHTreeAdapter) : Bool
        !!calc_move(from)
    end

    def calc_move_info(from : Interface::GUI::VHTreeAdapter)
        calc_move(from)
    end

    private def calc_move(from : Interface::GUI::VHTreeAdapter) : {Symbol, TableLID, FieldLID, TableLID, FieldLID, Table::VirtualTable::Tree}?
        from = from.node # attention: we overwrite initial `from`
        from_p = from.parent
        from_pp = (from_p ? from_p.parent : nil)
        from_ppp = (from_pp ? from_pp.parent : nil)
        to = @node
        to_p = to.parent
        to_pp = (to_p ? to_p.parent : nil)
        if from_p && to_p && (to_p == from_p)
            if !to.value.is_a?(Table::VirtualTable::PseudoFields) && (to != from)
                # {direction, start_table, start_field, target_table, target_field}:
                {:internal, from_p.value.as(TableLID), from.value.as(FieldLID), to_p.value.as(TableLID), to.value.as(FieldLID), to}
            else
                nil
            end
        else
            # observation: "from" is always field, we need to check cases when "to" is table
            # calculate {direction, source_table, link_field, sink_table, move_field}
            if from_p && to_p && (from_p == to_pp)
                # "from" is on the left, "to" on the right -> in configurator move to the "right"
                if @configurator.is_expanded?(to) # target should be expanded
                    if @configurator.is_incoming[to]
                        {:outwards, from_p.value.as(TableLID), to_p.value.as(FieldLID), to.value.as(TableLID), from.value.as(FieldLID), to}
                    else
                        {:inwards, to.value.as(TableLID), to.edge_to_parent.as(FieldLID), from_p.value.as(TableLID), from.value.as(FieldLID), to}
                    end
                else
                    nil
                end
            elsif from_p && from_pp && (from_ppp == to)
                # "from" is on the right, "to" on the left -> in configurator move to the "left"
                if @configurator.is_incoming[from_p]
                    {:inwards, to.value.as(TableLID), from_pp.value.as(FieldLID), from_p.value.as(TableLID), from.value.as(FieldLID), to}
                else
                    {:outwards, from_p.value.as(TableLID), from_p.edge_to_parent.as(FieldLID), to.value.as(TableLID), from.value.as(FieldLID), to}
                end
            else
                nil
            end
        end
    end

    def move(from : Interface::GUI::VHTreeAdapter) : Nil
        # handled by EmbraceApp.handle_vhtree_drop
    end

    def is_table? : Bool
        @configurator.level[@node] % 2 == 0
    end

    def is_pseudo_field? : Bool
        @node.value.is_a?(Table::VirtualTable::PseudoFields)
    end

    def field_lid : FieldLID?
        v = @node.value
        v.is_a?(FieldLID) ? v : nil
    end

    def table_lid : TableLID?
        v = @node.value
        v.is_a?(TableLID) ? v : nil
    end

    def ==(other : Interface::GUI::VHTreeAdapter)
        @node == other.node
    end

    def hash(hasher)
        @node.hash(hasher)
    end
end

# === Matrix Adapter ===

class SimpleMatrixAdapter(T, U, V)
    include Interface::GUI::MatrixAdapter(T)
    include CrymbleUI::Widgets::VirtualMatrix::MatrixAdapter

    @shape : ShapeState
    # Fired after every write, with whether it was STRUCTURAL (announce_write's answer): the app
    # rebuilds either way, and lets input queued behind a per-cell write carry on meanwhile.
    property on_data_changed : Proc(Bool, Nil)?
    # Told what a write the data refused said ("A reference cell takes a record picked from its list, not a value;
    # ignoring command"): the app shows it. A refusal is not raised from a write bridge - an editor commit can run
    # outside an event (a cell scrolled away, a rebuild), where nothing would catch it - and the write's bookkeeping
    # must run either way.
    property on_refused : Proc(String, Nil)?
    # Called on every change typed, deleted or pasted into a cell - a text cell's editor (before anything is
    # written: the value commits later) or a reference cell's list filter (which changes no value; a pick
    # does); a receiver may ignore every call after the first. Called with the painted cell (a merge's
    # top-left).
    property on_cell_edit : Proc(Int32, Int32, Nil)?
    property virtual_matrix : CrymbleUI::VirtualMatrix? = nil

    # Change animation state
    MONO_EPOCH = Time::Instant.allocate
    HIGHLIGHT_STAGES = [0.0, 0.5, 2.5, 3.0]
    @last_values = Hash({Int32, Int32}, String).new
    @current_values = Hash({Int32, Int32}, String).new
    @values_highlight_deadlines = Hash({Int32, Int32}, Float64).new
    @highlight_new_cells : Bool = false
    @highlight_changed_cells : Bool = false
    @virgin : Bool = true
    @frame_count : Int32 = 0
    @just_edited : Bool = false
    @highlight_timer_id : Int32? = nil

    def initialize(@matrix_rc : Table::Lazy::Pivot::Hierarchic(T, U, V), @persistency : Persistency::Default,
                   @shape : ShapeState)
    end

    # Swap underlying pivot (used when the first filter is added or the last removed, so the VirtualMatrix
    # binding to this adapter stays stable across rebuilds).
    def matrix_rc=(new_rc : Table::Lazy::Pivot::Hierarchic(T, U, V)) : Nil
        @matrix_rc = new_rc
        invalidate_all!
    end

    # The Shape's context for all persistency reads/writes - without it, @matrix_rc reads the base context,
    # which does not see the Shape's commits. Persistency#with_context takes it off the stack on every path, a
    # raise included: the write paths (cell_assign, cell_move) raise ConditionsNotMet by design.
    private def with_shape_context(&)
        @persistency.with_context(@shape.context) do
            yield
        end
    end

    # The size a cell's content wants, for VirtualMatrix#auto_size.
    #
    # Overrides the library default, which paints the cell to measure it. Two reasons that is
    # wrong here: `cell_paint` runs an assignability walk per cell, and it reads through
    # `cell_read`, which is NOT a plain accessor — it records every cell it touches and arms the
    # change-highlight deadlines, so measuring the grid through it would mark everything "seen"
    # and swallow the next real edit's highlight. Reads `@matrix_rc` directly instead, exactly
    # as `to_tsv` does, and renders through `display_string` so the measured string is the one
    # the user sees.
    def cell_natural_size(row : Int32, col : Int32) : NamedTuple(width: Float64, height: Float64, lines: Int32)
        with_shape_context do
            value = @matrix_rc[[row, col]]
            text = display_string(value)
            font_size = CrymbleUI::FontSizing.calculate_size(0)
            # Measured the way `cell_paint` PAINTS it — the library default does this by building
            # the widget and asking it, and this override (which exists to avoid `cell_read`'s
            # highlight side effects) has to reproduce that discrimination rather than treat every
            # cell as a TextInput:
            #
            #   a reference cell paints a COLLAPSED ComboBox — one line, whatever the value holds
            #     (doc/08-shapes.md: "contributes its width but not its line count"), and its width
            #     is the ComboBox's own, which includes the prefix it draws;
            #   a Bool paints a Checkbox, which reports no content width at all — the library
            #     default has it vote 0 deliberately, so a Bool column keeps its default width.
            #
            # Asked of the widget CLASS, never re-derived here: the chrome belongs to the widget
            # that paints it, and a copy in embrace would drift the day either changes.
            case value
            when ReferenceCell
                # The ComboBox's own font scale and chrome, not this cell's — asked of the class.
                {width:  CrymbleUI::ComboBox.content_width_for(text),
                 height: CrymbleUI::TextInput.content_height_for(text.lines.first? || "", font_size),
                 lines:  1}
            when Bool
                {width: 0.0, height: 0.0, lines: 1}
            else
                {width:  CrymbleUI::TextInput.content_width_for(text, font_size),
                 height: CrymbleUI::TextInput.content_height_for(text, font_size),
                 lines:  CrymbleUI::TextLines.of(text).line_count}
            end
        end
    end

    # === CrymbleUI MatrixAdapter implementation ===

    def cell_paint(row : Int32, col : Int32) : CrymbleUI::Widget
        value = cell_read({row, col})
        CrymbleUI::InputLog.record_paint(row, col, value.to_s) if CrymbleUI::InputLog.enabled?
        header_info = cell_get_header_info({row, col})
        text_color = header_info ? CrymbleUI::Theme.current.ruler_label : nil
        # Header cells adopt the fieldlist class palette (row = green, column =
        # blue, per-level shifted) so the perspective reads as colourfully as
        # the field list. A diff-Shape highlight, when present, wins: if this
        # cell was written at the diff target commit it keeps its diff colour.
        header_bg = header_info ? GUI::FieldClassColors.header_bg(header_info[0], header_info[1]) : nil
        bg = diff_highlight_background(row, col) || header_bg
        # v1 parity (dropped in the CrymbleUI port 70be1d0): a structurally empty
        # cell — a non-assignable dead pivot intersection — reads dimmed, so
        # "nothing goes here" stays visible. Keyed on assignability exactly like
        # v1's matrix#calc_color. A live cell - one with a value or a drill-down - reads in
        # cell.live, a neutral grey a step apart from a dead one (the plain input background was
        # one step from cell.empty; the Aggregates brown it had for a while was not v1). An empty
        # intersection typing would make a record in (Indirectly) stays dimmed: no record there.
        # ONE assignability query per painted cell. `get_assignability` is not a lookup — it
        # walks the pivot tree (two `map_index` calls, each allocating) — and this method asks
        # two different questions of it: does the cell read as structurally empty, and may its
        # editor author a line break. Asking twice doubled that walk on every data cell of
        # every rebuild.
        assignability = with_shape_context { @matrix_rc.get_assignability([row, col]) }
        has_content = assignability == Table::Lazy::Pivot::Assignability::Directly ||
                      assignability == Table::Lazy::Pivot::Assignability::Drilldown
        accepts_breaks = assignability == Table::Lazy::Pivot::Assignability::Directly ||
                         assignability == Table::Lazy::Pivot::Assignability::Indirectly
        if bg.nil? && header_info.nil?
            bg = CrymbleUI::Theme.current[has_content ? "cell.live" : "cell.empty"]
        end
        case value
        when ReferenceCell
            # The collapsed cell shows ONLY the referenced value — O(1), no dropdown build and no
            # constraint-graph eval. The full item list (fulfilling green, then breaking red) with each
            # item's rank as payload is produced by the provider on FIRST expand, so a screenful of
            # reference cells no longer pays O(visible_cells * referenced_table_size) every rebuild.
            # bg (if set) tints the collapsed cell via background_color; the picked item's rank rides
            # reconcile, so a pick after a rebuild-while-open still assigns the right reference.
            box = CrymbleUI::ComboBox.new(
                selected_text: value.value.to_s,
                background_color: bg,
                id: "rc_#{row}_#{col}",
                items_provider: -> : CrymbleUI::ComboBox::LazyItems {
                    constraint_ok  = CrymbleUI::Theme.current["constraint.ok"]
                    constraint_nok = CrymbleUI::Theme.current["constraint.nok"]
                    fulfilling = value.each_defined_fulfilling.to_a
                    breaking = value.each_defined_breaking.to_a
                    all = fulfilling + breaking
                    colors = Array(CrymbleUI::Color).new(all.size) { |i| i < fulfilling.size ? constraint_ok : constraint_nok }
                    {
                        items:    all.map(&.value.to_s),
                        colors:   colors.as(Array(CrymbleUI::Color)?),
                        selected: all.index { |rc| rc.rank == value.rank } || 0,
                        payloads: all.map(&.rank),
                    }
                }
            ) do |rank, _val|
                cell_assign_reference(row, col, rank)
            end
            # Typing into its list counts as editing this cell, as typing into a text cell's editor does.
            box.on_filter = ->(_filter : String) { @on_cell_edit.try &.call(row, col); nil }
            box
        when Bool
            # Bool cells are checkboxes (as in the pre-crymbleui ImGui build):
            # the box visualises the value and Space / double-click toggle it.
            # The cursor cell's checkbox becomes the matrix proxy, so a Space
            # keypress is forwarded to Checkbox#trigger_click, which flips the
            # box and fires this callback. We persist the negation of the value
            # captured at build time (which equals the current cell value).
            captured = value
            CrymbleUI::Checkbox.new("", checked: captured, background_color: bg, id: "bool_#{row}_#{col}") do
                cell_assign(row, col, captured ? "'false" : "'true")
            end
        else
            cell_text = display_string(value) # one source of truth for "what the user sees"
            # An EMPTY assignable cell arrives here too: `cell_read` maps Nil / NilDeadArea —
            # and everything else it does not name — to "", so every editable cell, empty or
            # not, is the one construction below. (A `when NilRecordStruct,
            # NilDeadAreaStruct, Nil` branch used to sit above this one; it was unreachable
            # for that reason and is gone.)
            ml = accepts_breaks
            # While the mode is on, the value being TYPED drives the cell's size. The
            # hook is attached unconditionally and the matrix decides — fit_cell_to_content is a
            # no-op unless auto-sizing is on, which keeps the flag in ONE place instead of two.
            # Attached after construction via the setter.
            fit_on_edit = ->(v : String, ev : CrymbleUI::TextInputEvent) {
                # An edit of this cell began: its own branch, on a change only. Escape's Change (the
                # value going back) follows the edit's own first one, so it starts nothing new.
                @on_cell_edit.try &.call(row, col) if ev.change?
                # Every value the cell shows sizes it - Escape's restore too: it is a Change, carrying
                # the value the cell went back to. Without it the line kept the size the abandoned text
                # asked for: a column stayed as wide (and a row as tall) as an edit the user explicitly
                # threw away. The shrink costs nothing extra — it is the same recorded runner-up that
                # makes every other shrink O(1).
                if ev.change?
                    if vm = @virtual_matrix
                        font_size = CrymbleUI::FontSizing.calculate_size(0)
                        vm.fit_cell_to_content(row, col,
                            CrymbleUI::TextInput.content_width_for(v, font_size),
                            CrymbleUI::TextInput.content_height_for(v, font_size),
                            CrymbleUI::TextLines.of(v).line_count)
                    end
                end
                nil
            }
            CrymbleUI::TextInput.new(value: cell_text, mode: CrymbleUI::TextInputMode::QuickEntry, text_color: text_color, background_color: bg, multiline: ml).tap do |ti|
                ti.on_event = fit_on_edit
                # One spreadsheet cell on the clipboard pastes as its value, not its TSV quoting.
                ti.paste_transform = ->TSV.single_field(String)
            end
        end
    end

    # Returns a highlight color if this cell should be diff-highlighted, nil
    # otherwise. Only fires for diff-Shapes (where shape.diff_target_commit
    # is set) and only for cells that have an entry at the target commit in
    # persistency.cells_written_at.
    # Soft yellow tint for diff-highlighted cells. Hardcoded for now — can be
    # promoted to a crymble-ui Theme entry if the color ever needs theming.
    DIFF_HIGHLIGHT_COLOR = CrymbleUI::Color.new(96_u8, 80_u8, 0_u8, 255_u8)

    private def diff_highlight_background(row : Int32, col : Int32) : CrymbleUI::Color?
        changed = @shape.diff_changed_cells
        return nil unless changed
        return nil unless changed.includes?({row, col})
        DIFF_HIGHLIGHT_COLOR
    end

    # Bridge methods: CrymbleUI uses separate params, embrace uses tuple params
    # Painting uses single-cell bounds for non-headers (cells rendered individually)
    def cell_get_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
        if cell_get_header_info(row, col)
            cell_get_bounding_box({row, col})
        else
            { {row, col}, {row, col} }
        end
    end

    # Bridge: CrymbleUI adapter cell_read (row,col) → embrace tuple cell_read
    def cell_read(row : Int32, col : Int32) : String
        cell_read({row, col}).to_s
    end

    # True while a highlight is drawn - a deadline still ahead (crymble-ui's adapter contract: false once nothing is
    # drawn, so an idle grid computes no highlight digest per frame)
    def has_active_highlights? : Bool
        now = ((CrymbleUI::Clock.now - MONO_EPOCH).total_seconds)
        @values_highlight_deadlines.any? { |_, v| v > now }
    end

    # Drag/cut uses real bounding box for ALL cells (spans full record region)
    def cell_get_drag_bounding_box(row : Int32, col : Int32) : Tuple(Tuple(Int32, Int32), Tuple(Int32, Int32))
        cell_get_bounding_box({row, col})
    end

    # Change animation: calculate alpha for white border based on elapsed time
    def cell_highlight_alpha(row : Int32, col : Int32) : UInt8
        deadline = @values_highlight_deadlines[{row, col}]?
        return 0_u8 unless deadline
        now = ((CrymbleUI::Clock.now - MONO_EPOCH).total_seconds)
        remaining = deadline - now
        return 0_u8 if remaining <= 0
        delta = HIGHLIGHT_STAGES.last - remaining
        stage = HIGHLIGHT_STAGES.bsearch_index { |x| x > delta } || HIGHLIGHT_STAGES.size
        stage -= 1
        v1 = HIGHLIGHT_STAGES[stage]
        v2 = HIGHLIGHT_STAGES[stage + 1]?
        gain = v2 ? (delta - v1) / (v2 - v1) : 0.0
        alpha = case stage
            when 0 then (255 * gain).to_i32       # fade in
            when 1 then 255                         # solid
            when 2 then (255 * (1 - gain)).to_i32   # fade out
            else 0
            end
        alpha.clamp(0, 255).to_u8
    end

    def cell_get_header_info(row : Int32, col : Int32) : Tuple(Bool, Int32)?
        cell_get_header_info({row, col})
    end

    def cell_get_name(row : Int32, col : Int32) : String
        cell_get_name({row, col})
    end

    def cell_has_content?(row : Int32, col : Int32) : Bool
        cell_has_content({row, col})
    end

    # === Which announcement does a write make? ===
    #
    # Exactly one of three outcomes, decided by the write itself — never by a fingerprint alone,
    # because a history step moves no dims, no order and no spans while every value changes.
    #
    #   silent     nothing mutated (a Drilldown/Not refusal). The repaint that clears the
    #              editor's rejected text comes from @on_data_changed, which the caller fires.
    #   per-cell   an alias-free Shape, a Directly write, unrelocated, not a header, and the
    #              structure did not move.
    #   structural everything else — including a created record, which no fingerprint can see.
    #
    # See the design notes for the measurements behind each veto.
    # The two vetoes knowable BEFORE the write: a header cell can re-group rows, and a Shape
    # that pulls fields across a reference paints one record into several rows. Both settle the
    # answer as "structural" on their own, so when either fires the caller skips the O(rows)
    # scroll-order capture entirely — a joined Shape would otherwise pay a full fingerprint on
    # every keystroke for an answer that was predetermined.
    private def may_announce_per_cell?(shape : ShapeState, index : {Int32, Int32}) : Bool
        cell_get_header_info(index).nil? && shape.alias_free?
    end

    private def capture_structure : {Array(Int32), Array(Int32)}
        rows, cols = get_scrollorder
        # Dup EACH array: get_scrollorder hands out the pivot's retained @scrollorder, and
        # Tuple#dup is shallow — dupping the tuple would compare an array with itself.
        {rows.dup, cols.dup}
    end

    private def structure_unchanged?(before : {Array(Int32), Array(Int32)}) : Bool
        rows, cols = get_scrollorder
        rows == before[0] && cols == before[1]
    end

    # Returns whether the write was structural - false for silent and per-cell.
    private def announce_write(shape : ShapeState, requested : {Int32, Int32},
                               result : {Int32, Int32}, before : {Array(Int32), Array(Int32)}?) : Bool
        return false unless @last_assign_mutated # silent: nothing was written
        # `before` is nil when the classification was already settled before the write, so the
        # O(rows) capture was skipped — see may_announce_per_cell?.
        per_cell = !before.nil? &&
                   @last_assign_kind == Table::Lazy::Pivot::Assignability::Directly &&
                   result == requested &&
                   structure_unchanged?(before)
        # The write owns its announcement: suppress the version gate's, so an edit announces
        # ONCE (it announced twice before this task — the gate plus an explicit call here).
        shape.update(suppress_announce: true)
        # The gate can install a NEW adapter (a table change landing in the same breath as a
        # write); then the announcement we suppressed was that adapter's, and ours would go to
        # an orphan. Announce on whoever the Shape holds now.
        live = shape.matrix_adapter
        if live && !live.same?(self)
            live.invalidate_all!
            true
        elsif per_cell
            invalidate_cell!(requested[0], requested[1])
            refit_cell(requested[0], requested[1])
            false
        else
            invalidate_all!
            true
        end
    end

    # A COMMITTED write re-fits its own cell, so content sizing follows EVERY editor.
    #
    # The per-keystroke hook (cell_paint's `fit_on_edit`) is attached to the TextInput, because
    # typing has to resize live. A reference cell paints a ComboBox and a bool paints a Checkbox;
    # their writes never went through that hook, so with the mode on, pointing a reference at a
    # longer value left the column at its old width and cut the value - until the mode was toggled
    # off and on, which re-measures everything (field report 2026-09-22).
    #
    # Asks the ADAPTER for the size rather than measuring text here: `cell_natural_size` is the
    # same measurement `flush_auto_size` uses, and it already discriminates a dropdown from a text
    # cell (a reference votes width but not lines). One owner, so the incremental path and the
    # sweep cannot disagree about what a cell needs.
    #
    # Only on the per-cell branch: the structural branch re-measures the whole grid anyway. And
    # `fit_cell_to_content` is a no-op while the mode is off, which keeps the flag in ONE place.
    private def refit_cell(row : Int32, col : Int32) : Nil
        return unless vm = @virtual_matrix
        natural = cell_natural_size(row, col)
        vm.fit_cell_to_content(row, col, natural[:width], natural[:height], natural[:lines])
    end

    def cell_assign(row : Int32, col : Int32, value : String) : Tuple(Int32, Int32)
        converted = CellHelper.convert(value)
        return {row, col} unless converted
        reset_write_signal
        before = may_announce_per_cell?(@shape, {row, col}) ? capture_structure : nil
        result = @persistency.with_context(@shape.context) do
            cell_assign({row, col}, converted[0])
        rescue ex : ConditionsNotMet
            @on_refused.try &.call(ex.message || "")
            {row, col}
        end
        CrymbleUI::InputLog.record_write(row, col, value) if CrymbleUI::InputLog.enabled?
        structural = announce_write(@shape, {row, col}, result, before)
        @on_data_changed.try &.call(structural)
        result
    end

    # Assign a reference cell by rank (used by ComboBox selection callback)
    def cell_assign_reference(row : Int32, col : Int32, rank : Int32) : Tuple(Int32, Int32)
        @just_edited = true
        reset_write_signal
        before = may_announce_per_cell?(@shape, {row, col}) ? capture_structure : nil
        result = @persistency.with_context(@shape.context) do
            current = @matrix_rc[{row, col}.to_a]
            if current.is_a?(ReferenceCell)
                cell_assign({row, col}, repointed(current, rank))
            else
                {row, col}
            end
        rescue ex : ConditionsNotMet
            @on_refused.try &.call(ex.message || "")
            {row, col}
        end
        structural = announce_write(@shape, {row, col}, result, before)
        @virtual_matrix.try &.set_cursor(result[0], result[1])
        @on_data_changed.try &.call(structural)
        result
    end

    def cell_move(from_row : Int32, from_col : Int32, to_row : Int32, to_col : Int32) : Tuple(Int32, Int32)
        @just_edited = true
        with_shape_context { cell_move({from_row, from_col}, {to_row, to_col}) }
    end

    def version : Int32
        @matrix_rc.version
    end

    def start_frame : Nil
        @last_values, @current_values = @current_values, Hash({Int32, Int32}, String).new
        # Suppress highlights on the topmost (focused) panel — only show on background shapes
        is_top = false
        if vm = @virtual_matrix
            w = vm.as(CrymbleUI::Widget)
            while w = w.parent
                if w.is_a?(CrymbleUI::WindowPanel)
                    is_top = w.topmost?
                    break
                end
            end
        end
        if @virgin || @just_edited || is_top
            @highlight_new_cells = false
            @highlight_changed_cells = false
            @just_edited = false
        else
            @highlight_new_cells = true
            @highlight_changed_cells = true
        end
        @virgin = false
        # Garbage collect expired deadlines and manage animation timer
        @frame_count += 1
        now = ((CrymbleUI::Clock.now - MONO_EPOCH).total_seconds)
        if @frame_count % 100 == 0
            @values_highlight_deadlines.reject! { |_, v| v < now }
        end
        # Start animation timer when new highlights appear (self-cancels when done)
        has_active = !@values_highlight_deadlines.empty? && @values_highlight_deadlines.any? { |_, v| v > now }
        if has_active && @highlight_timer_id.nil?
            before = nil.as(Float64?)
            @highlight_timer_id = CrymbleUI::Widget.scheduler.schedule(100.milliseconds, repeating: true) do
                t = ((CrymbleUI::Clock.now - MONO_EPOCH).total_seconds)
                last, before = before, t
                still_active = @values_highlight_deadlines.any? { |_, v| v > t }
                if still_active
                    # The grid is told whenever the drawn highlight changes (its adapter contract): on the fade
                    # stages (0-0.5s and 2.5-3.0s) and on the tick a fade-in reaches full since the last one - or on
                    # the first tick, when it comes after the fade-in ended - not through the solid hold
                    needs_redraw = @values_highlight_deadlines.any? do |_, deadline|
                        elapsed = HIGHLIGHT_STAGES.last - (deadline - t)
                        reached_full = elapsed >= HIGHLIGHT_STAGES[1] &&
                                       (last.nil? || HIGHLIGHT_STAGES.last - (deadline - last) < HIGHLIGHT_STAGES[1])
                        elapsed < HIGHLIGHT_STAGES[1] || elapsed > HIGHLIGHT_STAGES[2] || reached_full
                    end
                    @virtual_matrix.try &.mark_cursor_overlay_dirty if needs_redraw
                else
                    if tid = @highlight_timer_id
                        CrymbleUI::Widget.scheduler.cancel(tid)
                        @highlight_timer_id = nil
                    end
                    @virtual_matrix.try &.mark_cursor_overlay_dirty
                end
            end
        end
    end

    def get_scrollorder : {Array(Int32), Array(Int32)}
        order = with_shape_context { @matrix_rc.get_scrollorder }
        log_sticky_header_seam(order) if CrymbleUI::Diagnostics.sticky_log?
        order
    end

    # THE SEAM between this adapter and the matrix, on demand: `CRYMBLE_STICKY_LOG=1`.
    #
    # Stickiness has no flag — it is the trailing run of the scroll order that forms {0..N-1}. A
    # row-SPANNING header in a column outside that run reaches the matrix as ordinary scrolling
    # content, and the matrix then computes its clipped disposition only at layout, so a group
    # label freezes instead of drifting through its span. crymbleui cannot catch this (its specs and
    # its demo declare stickiness correctly) and `spec/table/pivot_spec.cr` only checks the pivot's
    # arithmetic, so this line is the only place the two halves meet.
    private def log_sticky_header_seam(order) : Nil
        rows, cols = order
        sticky = Set(Int32).new
        cols.reverse_each do |idx|
            probe = sticky.dup << idx
            break unless probe == (0...probe.size).to_set
            sticky = probe
        end
        offenders = [] of String
        rows.each do |r|
            cols.each do |c|
                bb = cell_get_bounding_box({r, c})
                next unless bb[0][0] != bb[1][0]
                hdr = cell_get_header_info({r, c})
                offenders << "{#{r},#{c}}#{hdr ? "hdr" : "plain"}" unless sticky.includes?(c)
            end
        end
        STDERR.puts "[seam] cols=#{cols} sticky_tail=#{sticky.to_a.sort} " \
                    "row_spanning_outside_tail=#{offenders.first(8)}"
    end

    def cell_get_header_info(index : {Int32, Int32}) : {Bool, Int32}?
        with_shape_context { @matrix_rc.get_header_info(index.to_a) }
    end

    def cell_get_bounding_box(index : {Int32, Int32}) : { {Int32, Int32}, {Int32, Int32} }
        with_shape_context do
            res = @matrix_rc.get_bounding_box(index.to_a)
            { {res[0][0], res[0][1]}, {res[1][0], res[1][1]} }
        end
    end

    def cell_get_name(index : {Int32, Int32}) : String
        with_shape_context { @matrix_rc.hyperplane_get_name(1, index.to_a) }
    end

    # The Shape's rendered grid as TSV — the WHOLE rectangle, exactly as painted:
    # header bands included, dead intersections included (as empty fields). There is
    # no header/data discrimination, and that is deliberate: a Shape may be a pivot,
    # a kanban board or a floor plan, so it has no canonical header row to separate
    # out, and per-cell filtering would drop a different number of cells from each
    # row and destroy the column alignment.
    #
    # Rulers are excluded — they are regenerable coordinates, not content.
    #
    # The context is pushed ONCE around the whole walk rather than per cell: every
    # read here is lazy and context-dependent, and `size` itself routes through the
    # same helper, so a per-cell push would repeat the work `size` already needs.
    # Reads `@matrix_rc` DIRECTLY rather than through `cell_read`: that method is not
    # a plain accessor — it records every cell it touches in @current_values and arms
    # the change-highlight deadlines, so exporting through it would mark the whole
    # grid "seen" and swallow the next real edit's highlight.
    def to_tsv : String
        with_shape_context do
            rows, cols = size
            TSV.encode(Array.new(rows) { |r| Array.new(cols) { |c| display_string(@matrix_rc[[r, c]]) } })
        end
    end

    # What the user sees in a cell, as text. A PURE mapper over an already-read
    # value — deliberately not an index-taking reader, which would cost a second
    # pivot read per painted cell on the render path.
    #
    # Bool becomes the `'true` / `'false` literal rather than "true"/"false" so it
    # survives a clipboard round trip: CellHelper.convert only produces a Bool from
    # the apostrophe form, so plain "true" would come back as a String and silently
    # strip the column's checkboxes.
    #
    # A ReferenceCell recurses on its referenced value rather than calling `.to_s`,
    # for the same reason: `.value` is a BaseCell, and a Bool-valued reference must
    # reach the `'true` arm too. The recursion terminates because a
    # ReferenceCell(BaseCell) cannot nest another ReferenceCell.
    def display_string(value : T) : String
        case value
        when ReferenceCell then display_string(value.value.as(T))
        when Bool          then value ? "'true" : "'false"
        when Nil           then ""
        when NilRecordStruct, NilDeadAreaStruct then "" # no record / dead pivot intersection
        else                    value.to_s
        end
    end

    def cell_read(index : {Int32, Int32}) : T
        with_shape_context do
            res = @matrix_rc[index.to_a]
            # Normalize for change comparison (catches RC renames + header reorder)
            val = res.is_a?(ReferenceCell) ? "#{res.rank}-#{res.value}" : res.to_s
            @current_values[index] = val

            # Detect changes for highlight animation
            highlight = if !@last_values.has_key?(index) && !val.empty?
                @highlight_new_cells
            elsif @last_values[index]? != val
                @highlight_changed_cells
            else
                false
            end

            if highlight
                @values_highlight_deadlines[index] = ((CrymbleUI::Clock.now - MONO_EPOCH).total_seconds) + HIGHLIGHT_STAGES.last
            end

            case res
            when String, Int64, Float64, ReferenceCell, Bool
                res
            when Nil, NilDeadArea
                ""
            else
                ""
            end
        end
    end

    # Which assignability branch the last write took, and whether it mutated anything. The
    # announcement classifier needs both, and NEITHER can be recovered afterwards:
    # re-querying get_assignability once the Indirectly branch has run hyperplane_add answers
    # Directly, so a record-creating write would never be classified structural. The mismatch
    # path below adds, then is rolled back before raising (the store moved all the same), which
    # is why "did it mutate" is tracked separately from "did it raise".
    @last_assign_kind : Table::Lazy::Pivot::Assignability? = nil
    @last_assign_mutated : Bool = false

    # Every write bridge clears the pair before it starts. Without this, a bridge path that
    # never reaches `cell_assign` — the non-ReferenceCell branch and the rescue in
    # `cell_assign_reference` — would let `announce_write` classify using the PREVIOUS write's
    # outcome, and announce a per-cell repaint for a cell nothing touched.
    private def reset_write_signal : Nil
        @last_assign_kind = nil
        @last_assign_mutated = false
    end

    def cell_assign(index : {Int32, Int32}, value : T) : {Int32, Int32}
        @just_edited = true
        index_a = index.to_a
        kind = @matrix_rc.get_assignability(index_a)
        @last_assign_kind = kind
        @last_assign_mutated = false
        case kind
        when Table::Lazy::Pivot::Assignability::Directly
            res = @matrix_rc[index_a] = value
            @last_assign_mutated = true
        when Table::Lazy::Pivot::Assignability::Indirectly
            # the cell the record's value lands in is known only once it exists (an empty slot routes to no column), so
            # a value of the other kind is refused after the add: the transaction takes the record back, and the
            # filter's ticks that showed it go with it. A refused write of a fitting value keeps the record and its
            # ticks.
            before = @shape.filter_mark
            res = index_a
            @last_assign_mutated = true # the store moved, even on the raise path below
            begin
                @persistency.transaction do
                    res = @matrix_rc.hyperplane_add(0, index_a)
                    unless @matrix_rc[res].is_a?(ReferenceCell) == value.is_a?(ReferenceCell)
                        raise ConditionsNotMet.new(Table::Lazy::Pivot::Hierarchic::REFERENCE_MISMATCH)
                    end
                end
            rescue ex
                @shape.filter_state.take_back(before)
                raise ex
            end
            res = @matrix_rc[res] = value
        else
            raise ConditionsNotMet.new("No assignment possible")
        end
        {res[0], res[1]}
    end

    # Set cell to undefined: rank=0 for reference cells, nil for normal cells
    def cell_set_undefined(index : {Int32, Int32}) : {Int32, Int32}
        current = @matrix_rc[index.to_a]
        if current.is_a?(ReferenceCell)
            cell_assign(index, repointed(current, 0))
        else
            cell_assign(index, nil)
        end
    end

    # The reference `cell` pointing at `rank`, as a new cell: the one read is the table's own, and a write the store
    # refuses must leave it showing what is stored.
    private def repointed(cell : ReferenceCell, rank : Int32) : ReferenceCell
        cell.dup.tap(&.rank = rank)
    end

    def cell_insert(index : {Int32, Int32}) : {Int32, Int32}
        # Route the persistency write through the Shape's pinned context so
        # the new record lands on the Shape's open commit (not whatever
        # context happens to be on top of the global stack at click time).
        # Same fix as cell_assign / cell_move; without it diff-Shapes (which
        # read the Shape's @context) miss inserts done in another shape.
        with_shape_context { @matrix_rc.hyperplane_add(0, index.to_a) }
        {index[0], index[1]}
    end

    def cell_delete(index : {Int32, Int32}) : Nil
        with_shape_context { @matrix_rc.hyperplane_remove(0, index.to_a) }
    end

    def cell_transform_to_name(index : {Int32, Int32}) : Nil
        with_shape_context { @matrix_rc.hyperplane_remove(0, index.to_a, transform_to_names: true) }
    end

    def cell_has_content(index : {Int32, Int32}) : Bool
        with_shape_context do
            stat = @matrix_rc.get_assignability(index.to_a)
            stat == Table::Lazy::Pivot::Assignability::Directly || stat == Table::Lazy::Pivot::Assignability::Drilldown
        end
    end

    def cell_move(from : {Int32, Int32}, to : {Int32, Int32}) : {Int32, Int32}
        res = @matrix_rc.hyperplane_move(0, from.to_a, to.to_a)
        {res[0], res[1]}
    end
end

# === Fieldlist Adapter ===

class FieldlistAdapter
    include Interface::GUI::FieldlistAdapter(FieldlistCell)

    def initialize(@table : Table::Lazy::Raw::Base(FieldlistCell))
    end

    def version : Int32
        @table.version
    end

    def size : Int32
        @table.size[0]
    end

    def cell_read(index : Index) : FieldlistCell | Classes
        cell = @table[[index[0], index[1].value]]
        index[1] == Columns::Class ? Classes.from_value(cell.as(Int64)) : cell
    end

    def cell_assign(index : Index, value : FieldlistCell | Classes) : Nil
        @table[[index[0], index[1].value]] = value.is_a?(Classes) ? value.value.to_i64 : value
    end
end

# === Shape State ===
# Shape holds all business logic state for one editable perspective on the database.
# Rendering is done by EmbraceApp.build() using CrymbleUI DSL.

class ShapeState
    BRANCH_TIPS_NAMES = ["Mainline"] + Array.mix(%w(Andes Atlantic Berlin Brooklyn Cairo Colorado Delhi Denali Dublin Everest Florida Geneva Giza Himalaya Hudson India Ireland Jamaica Jordan Kenya Kilimanjaro Kyoto Lisbon London Madrid Mars Milan Missouri Monaco Montana Moscow Munich Nairobi Nile Norway Oxford Pacific Paris Pisa Pluto Portland Prague Quebec Rhine Rome Sahara Saturn Seville Shanghai Sicily Sydney Thames Tokyo Toronto Tuscany Uganda Utah Vatican Venice Venus Vienna Wales Warsaw Yukon Zurich Alps Rockies Congo Danube Seine Tigris Euphrates Fuji Pyrenees Apennines Kalahari Mojave Ganges Yangtze Mekong Mississippi Victoria Ontario Erie Michigan Superior Baikal Caspian Jupiter Mercury Neptune Ceres Orion Polaris Sirius Andromeda Betelgeuse Cassiopeia Draco Pegasus Ursa Lyra Hydra Taurus Libra Virgo Gemini Scorpius Sagittarius Capricorn Aquarius Pisces Appalachia Baltic Caucasus Crimea Galilee Patagonia Savannah Tasmania Thessaly Tirol Zanzibar Aegean Appalachia Balkans Carpathians Dinarides Dolomites Jura Karakoram Kunlun Pamirs Pontic Rhodope Tian Urals Zagros Pyrenees Atlas Sierra K2 Annapurna Kangchenjunga Shasta Rainier Elbrus Kinabalu Mauna Montserrat Sunda Java Sumatra Borneo Newfoundlands Tasmania Madagascar Mallorca Greenland Corsica Crete Sardinia Maldives Bahamas Barbados Bermuda Fiji Samoa Tahiti Tonga Vanuatu Aruba Cayman Falkland Faroe Galápagos Canary Hawaii Kodiak Orkney Shetland Skye Mull Jura Capri Mykonos Rhodes Santorini Lesbos Ithaca Crete Malta Gozo Zanzibar Seychelles).uniq.group_by { |name| name[0] }.map { |k, v| v })

    @@shape_counter = 0
    getter number : Int32 # stable per-shape ordinal, stamped once at creation — restores v1's window
    # number (the CrymbleUI port dropped it, so every shape rendered an identical "Shape"). Monotonic,
    # never reused (matching v1's IDContainer), so it survives other shapes closing.
    property title : String
    property open : Bool = true
    getter id : String
    getter persistency : Persistency::Default
    property context : Persistency::Context

    # Where the Shape's panel opens (EmbraceApp#place_shape): its order among the open Shapes (Placed), and its
    # cascade - the step the next one steps from, and the origin it asks - set together by open_at. Unplaced until
    # its first build; a duplicate starts unplaced.
    include Placed
    getter cascade : {step: Int32, origin: {x: Float64, y: Float64}}? = nil

    def open_at(slot : Int32, step : Int32, origin : {x: Float64, y: Float64}) : Nil
        place(slot)
        @cascade = {step: step, origin: origin}
    end

    @version : Int32? = nil
    @configurator : Table::VirtualTable::Configurator(Cell, BaseCell)? = nil
    @fieldlist : Table::Lazy::Fieldlist(FieldlistCell, Cell)? = nil
    getter fieldlist : Table::Lazy::Fieldlist(FieldlistCell, Cell)?
    getter table_lid : TableLID? = nil
    @matrix_userdata_rc : Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell)? = nil
    @mirror_aggregates = true
    # Cell sizes follow the content instead of the user's drags. Off by default — the
    # 2026-08-10 decision that row height stays user-controlled still governs the unchecked
    # state, which is the default one.
    @auto_size_cells = false
    @commit_leaves = Array(CommitLID).new
    @commit_path = Array(CommitLID).new
    @commit_leaf_rank = -1
    @cursor_rc = {0, 0}
    # The Shape's filters: the one State every Filtered of this Shape applies, so a widening (a record added that a
    # filter would hide) ticks its values here, where the Filter section reads them
    getter filter_state = Table::Lazy::Filter::State.new
    # Told the status line a widening says (listen_to_filter); the app shows it
    property on_info : Proc(String, Nil)?

    # A filter on a column that has none. A filter names its column by the column's stable id (`column_id`), so it
    # stays on its field whatever moves the columns.
    def filter_add(column_id : Int32, values : Set(Cell) = Set(Cell).new) : Nil
        @filter_state.add(column_id, values)
        invalidate_filter
    end

    def filter_remove(column_id : Int32) : Nil
        @filter_state.remove(column_id)
        invalidate_filter
    end

    # The values a column's filter keeps
    def filter_set_values(column_id : Int32, values : Set(Cell)) : Nil
        @filter_state.set_values(column_id, values)
        invalidate_filter
    end

    # Each filter with its column's position now: `State#resolve`, which drops a filter whose field left the Shape.
    # Asked by the Filter section at every rebuild - outside any table read - so it is where a Shape whose last filter
    # was dropped (in a read, which builds nothing) loses its Filtered too: the one `invalidate_filter` path.
    def filters : Array({Table::Lazy::Filter::ColumnFilter, Int32})
        filters = Array({Table::Lazy::Filter::ColumnFilter, Int32}).new(@filter_state.size)
        vt = @unfiltered_vt || return filters
        @filter_state.resolve(vt) { |cf, column| filters << {cf, column} }
        invalidate_filter unless filtered_as_filters?
        filters
    end

    # The stable id of the column at this position - what a filter names its column by
    def column_id(column : Int32) : Int32
        typed_vt.hyperplane_get_id(1, [0, column]).not_nil!
    end

    # Every column's stable id, in the columns' order
    def column_ids : Set(Int32)
        typed_vt.hyperplane_get_ids(0)
    end

    # The token a write that may add a record takes before it, for `take_back` (`State#mark`)
    def filter_mark : Int32
        @filter_state.mark(typed_vt)
    end

    def filter_clear! : Nil
        @filter_state.clear
        invalidate_filter
    end

    # A filter value as the Filter section and the status line name it: a reference by the value it shows, no value
    # "(empty)", no record "(no <the path to its table>)" ("(no Home ► Cities)", "(no People)"), anything else as it
    # reads (a Bool "true" / "false"; the grid draws a checkbox)
    def filter_value_label(column_index : Int32, value : Cell) : String
        case value
        when ReferenceCell   then filter_value_label(column_index, value.value.as(Cell))
        when Nil             then "(empty)"
        when NilRecordStruct then "(no #{typed_vt.record_path(column_index)})"
        else                      value.to_s
        end
    end

    # A widening said in one status line, naming each filter it ticked and the value, as the Filter section labels it:
    # "Filter Age now also shows (empty), filter Home now also shows (no reference), so the new record is visible".
    # Called last in each constructor, on the State the Shape owns from then on.
    private def listen_to_filter : Nil
        @filter_state.on_widen = ->(ticks : Array({Int32, Cell})) do
            names = column_names
            ids = typed_vt.hyperplane_get_ids(0)
            said = ticks.map_with_index do |(column_id, value), i|
                column = ids.index(column_id).not_nil!
                "#{i == 0 ? "Filter" : "filter"} #{names[column]} now also shows #{filter_value_label(column, value)}"
            end
            @on_info.try &.call("#{said.join(", ")}, so the new record is visible")
            nil
        end
    end

    # What a pending cell cut was made against: the pivot the grid shows, HELD and compared with same? (the first
    # filter added or the last removed builds a new one without moving any version - any other filter edit moves
    # its version, a table switch moves both - and an object_id
    # could be reused once the old one is collected, so holding it keeps a replaced pivot alive until the cut
    # is checked), and its version read in this Shape's context: the pivot's content token, the Shape's READ
    # version - a change to anything its pivot reads moves it (a value it lays out, a grouping, filter or sort
    # column, a reference), and so do metadata writes, history steps, commits and perspective changes; a write
    # to a field it does not read, or on a commit its context does not see, does not.
    record CutStamp, pivot : Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell), version : Int32 do
        def unchanged_from?(other : CutStamp) : Bool
            pivot.same?(other.pivot) && version == other.version
        end
    end

    # The stamp a cut made now carries; nil while the Shape shows no grid.
    def cut_stamp : CutStamp?
        rc = @matrix_userdata_rc || return nil
        @persistency.with_context(@context) { CutStamp.new(rc, rc.version) }
    end

    # A filter edit. The pivot's Filtered re-selects by itself (its State's token), so only a chain that gains or loses
    # its Filtered - Filter.apply makes none for no filter - is built anew and swapped into the existing
    # matrix_adapter (the VirtualMatrix's binding stays); either way the grid is told its structure moved.
    protected def invalidate_filter : Nil
        cfg = @configurator
        fl = @fieldlist
        adapter = @matrix_adapter
        return unless cfg && fl && adapter
        if filtered_as_filters?
            adapter.invalidate_all!
            return
        end
        vt = cfg.run
        @unfiltered_vt = vt
        filtered = Table::Lazy::Filter.apply(vt, @filter_state)
        new_rc = Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell).new(filtered, fl)
        @matrix_userdata_rc = new_rc
        adapter.matrix_rc = new_rc
    end

    # Whether the grid's pivot reads a Filtered exactly while the Shape has a filter (Filter.apply makes none for none)
    private def filtered_as_filters? : Bool
        @matrix_userdata_rc.try(&.parent.is_a?(Table::Lazy::Filter::Filtered)) == !@filter_state.empty?
    end

    getter widget_table_picker : GUI::Widget::TablePicker
    getter vhtree_adapter : SimpleVHTreeAdapter? = nil
    getter matrix_adapter : SimpleMatrixAdapter(Cell, BaseCell, FieldlistCell)? = nil
    getter fieldlist_adapter : FieldlistAdapter? = nil

    # The Shape's VirtualTable as what it is (unfiltered_vt is typed as a plain table for the pivot).
    private def typed_vt : Table::VirtualTable::VirtualTable(Cell, BaseCell)
        @unfiltered_vt.not_nil!.as(Table::VirtualTable::VirtualTable(Cell, BaseCell))
    end

    # The logical key of fieldlist row `ri` - the configurator node of the column it arranges, as
    # GUI::Ids.path_key. Once a row has been read (the read brings the fieldlist up to date, dropping
    # rows whose column is gone) every row has a column, so a missing one is a bug and RAISES.
    def field_key(ri : Int32) : String
        fieldlist = @fieldlist || raise "Shape '#{@title}' has no field list"
        vt = typed_vt
        col_id = fieldlist.column_id(ri)
        node = vt.column_node?(col_id) || raise "field list row #{ri} (column id #{col_id}) has no column"
        GUI::Ids.path_key(node)
    end

    # The logical key of grid cell {r, c}'s column (GUI::Ids.path_key); nil on a dead cell. A READ, run
    # in this Shape's context with Persistency#with_context, which discards the popped context -
    # never copy that into a write path, where the context must be written back.
    def cell_key(r : Int32, c : Int32) : String?
        rc = @matrix_userdata_rc || return nil
        vt = typed_vt
        @persistency.with_context(@context) do
            col_id = rc.hyperplane_get_id(1, [r, c]) || return nil
            vt.column_node?(col_id).try { |node| GUI::Ids.path_key(node) }
        end
    end

    # The value grid cell {r, c} holds, read from the pivot directly - never through the matrix
    # adapter's cell_read, which records what it serves and arms change highlights. A read (see cell_key).
    def cell_value(r : Int32, c : Int32) : Cell
        rc = @matrix_userdata_rc || raise "Shape '#{@title}' shows no grid"
        @persistency.with_context(@context) { rc[[r, c]] }
    end

    # The grid shows one record per row: Rank is the only row header (stored level 0), nothing is a
    # column header, and every other shown field is an aggregate.
    def detail_layout? : Bool
        fieldlist = @fieldlist || return false
        (0...fieldlist.size[0]).all? do |ri|
            klass = fieldlist[[ri, Table::Lazy::Pivot::FieldlistColumns::Class.value]]
            level = fieldlist[[ri, Table::Lazy::Pivot::FieldlistColumns::Level.value]]
            case klass
            when Table::Lazy::Pivot::Classes::Row.value    then field_key(ri) == "Rank" && level == 0
            when Table::Lazy::Pivot::Classes::Column.value then false
            else                                               true
            end
        end
    end
    getter fieldlist_data : Table::Lazy::Fieldlist(FieldlistCell, Cell)? = nil
    def configurator_ref : Table::VirtualTable::Configurator(Cell, BaseCell)?
        @configurator
    end

    # The configurator row with this logical key (GUI::Ids.path_key); nil once the Shape no longer has it.
    def configurator_node(key : String) : Interface::GUI::VHTreeAdapter?
        @vhtree_adapter.try { |root| node_with_key(root, key) }
    end

    private def node_with_key(node : Interface::GUI::VHTreeAdapter, key : String) : Interface::GUI::VHTreeAdapter?
        return node if node.key == key
        found = nil.as(Interface::GUI::VHTreeAdapter?)
        node.each { |child| found ||= node_with_key(child, key) }
        found
    end

    def initialize(@title : String, @persistency : Persistency::Default, @context : Context = Context.new, @table_lid : TableLID? = nil)
        @id = "shape_#{object_id}"
        @number = (@@shape_counter += 1)
        # Pass @table_lid so callers (e.g. shape_add_for_table) that spawn a
        # Shape pre-selected on a specific table actually see that table —
        # otherwise the TablePicker defaulted to the prefill and @table_lid
        # was effectively ignored.
        @widget_table_picker = GUI::Widget::TablePicker.new(@persistency, @context, lid: @table_lid, allow_create: true, suppress_empty: true, prefill_table: true)
        update(true)
        listen_to_filter
    end

    # Clone constructor for duplicating shapes
    protected def initialize(@title : String, other : ShapeState)
        @id = "shape_#{object_id}"
        @number = (@@shape_counter += 1)
        @persistency = other.@persistency
        @context = other.@context.writable_dup # a duplicate (or drill) of a Shape showing changes is an ordinary Shape
        @widget_table_picker = GUI::Widget::TablePicker.new(@persistency, @context, lid: other.@table_lid, allow_create: true, suppress_empty: true, prefill_table: true)
        # Duplicates start with the same filters, in a State of their own: they diverge on edit
        @filter_state = other.@filter_state.dup
        # Unconditionally, unlike the adapter's dragged sizes below: those sit inside the
        # `if configurator && fieldlist` branch, and a duplicate of a table-less Shape must
        # still remember the mode. (`mirror_aggregates` is NOT copied at all — it is the wrong
        # sibling to imitate here.)
        @auto_size_cells = other.@auto_size_cells
        if !other.@configurator.nil? && !other.@fieldlist.nil?
            @configurator = other.@configurator.not_nil!.clone(false)
            # Re-pin the cloned Configurator to THIS shape's context (not other's).
            @configurator.not_nil!.context = @context
            vt = @configurator.not_nil!.run
            @fieldlist = other.@fieldlist.not_nil!.clone(vt)
            setup_adapters(vt)
            # Copy user-adjusted column/row sizes from old adapter
            if old_adapter = other.@matrix_adapter
                if new_adapter = @matrix_adapter
                    new_adapter.custom_col_widths = old_adapter.custom_col_widths.try(&.dup)
                    new_adapter.custom_row_heights = old_adapter.custom_row_heights.try(&.dup)
                end
            end
        end
        # Inherit @commit_path so update() finds the copied current_commit ON the branch (not a
        # "new_branch") and preserves the navigated history position — a dup of a shape viewing
        # @Mainline 2/4 stays at 2/4 instead of jumping to the tip 4/4. update() re-derives
        # leaves/path/rank; only this pre-check read of @commit_path (see update, "if @commit_path.index")
        # needs to be seeded so the copied current_commit isn't misread as a new branch.
        @commit_path = other.@commit_path.dup
        update(true)
        listen_to_filter
    end

    # May a single-cell write be announced per-cell in this Shape?
    #
    # Only if no displayed column was reached through a reference. A pulled-in column makes one
    # RECORD paint into several cells (two rows referencing the same city show that city's
    # fields twice), so a per-cell announcement would leave the siblings stale. Keyed on the
    # column's PATH, not its field's table: a column can reference its way back to the base
    # table and still alias, which is exactly what `column_identity`'s own comment warns about
    # ("the same FieldLID can occur via different reference paths").
    #
    # The other aliasing direction — one CELL fed by several records — cannot produce a
    # per-cell announcement at all: such a cell is a Drilldown, and writing it is refused.
    #
    # Fails CLOSED: without a configurator or a built VirtualTable it answers false, because
    # "cannot prove it" must not read as "safe". The `vt.size` call is not decoration — it is
    # what makes the answer current: `user_ids` is repopulated by VirtualTable#update, NEVER by
    # Configurator#update, so reading the Configurator alone would answer from whatever the last
    # VT build left behind. Both calls are version-gated, so on a write path where the pivot was
    # already refreshed this costs a gate check, and the refresh it may trigger is the one the
    # repaint needs anyway.
    def alias_free? : Bool
        vt = @unfiltered_vt
        cfg = @configurator
        return false unless vt && cfg
        vt.size # forces VirtualTable#update -> user_ids is current for the predicate below
        cfg.columns_are_unreferenced?
    end

    def dup_shape(newtitle : String) : ShapeState
        ShapeState.new(newtitle, self)
    end

    # Why a Shape showing changes writes nothing: it is a perspective on the open commit's changes, and its
    # context is a read-only window (Context#read_only_clone) - the store refuses every write made through it, from
    # any gesture or command, and the status bar shows this.
    READ_ONLY = "This Shape shows a commit's changes and is read-only - Duplicate Shape (Ctrl+D) gives an editable one"

    # Spawn a Shape whose matrix shows ONLY the cells modified in this Shape's
    # current open commit. Meta reads (records, fields, names, Rank) remain
    # fully visible so the matrix structure stays intact; net reads are clamped
    # to the single open commit so untouched cells render as nil.
    #
    # Returns nil if there's no open commit yet (fresh persistency).
    #
    # Semantics: diff-Shape is NOT context-clamped. Cells show their actual
    # values (including unchanged ones from earlier commits). Changed cells
    # get a coloured background in cell_paint. Optionally, rows are filtered
    # to records with writes at the target commit (default on; toggleable).
    # Fieldlist is normalized so each matrix row = one record (clean lookup).
    def spawn_diff_shape : ShapeState?
        open_commit = @context.current_commit
        return nil if open_commit == MetaFieldLIDs::RootCommit
        path = @persistency.get_commit_path(open_commit)
        return nil if path.size < 2
        parent_commit = path[-2]

        diff = ShapeState.new("#{@title} ▸ diff", @persistency, @context.read_only_clone(READ_ONLY), @table_lid)
        diff.diff_target_commit = open_commit
        diff.diff_parent_commit = parent_commit
        diff.fieldlist_normalize!    # detail view: Rank=Row, others=Aggregate
        diff.invalidate_filter
        diff.precompute_diff_state!(parent_commit)
        diff.apply_diff_record_filter!
        diff
    end

    # Diff state (set by spawn_diff_shape on the drilled instance).
    @diff_target_commit : CommitLID? = nil
    # Parent commit of @diff_target_commit, captured at spawn. Stable: even
    # if subsequent commits extend the chain, the diff stays "target vs its
    # original parent". Reused on auto-refresh.
    @diff_parent_commit : CommitLID? = nil
    @diff_show_changed_only : Bool = true
    getter diff_target_commit : CommitLID?
    getter diff_show_changed_only : Bool

    # Precomputed by spawn_diff_shape. Nil on non-diff-Shapes.
    # (row, col) matrix coordinates whose value at open differs from parent.
    @diff_changed_cells : Set({Int32, Int32})? = nil
    getter diff_changed_cells : Set({Int32, Int32})?
    # RecordLIDs with ≥1 changed cell (for the VT-level row filter).
    @diff_changed_records : Set(RecordLID)? = nil
    getter diff_changed_records : Set(RecordLID)?
    # Records present at parent but not at open — rendered as a sibling
    # "Records deleted" section below the matrix.
    @diff_deleted_records : Array({RecordLID, Hash(FieldLID, Cell)})? = nil
    getter diff_deleted_records : Array({RecordLID, Hash(FieldLID, Cell)})?
    # Parent-commit cell values, keyed by {RecordLID, FieldLID}. Missing key
    # ⇒ record didn't exist at parent. Enables a future editable diff-Shape
    # to recompute @diff_changed_cells in O(1) on each write.
    @diff_parent_values : Hash({RecordLID, FieldLID}, Cell)? = nil
    getter diff_parent_values : Hash({RecordLID, FieldLID}, Cell)?

    # Internal setter used by spawn_diff_shape to configure the freshly-created
    # diff-Shape. Not meant for general external use.
    protected def diff_target_commit=(c : CommitLID) : CommitLID
        @diff_target_commit = c
    end

    protected def diff_parent_commit=(c : CommitLID) : CommitLID
        @diff_parent_commit = c
    end

    def diff_show_changed_only=(v : Bool) : Bool
        @diff_show_changed_only = v
        apply_diff_record_filter!
        v
    end

    # When diff_target_commit is set and diff_show_changed_only is true, add
    # a ColumnFilter on the table's own Rank pseudo-column (by its id,
    # VirtualTable#rank_id) whose values are the ranks of the records in @diff_changed_records.
    # Remove the filter when toggled off. Idempotent. With Rank unticked there is
    # no column to filter by: no filter, and no other field takes its place.
    #
    # NOTE: the filter is on Rank (1-based), not RecordLID — the
    # RecordLID pseudo-column isn't exposed as a user column. So we translate
    # the changed-records set to the 1-based ranks (positions in the table's
    # ordered record list at the open context).
    def apply_diff_record_filter! : Nil
        return unless @diff_target_commit
        return unless table_lid = @table_lid
        return unless rank_filter_column = typed_vt.rank_id
        existing = @filter_state.any?(&.column_id.==(rank_filter_column))
        if @diff_show_changed_only && (changed_records = @diff_changed_records)
            @persistency.with_context(@context) do
                all_records = @persistency.get_record_lids(table_lid)
                ranks = Set(Cell).new
                all_records.each_with_index do |rec, idx|
                    ranks.add((idx + 1).to_i64.as(Cell)) if changed_records.includes?(rec)
                end
                existing ? @filter_state.set_values(rank_filter_column, ranks) : @filter_state.add(rank_filter_column, ranks)
            end
        elsif existing
            @filter_state.remove(rank_filter_column)
        end
        invalidate_filter
    end

    # Walk the open pivot once at spawn, compare each cell's value against the
    # parent-commit value for the same `(RecordLID, FieldLID)`, and populate
    # the four diff-state collections. Cost: O(F² + R·F) one-time at spawn.
    # After this runs, per-cell highlight lookup is O(1).
    #
    # Pre-conditions:
    # - spawn_diff_shape has already called fieldlist_normalize! + invalidate_filter,
    #   so @matrix_userdata_rc reflects the normalized fieldlist with an empty
    #   diff filter (i.e. all records visible).
    # - @diff_target_commit is set.
    # - @table_lid is set.
    def precompute_diff_state!(parent_commit : CommitLID) : Nil
        return unless table_lid = @table_lid
        return unless rc = @matrix_userdata_rc
        return unless @diff_target_commit

        parent_ctx = @context.clone
        parent_ctx.current_commit = parent_commit

        # The whole walk below reads rc and queries the persistency. rc.size,
        # rc[[r,c]], and hyperplane_get_name are all lazy and context-dependent:
        # reading them without the Shape's context on the stack returns stale /
        # empty results (exactly how the render path fails in SimpleMatrixAdapter
        # without the with_shape_context guard). So the whole walk runs in the Shape's context.
        @persistency.with_context(@context) do
            row_count = rc.size[0]
            col_count = rc.size[1]

            # Fields and open records are resolved under the OPEN context — fields
            # may not yet exist at the parent commit (e.g. a freshly-loaded demo
            # writes all fields into commit 1, leaving commit 0 / root empty).
            # Record existence is queried at both contexts independently: records
            # at parent drive the rank map + deleted-set, records at open drive
            # the walk and the lookup into open_records.
            open_records = @persistency.get_record_lids(table_lid).dup
            open_field_lids = @persistency.get_field_lids(table_lid).dup
            parent_records = @persistency.with_context(parent_ctx) { @persistency.get_record_lids(table_lid).dup }
            parent_rank_map = Hash(RecordLID, Int32).new
            parent_records.each_with_index { |r, i| parent_rank_map[r] = i + 1 }
            parent_record_set = parent_records.to_set

            # Deleted records: in parent, not in open. Read their last-known field
            # values under parent context so the rendering layer has everything it
            # needs without re-querying.
            open_record_set = open_records.to_set
            deleted = [] of {RecordLID, Hash(FieldLID, Cell)}
            @persistency.with_context(parent_ctx) do
                # For deleted-record field values, walk the fields that existed at
                # parent. If parent's field list is empty (e.g. root commit before
                # anything was defined), fall back to open's — those are the fields
                # the diff-Shape renders in its matrix anyway.
                parent_fields_for_deleted = @persistency.get_field_lids(table_lid)
                parent_fields_for_deleted = open_field_lids if parent_fields_for_deleted.empty?
                parent_records.each do |r|
                    next if open_record_set.includes?(r)
                    vals = Hash(FieldLID, Cell).new
                    parent_fields_for_deleted.each do |f|
                        vals[f] = @persistency.get_value(f, r)
                    end
                    deleted << {r, vals}
                end
            end

            # Column → FieldLID map + detection of the Rank pseudo-column.
            # Built once; used as O(1) lookup during the cell walk. Resolved STRUCTURALLY: the
            # column's flat id (hyperplane_get_id) → VirtualTable#column_identity. Never by name —
            # names are labels, not identity (two fields may share a name; a user field may be
            # named "Rank"). O(F): one id resolution per column.
            col_to_field = Hash(Int32, FieldLID).new
            rank_col : Int32? = nil
            if row_count >= 2
                vt = typed_vt
                col_count.times do |col|
                    next unless col_id = rc.hyperplane_get_id(1, [1, col]) # nil: dead cell
                    case identity = vt.column_identity(col_id)
                    when Table::VirtualTable::PseudoFields::Rank
                        rank_col = col
                    when FieldLID
                        col_to_field[col] = identity
                    end # other pseudo columns stay unannotated (safer than guessing)
                end
            end

            changed_cells = Set({Int32, Int32}).new
            changed_records = Set(RecordLID).new
            parent_values = Hash({RecordLID, FieldLID}, Cell).new

            # Walk the open pivot. In the normalized detail view
            # (fieldlist_normalize! sets Rank=Row, everything else Aggregate),
            # each row corresponds to one rank value. There is no dedicated
            # column-header row — the Rank column carries {true, _} in
            # get_header_info (it's a row-label) while data cols carry nil.
            # Use the rank column's VALUE as the lookup into open_records
            # (rank 1 ⇒ open_records[0], etc.) rather than row-index-minus-one;
            # that's robust to whether a column-header row is synthesized.
            probe_col = col_to_field.keys.first? || 0
            (0...row_count).each do |row|
                # Skip genuine column-header rows (those where a non-rank cell
                # reports header-info truthy). Data rows report nil for those.
                next if rc.get_header_info([row, probe_col])
                next unless rc_col = rank_col
                rank_raw = rc[[row, rc_col]]
                rank_i : Int32 = case rank_raw
                    when Int32 then rank_raw - 1
                    when Int64 then (rank_raw - 1).to_i32
                    else next
                    end
                next if rank_i < 0 || rank_i >= open_records.size
                record_lid = open_records[rank_i].as(RecordLID)
                parent_has_record = parent_record_set.includes?(record_lid)

                (0...col_count).each do |col|
                    if col == rank_col
                        value_open = (rank_i + 1).to_i64
                        value_parent = parent_rank_map[record_lid]?.try &.to_i64
                        if value_open != value_parent
                            changed_cells.add({row, col})
                            changed_records.add(record_lid)
                        end
                    elsif field_lid = col_to_field[col]?
                        value_open = @persistency.get_value(field_lid, record_lid)
                        if parent_has_record
                            value_parent = @persistency.with_context(parent_ctx) { @persistency.get_value(field_lid, record_lid) }
                            parent_values[{record_lid, field_lid}] = value_parent
                        else
                            value_parent = nil
                        end
                        if value_open != value_parent
                            changed_cells.add({row, col})
                            changed_records.add(record_lid)
                        end
                    end
                    # Columns we can't map to a FieldLID (e.g. rank_col was nil;
                    # unknown aggregate columns) are left unannotated — safer than
                    # marking them changed by accident.
                end
            end

            @diff_changed_cells = changed_cells
            @diff_changed_records = changed_records
            @diff_deleted_records = deleted
            @diff_parent_values = parent_values
        end
    end

    def close
        @open = false
    end

    # === History ===

    def commit_leaves : Array(CommitLID)
        @commit_leaves
    end

    def commit_path : Array(CommitLID)
        @commit_path
    end

    def commit_leaf_rank : Int32
        @commit_leaf_rank
    end

    # This Shape's position moved to its branch's TIP: where a Shape opened from this one starts
    # (New Shape), whatever past commit this one is looking at. update() fills @commit_path on
    # construction, so every live Shape has a tip.
    def branch_tip_context : Context
        context = @context.clone
        context.current_commit = @commit_path.last
        context
    end

    def branch_names : Array(String)
        BRANCH_TIPS_NAMES[0...@commit_leaves.size]
    end

    # The pinned table's display name, or nil if the shape isn't table-pinned. Blank -> "(unnamed)",
    # via the one read-time owner (Persistency#display_name).

    # UNDER THE SHAPE'S OWN CONTEXT. A name resolves along the current path, and the panel build
    # calls `display_title` bare (embrace.cr), so reading it ambiently titled a shape stepped back
    # through history with the NEWEST commit's name: measured 2026-09-22, a shape at 3/4 said
    # "People" where that commit's name is "Persons". A panel that names the commit it is viewing
    # must name the table as that commit has it.
    def table_name : String?
        lid = @table_lid
        return nil unless lid
        @persistency.with_context(@context) { @persistency.display_name(lid) }
    end

    # The current branch's name (the tip the shape is viewing), or nil before update seeds the leaves.
    def current_branch_name : String?
        return nil if @commit_leaf_rank < 0
        branch_names[@commit_leaf_rank]?
    end

    # Meaningful automatic panel title, re-derived live every rebuild (the panel's identity is `id:`,
    # not the title, so this is free to change): "Shape #N, TableName (@branch X/N)". The "#N" restores
    # v1's stable per-shape number; the table/branch/commit context is net-new. A derived view (diff/drill,
    # whose title carries "▸") keeps its explicit title instead.
    def display_title : String
        return @title if @title.includes?('▸')
        String.build do |s|
            s << "Shape #" << @number
            if name = table_name
                s << ", " << name
            end
            if !@commit_path.empty? && (branch = current_branch_name)
                s << " (@" << branch << ' ' << (current_commit_index + 1) << '/' << @commit_path.size << ')'
            end
        end
    end

    def current_commit_index : Int32
        return 0 if @commit_path.empty?
        # On the path by construction (update snaps it there): a miss is a broken invariant, not "commit 1"
        @commit_path.index!(@persistency.with_context(@context) { @persistency.context.current_commit })
    end

    def is_last_commit? : Bool
        current_commit_index == @commit_path.size - 1
    end

    def navigate_history(delta : Int32) : Nil
        @persistency.with_context(@context) do
            commit_index = @commit_path.index!(@persistency.context.current_commit)
            new_index = (commit_index + delta).clamp(0, @commit_path.size - 1)
            return if new_index == commit_index
            @persistency.context.current_commit = @commit_path[new_index]
        end
        update(true)
    end

    def select_branch(index : Int32) : Nil
        @persistency.with_context(@context) do
            @persistency.context.current_commit = @commit_leaves[index]
            @commit_leaf_rank = index
        end
        update(true)
    end

    # Commit the open commit. If defer_tables is non-empty, writes for those
    # tables are floated to the new open commit (selective commit) — only the
    # checked tables' writes land in the commit being closed.
    def do_commit(defer_tables : Set(TableLID) = Set(TableLID).new) : Nil
        @persistency.with_context(@context) do
            closing = @persistency.context.current_commit
            @persistency.close_and_add_commit
            new_open = @persistency.context.current_commit
            unless defer_tables.empty?
                @persistency.float_writes(from: closing, to: new_open, defer_tables: defer_tables)
            end
        end
        update
    end

    # === Table selection ===

    def table_changed? : Bool
        @widget_table_picker.changed?
    end

    # === Data operations ===

    # A blank record: a filter that would hide it ticks its empty value (Filter::Filtered#hyperplane_add)
    def add_record : Nil
        if mrc = @matrix_userdata_rc
            @persistency.with_context(@context) do
                mrc.hyperplane_add(0)
            end
        end
    end

    def add_field_simple : Nil
        add_field
    end

    def add_field_custom(name : String, ref_field_lid : FieldLID? = nil) : Nil
        add_field(name: name, refers_to_field_lid: ref_field_lid)
    end

    # A field just added is where the user types next: the grid's cursor goes to its cell in the first record,
    # with the keyboard. The pivot drops the new FieldLID on its way back up; Persistency#add_field makes it the
    # table's last field, and the table is the configurator's root - VirtualTable#hyperplane_add's own default.
    private def add_field(**args) : Nil
        mrc = @matrix_userdata_rc || return
        table = @configurator.not_nil!.tree.value.as(TableLID)
        field = @persistency.with_context(@context) do
            mrc.hyperplane_add(1, **args)
            @persistency.get_value(MetaFieldLIDs::TableLastField, table).as(FieldLID)
        end
        cursor_to_field(field)
    end

    # The cursor on the field's first cell that is not a header - the first record, in any arrangement; with no
    # record there is no such cell, and the cursor stays. Placed before the grid knows its new size (set_cursor,
    # which does not clamp); the rebuild carries it over (cursor_rc reconciles).
    private def cursor_to_field(field : FieldLID) : Nil
        update
        vm = matrix_adapter.try(&.virtual_matrix) || return
        rc = @matrix_userdata_rc.not_nil!
        vt = typed_vt
        rows, cols = rc.size
        @persistency.with_context(@context) do
            rows.times do |r|
                cols.times do |c|
                    next if rc.get_header_info([r, c])
                    next unless (col_id = rc.hyperplane_get_id(1, [r, c])) && vt.column_identity(col_id) == field
                    vm.set_cursor(r, c)
                    vm.request_focus
                    return
                end
            end
        end
    end

    # === Fieldlist operations ===

    def fieldlist_empty! : Nil
        @fieldlist.not_nil!.empty! if @fieldlist
    end

    def fieldlist_normalize! : Nil
        @fieldlist.not_nil!.normalize! if @fieldlist
    end

    def fieldlist_mirror_horizontal! : Nil
        if fl = @fieldlist
            fl.mirror_horizontal_header!
            fl.mirror_horizontal_aggregate! if @mirror_aggregates
        end
    end

    def fieldlist_mirror_vertical! : Nil
        if fl = @fieldlist
            fl.mirror_vertical_header!
            fl.mirror_vertical_aggregate! if @mirror_aggregates
        end
    end

    def fieldlist_mirror_diagonal! : Nil
        if fl = @fieldlist
            fl.mirror_diagonal_header!
            fl.mirror_diagonal_aggregate! if @mirror_aggregates
        end
    end

    property mirror_aggregates : Bool
    property auto_size_cells : Bool

    # === VHTree helpers (for building tree in UI) ===

    def dfs_tree(&block : Interface::GUI::VHTreeAdapter, Int32 ->)
        if adapter = @vhtree_adapter
            dfs(adapter, &block)
        end
    end

    private def dfs(node : Interface::GUI::VHTreeAdapter, level = 0, &block : Interface::GUI::VHTreeAdapter, Int32 ->)
        yield(node, level)
        list = Array(Interface::GUI::VHTreeAdapter).new
        node.each { |c| list << c }
        list.each do |child|
            dfs(child, level + 1, &block)
        end
    end

    # === Internal ===

    # `suppress_announce` silences ONLY the invalidate_all! below — never the gate body, whose
    # refresh_diff_state! legitimately announces through invalidate_filter. A write that owns
    # its own announcement passes true; everything else (history, filters, table changes, and
    # crucially every OTHER Shape's gate, which is the only way it learns of this edit) is
    # untouched.
    def update(force_update = false, suppress_announce = false) : Nil
        @persistency.with_context(@context) do
            new_table = @widget_table_picker.changed?
            # The gate must include the FIELDLIST's version: a Field-list drop writes only the
            # fieldlist's own memory table (class/level/rank), not persistency, yet it changes the
            # pivot's structure - and crymble-ui's MatrixAdapter contract wants a structural change
            # ANNOUNCED (invalidate_all! below): embrace reuses one adapter across rebuilds, so the
            # adapter-swap clear never fires, and the one reconcile check sees only a change of the
            # row/column COUNT (doc/08-shapes.md says how narrowly, and what runs it). Without the term,
            # stale pixels were once left where merged cells split (d7a61f0f); today a layer re-rendered
            # after a layout change is also cleared in full, and only with both gone - and the headers
            # back in that layer - do they return. Deliberately the raw MEMORY version, not
            # Fieldlist#version: the latter pulls the VirtualTable's update at gate time — before the
            # commit-path fix-up below has repaired the context mid-history-navigation.
            version = @persistency.version_in(@context) + (@fieldlist.try(&.table_memory.version) || 0)
            if force_update || new_table || (@version != version)
                # update branching information
                current_commit = @persistency.context.current_commit
                new_branch = false
                leaf = current_commit
                if @commit_path.index(leaf)
                    leaf = @commit_path[-1]  # Current commit is in path → use path's leaf (stay on branch)
                else
                    new_branch = true
                end
                @commit_leaves = @persistency.get_ordered_commit_leaves
                if leaf = @persistency.get_leaf(leaf)
                    @commit_leaf_rank = @commit_leaves.index!(leaf)
                else
                    @commit_leaf_rank = 0
                    leaf = @commit_leaves[0]
                end
                @commit_path = @persistency.get_commit_path(leaf)
                if new_branch
                    @persistency.context.current_commit = @commit_leaves[@commit_leaf_rank]
                end
                @table_lid = @widget_table_picker.lid
                if table_lid = @table_lid
                    # Set up adapters when the user picked a different table (new_table),
                    # OR on first-run of this Shape (@configurator still nil — e.g. the
                    # constructor passed an explicit table_lid that the picker reported
                    # as "not changed" because it was set at construction time).
                    if new_table || @configurator.nil?
                        # Pin the Configurator to this Shape's context so meta reads
                        # (post-commit / history navigation / deferred-table float)
                        # always use this Shape's view regardless of what's on the
                        # global context stack.
                        configurator = Table::VirtualTable::Configurator(Cell, BaseCell).new(@persistency, table_lid, @context)
                        configurator.toggle_select(configurator.tree)
                        vt = configurator.run
                        @configurator = configurator
                        @fieldlist = Table::Lazy::Fieldlist(FieldlistCell, Cell).new(vt)
                        # Column ids are a Configurator's: the filters named the old table's columns, which all left
                        @filter_state.clear if new_table
                        setup_adapters(vt)
                    end
                else
                    @vhtree_adapter = nil
                    @matrix_adapter = nil
                    @fieldlist_adapter = nil
                    @matrix_userdata_rc = nil
                end
                @version = version
                # Invalidate matrix adapter so VirtualMatrix refreshes cached cells
                @matrix_adapter.try &.invalidate_all! unless suppress_announce
                # Diff-Shape: refresh the precomputed diff state and row filter so
                # edits made elsewhere (in another shape, on the same open commit)
                # are reflected. Cheap: O(R·F) on the diff-Shape's table only.
                refresh_diff_state! if @diff_target_commit
            end
        end
    end

    # Re-run precompute_diff_state! against the cached parent commit and
    # re-apply the row filter. Strips any prior diff filter first so
    # precompute walks the unfiltered pivot (matches spawn-time order).
    private def refresh_diff_state! : Nil
        return unless parent_commit = @diff_parent_commit
        if (rank = typed_vt.rank_id) && @filter_state.any?(&.column_id.==(rank))
            @filter_state.remove(rank)
            invalidate_filter
        end
        precompute_diff_state!(parent_commit)
        apply_diff_record_filter!
    end

    private def setup_adapters(vt : Table::Lazy::Raw::Base(Cell))
        # Fieldlist sees the unfiltered VirtualTable (column schema is not affected
        # by row filters); Pivot sees the filtered view so the matrix shows fewer rows.
        @unfiltered_vt = vt
        filtered = Table::Lazy::Filter.apply(vt, @filter_state)
        @matrix_userdata_rc = Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell).new(filtered, @fieldlist.not_nil!)
        if configurator = @configurator
            @vhtree_adapter = SimpleVHTreeAdapter.new(configurator, @context)
        end
        @matrix_adapter = SimpleMatrixAdapter(Cell, BaseCell, FieldlistCell).new(@matrix_userdata_rc.not_nil!, @persistency, self)
        @fieldlist_adapter = FieldlistAdapter.new(@fieldlist.not_nil!)
    end

    @unfiltered_vt : Table::Lazy::Raw::Base(Cell)? = nil
    getter unfiltered_vt : Table::Lazy::Raw::Base(Cell)?
    getter matrix_userdata_rc : Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell)?

    # Build a new Shape representing the drill-down of a Drilldown cell.
    # Returns nil if the cell isn't Drilldown (or the shape has no pivot yet).
    # The drilled shape is a "detail view" of the basic rows under the cell:
    #   - Fieldlist normalized (Rank=Row, others=Aggregate) so the user sees
    #     one matrix row per basic row, not a re-pivoted aggregate.
    #   - Cluster {column → value} pairs from the cell added as filters so
    #     exactly those basic rows are visible.
    # If the cell has no clusters (no row/col header in the parent pivot), drill
    # still succeeds — new shape is a flat view of the same rows, which is
    # still useful (e.g. "#15" becomes 15 visible rows).
    def drill_from_cell(index : {Int32, Int32}) : ShapeState?
        rc = @matrix_userdata_rc
        return nil unless rc
        # Reads of this Shape's own pivot belong in this Shape's context, like every other one
        # (SimpleMatrixAdapter#with_shape_context): the base context does not see commits made by
        # the Shape, so from outside it a drillable cell can read as non-drillable.
        #
        # It is also what keeps the pivot's cache stable. `Hierarchic` caches exactly ONE version
        # and that version is context-dependent, so a read from the wrong side of this boundary
        # invalidates it and forces a full O(total rows) rebuild — once on the way out, and once
        # more when the next in-context read puts it back, to a hierarchy it already had. Nothing
        # in the data changed. `on_cell_activate` runs this probe on EVERY typed character, which
        # is what made press-and-hold typing stall while backspace stayed fluid.
        #
        # Persistency#with_context, because the guard below returns early for every non-Drilldown cell -
        # i.e. almost always - and its ensure still takes the context off the stack.
        clusters = @persistency.with_context(@context) do
            return nil unless rc.get_assignability(index.to_a) == Table::Lazy::Pivot::Assignability::Drilldown
            rc.get_cell_clusters(index.to_a)
        end
        new_shape = dup_shape("#{@title} ▸ drill")
        new_shape.fieldlist_normalize!
        clusters.each do |col_idx, value_rank| # positions in this Shape's frame; the duplicate has the same column ids
            column = column_id(col_idx)
            values = Set{value_rank[0].as(Cell)}
            if new_shape.filter_state.any?(&.column_id.==(column))
                new_shape.filter_set_values(column, values)
            else
                new_shape.filter_add(column, values)
            end
        end
        # Fieldlist change alone doesn't touch filter_state, so invalidate_filter
        # wasn't triggered — force a matrix refresh so the adapter picks up the
        # normalized pivot even in the empty-cluster case.
        new_shape.matrix_adapter.try &.invalidate_all!
        new_shape
    end

    # Column names of the underlying VirtualTable (unfiltered). Used by the Filter UI
    # to show column choices and label per-filter rows. O(num_columns).
    def column_names : Array(String)
        vt = @unfiltered_vt
        return [] of String unless vt
        n = vt.size[1]
        (0...n).map { |c| vt.hyperplane_get_name(1, [0, c]) }
    end

    # Distinct values appearing in a column of the unfiltered VirtualTable, with their
    # counts, in the order the rows first show them. O(rows). Used by the Filter UI's value picker.
    def column_distinct_values(column_index : Int32) : Array({Cell, Int32})
        vt = @unfiltered_vt
        return [] of {Cell, Int32} unless vt
        counts = Hash(Cell, Int32).new
        cell = [0, column_index]
        vt.size[0].times do |row|
            cell[0] = row
            value = vt[cell]?.as(Cell)
            counts[value] = counts.fetch(value, 0) + 1
        end
        counts.to_a
    end
end
