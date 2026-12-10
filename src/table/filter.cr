# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

require "../patch"
require "./raw"
require "./gate"
require "../global"

# Value-based row filtering for tables. A Filter::State is a Shape's ordered list of per-column ColumnFilters;
# selected values within one column are OR'ed, distinct columns are AND'ed (autofilter semantics). ONE State per
# Shape, shared by every Filtered applied with it: an edit of it - the Shape's, or a widening - is seen by them all.
# A filter names its column by the table's STABLE column id (#hyperplane_get_ids' currency), never by a position:
# `State#resolve` finds the position where a filter is read, and drops a filter whose column the table no longer has.
#
# `Filter.apply` wraps the raw table - one that serves `#hyperplane_get_ids` (a VirtualTable; a `Raw::Memory` has no
# column ids) - in a `Filtered` view that:
# - recomputes its row selection when its parent cannot say its rows held, or
#   says a filter column moved (Table::Lazy::Gate - so live reactivity works:
#   if a row in the raw table changes its key-column value to match the
#   filter, the view picks it up automatically), or its State was edited, and
#   decides that FIRST, at its own tokens: a pivot above asks it before it
#   re-selects;
# - exposes `raw_parent` so consumers (notably `Pivot::Hierarchic`) can read
#   cluster values at raw-VT-frame indices even for rows not in the current
#   filtered selection (a written record that left it);
# - shows a record `hyperplane_add(0)` adds, as the VirtualTable's ShowAll does: it ticks the record's own value in
#   each filter that would hide it (a perspective change - nothing written, no value invented) and tells the State's
#   `on_widen` what it ticked.
#
# Unlike the earlier `Reduced(Partitioned)` chain, `Filtered` does NOT
# snapshot row indices at construction — the selection is always derived
# from the current parent data.

module Table::Lazy::Filter
    # One column's filter: which values to keep. Empty selected_values = every row hidden. Its column is the table's
    # stable column id - an edit that moves the column leaves the filter on it.
    struct ColumnFilter
        getter column_id : Int32
        getter selected_values : Set(Cell)

        def initialize(@column_id : Int32, @selected_values : Set(Cell) = Set(Cell).new)
        end

        def ==(other : ColumnFilter)
            @column_id == other.column_id && @selected_values == other.selected_values
        end

        # Independent copy: caller can mutate either side without aliasing.
        def dup : ColumnFilter
            ColumnFilter.new(@column_id, @selected_values.dup)
        end
    end


    # A Shape's filters: ONE owner, shared by the Shape and every Filtered applied with it (no copy, no aliased array).
    # Read like an array of ColumnFilters; every edit mints its token, which a Filtered compares with the one its last
    # selection saw - so an edit re-selects a live Filtered by itself. A widening also tells `on_widen` what it
    # ticked, once its Filtered shows the record (the Shape's status line). Every `column` here is a column's stable id.
    class State
        include Indexable(ColumnFilter)

        getter token : Int32 = Table::Lazy::Token.mint
        property on_widen : Proc(Array({Int32, Cell}), Nil)?
        # The last widening, {the token before it, its ticks} - what `take_back` unticks
        @widened : {Int32, Array({Int32, Cell})}? = nil

        def initialize(@filters = [] of ColumnFilter)
        end

        def size : Int32
            @filters.size
        end

        def unsafe_fetch(index : Int) : ColumnFilter
            @filters.unsafe_fetch(index)
        end

        # The same filters (the listener and the token are no part of what a State says)
        def ==(other : State) : Bool
            @filters == other.@filters
        end

        # A copy to edit apart: the same filters, its own token, no listener
        def dup : State
            State.new(@filters.map(&.dup))
        end

        # A filter on a column that has none
        def add(column : Int32, values : Set(Cell)) : Nil
            assert(index_of(column).nil?)
            edited { @filters << ColumnFilter.new(column, values) }
        end

        def remove(column : Int32) : Nil
            assert(index_of(column))
            edited { @filters.reject!(&.column_id.==(column)) }
        end

        # The values a column's filter keeps
        def set_values(column : Int32, values : Set(Cell)) : Nil
            at = index_of(column).not_nil!
            edited { @filters[at] = ColumnFilter.new(column, values) }
        end

        def clear : Nil
            edited { @filters.clear }
        end

        # A copy of the values a column's filter keeps
        def values_of(column : Int32) : Set(Cell)
            @filters[index_of(column).not_nil!].selected_values.dup
        end

        # Yields each filter with its column's position in `table` now - where every reader of a filter finds its column
        # (the selection, a widening's ticks, the Filter section, the status line). A filter whose column `table` no
        # longer has is dropped here first: whatever edit took its field out of the table (unticked, deleted, moved
        # across a reference, a history step or a branch switch, its table collapsed or unticked), the table's ids say
        # so at the next read, so no edit needs to know of filters. No filter: nothing is read. A Shape has a few
        # filters: each finds its position in the ids it scans, O(columns) a filter, and nothing is allocated.
        def resolve(table : Table::Lazy::Base(Cell), & : ColumnFilter, Int32 ->) : Nil
            return if @filters.empty?
            ids = table.hyperplane_get_ids(0)
            edited { @filters.select! { |cf| ids.includes?(cf.column_id) } } unless @filters.all? { |cf| ids.includes?(cf.column_id) }
            @filters.each { |cf| yield cf, ids.index(cf.column_id).not_nil! }
        end

        # The token an act that may add a record through a Filtered on `table` takes first, for its `take_back`: the
        # State is resolved against `table` before, so a filter whose column left is dropped before the mark - never
        # between it and the add's widening, which `take_back` could then not tell from an edit of its own.
        def mark(table : Table::Lazy::Base(Cell)) : Int32
            resolve(table) { }
            @token
        end

        # Each {column, value} ticked in its column's filter: a record added shows. Every value is one the filter does
        # not keep yet, so `take_back` can untick exactly them.
        def widen(ticks : Array({Int32, Cell})) : Nil
            before = @token
            edited do
                ticks.each do |column, value|
                    at = index_of(column).not_nil!
                    assert(!@filters[at].selected_values.includes?(value))
                    @filters[at] = ColumnFilter.new(column, @filters[at].selected_values | Set{value})
                end
            end
            @widened = {before, ticks}
        end

        # Unticks what the one add since `token` (a `mark`) ticked - a refused act takes them back with its record. Its
        # widening must be the State's last edit (none since).
        def take_back(token : Int32) : Nil
            return if token == @token
            before, ticks = @widened.not_nil!
            assert(before == token)
            edited do
                ticks.each do |column, value|
                    at = index_of(column).not_nil!
                    @filters[at] = ColumnFilter.new(column, @filters[at].selected_values - Set{value})
                end
            end
        end

        private def index_of(column : Int32) : Int32?
            @filters.index(&.column_id.==(column))
        end

        private def edited(&) : Nil
            yield
            @widened = nil
            @token = Table::Lazy::Token.mint
        end
    end

    class Filtered < Table::Lazy::Raw::Base(Cell)
        include Table::Lazy::Gate
        include Table::Lazy::Wrapper(Cell)
        private def upstream : Table::Lazy::Base(Cell); @raw; end
        getter raw : Table::Lazy::Raw::Base(Cell)
        getter state : State
        @structure : Int32 = Table::Lazy::Token.mint
        @selection : Array(Int32) = [] of Int32
        # The State's token when the selection was last derived
        @state_seen : Int32
        # Instrumentation: how many times this filter re-derived its row selection (O(rows)) - a spec's probe.
        getter builds = 0

        def initialize(@raw : Table::Lazy::Raw::Base(Cell), @state : State)
            @state_seen = @state.token
        end

        # Walks past this filter wrapper. Used by Pivot::Hierarchic to read at
        # raw-frame indices (multiassign_end's row, a field add's row) and over every record (a header Insert's values).
        def raw_parent : Table::Lazy::Raw::Base(Cell)
            @raw
        end

        # Its parent's version and its own structure token: a re-selection moves it even when the parent did not
        def version : Int32
            @raw.version + structure_version
        end

        # Decided at the read: a filter column moved (or its parent cannot say) - a new frame now, the rows on the
        # next data read
        def structure_version : Int32
            decide
            @structure
        end

        # Its parent's changed columns, which its decision has just found clear of the filter columns
        def changed_columns_since(seen : {Int32, Int32}) : Set(Int32)?
            decide
            return nil if gate_pending? || seen[1] != @structure
            moved = @raw.changed_columns_since({seen[0] - seen[1], @gate_seen[0][1]})
            assert(!moved.try(&.intersects?(@gate_reads)))
            moved
        end

        # A State edit since the State's token was last seen decides a re-selection too, minted once (its parent is
        # asked first: that records the parent's pair)
        private def decide : Nil
            return if is_multiassign?
            kept = gate_keeps?(@raw, 0) { }
            unless @state.token == @state_seen
                @state_seen = @state.token
                gate_force!
                kept = false
            end
            @structure = Table::Lazy::Token.mint unless kept
        end

        # A decided re-selection runs here - inside a multiassign too (a Filtered first read in one), which holds
        # only a computed one
        private def update
            decide
            return unless gate_pending?
            @builds += 1
            gate_derive { @selection = compute_selection }
            gate_saw(@raw, 0)
            @state_seen = @state.token # an edit inside a multiassign (which decides nothing) is in this selection
        end

        # One pass over @raw: keep rows whose every filter passes.
        # Semantics: empty `selected_values` = user explicitly unchecked every
        # value for that column → zero rows pass. (Non-existence of a filter
        # for a column is handled by the caller simply omitting it from the
        # filter list, not by passing an empty-set ColumnFilter.)
        private def compute_selection : Array(Int32)
            filters = [] of {ColumnFilter, Int32}
            @state.resolve(@raw) { |cf, column| filters << {cf, column} }
            # Short-circuit: any filter with empty selected_values kills all rows.
            return [] of Int32 if filters.any? { |cf, _| cf.selected_values.empty? }
            n = @raw.size[0]
            sel = Array(Int32).new
            n.times do |row|
                keep = true
                filters.each do |cf, column|
                    val = @raw[[row, column]]?
                    unless cf.selected_values.includes?(val)
                        keep = false
                        break
                    end
                end
                sel << row if keep
            end
            sel
        end

        def size : Index
            update
            s = @raw.size
            s.map_with_index { |el, i| i == 0 ? @selection.size : el }
        end

        def []?(index : Index) : Cell
            update
            return nil if index[0] < 0 || index[0] >= @selection.size
            @raw[[@selection[index[0]], index[1]]]?
        end

        def []=(index : Index, value : Cell) : Index
            update
            @raw[[@selection[index[0]], index[1]]] = value
            index
        end

        protected def map_cell(index : Index) : {Table::Lazy::Base(Cell), Index}
            update
            {@raw, [@selection[index[0]], index[1]]}
        end

        protected def map_hyperplane(dimension : Int32, index : Index) : {Table::Lazy::Base(Cell), Int32, Index}?
            update
            if dimension == 0
                return nil if index[0] < 0 || index[0] >= @selection.size
                {@raw, 0, [@selection[index[0]], index[1]]}
            else
                {@raw, dimension, index}
            end
        end

        # A record added (dimension 0) is shown: its parent appends it and assigns the clusters it was handed (a refusal
        # raises there, before anything is ticked); each filter that would hide it ticks the record's own value in it
        # (State#widen - a filter it passes is not touched), and once it shows, `on_widen` is told what was ticked.
        # The index is translated as every dimension-0 call's (a row of -1 - "no row", the VirtualTable's form naming
        # only the table - passes); the index returned is the record's in the filter's frame.
        def hyperplane_add(dimension : Int32, index = Index.new(size.size, -1), **args) : Index
            return @raw.hyperplane_add(dimension, index, **args) unless dimension == 0
            assert(!is_multiassign?) # a queued record has no row yet to show
            update
            row = index[0]
            assert(row == -1 || 0 <= row < @selection.size)
            new = @raw.hyperplane_add(0, row == -1 ? index : [@selection[row], index[1]], **args)
            ticks = [] of {Int32, Cell}
            @state.resolve(@raw) do |cf, column|
                value = @raw[[new[0], column]]?
                ticks << {cf.column_id, value} unless cf.selected_values.includes?(value)
            end
            @state.widen(ticks) unless ticks.empty?
            update
            shown = @selection.bsearch_index { |raw_row| raw_row >= new[0] }
            assert(shown && @selection[shown] == new[0])
            @state.on_widen.try &.call(ticks) unless ticks.empty?
            [shown.not_nil!, new[1]]
        end

        def hyperplane_remove(dimension : Int32, index : Index, **args)
            update
            if dimension == 0
                @raw.hyperplane_remove(0, [@selection[index[0]], index[1]], **args)
            else
                @raw.hyperplane_remove(dimension, index, **args)
            end
        end

        def hyperplane_move(dimension : Int32, index_from : Index, index_to : Index) : Index
            update
            if dimension == 0
                from_raw = [@selection[index_from[0]], index_from[1]]
                to_raw = [@selection[index_to[0]], index_to[1]]
                @raw.hyperplane_move(dimension, from_raw, to_raw)
                index_to
            else
                @raw.hyperplane_move(dimension, index_from, index_to)
            end
        end

        def hyperplane_get_rank(norm_dimension : Int32, index : Index) : Int32?
            update
            @raw.hyperplane_get_rank(norm_dimension, [@selection[index[0]], index[1]])
        end

        def hyperplane_is_rank(norm_dimension : Int32, index : Index) : Bool
            update
            @raw.hyperplane_is_rank(norm_dimension, [@selection[index[0]], index[1]])
        end

        def hyperplane_get_ids(norm_dimension : Int32)
            @raw.hyperplane_get_ids(norm_dimension)
        end

        def hyperplane_get_name(dimension : Int32, index : Index) : String
            if dimension == 0
                update
                @raw.hyperplane_get_name(dimension, [@selection[index[0]], index[1]])
            else
                @raw.hyperplane_get_name(dimension, index)
            end
        end


        protected def multiassign_begin # no flush (unlike a Wrapper's begin): a decided re-selection runs at its next data read
            @raw.multiassign_begin
        end
    end

    # Apply a Shape's filters to a parent table. No filter → returns parent unchanged (so the Shape builds a new pivot
    # only for an edit adding the first filter or removing the last). Otherwise wraps in a Filtered view whose
    # selection re-derives when its gate says so (Table::Lazy::Gate) or the State was edited.
    def self.apply(parent : Table::Lazy::Raw::Base(Cell), state : State) : Table::Lazy::Raw::Base(Cell)
        return parent if state.empty?
        Filtered.new(parent, state)
    end
end
