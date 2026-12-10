require "spec"
require "../spec_helper"
require "../../src/persistency"
require "../../src/virtualtable"
require "../../src/table/filter"
require "../support/table_helpers"
require "crymble-ui/testing/perf_counters"

include Table # for protected method access

# A filter names its column by the table's stable column id, so it filters a table that has them: a VirtualTable.
# 5 rows × 3 cols (Rank unticked): region, product, amount.
private def make_filter_table : Table::VirtualTable::VirtualTable(Cell, BaseCell)
    p = Persistency::Default.new
    hash = Hash(String, FieldLID | TableLID | RecordLID).new
    TableReader(Persistency::Default, Persistency::Cell).new(p, hash) << <<-EOT
        Sales
        region | product | amount
        north | widget | 10
        south | widget | 20
        north | gadget | 30
        south | gadget | 40
        north | widget | 50
        EOT
    c = Table::VirtualTable::Configurator(Cell, BaseCell).new(p, hash["Sales"].as(TableLID))
    c.toggle_select(c.tree)
    c.toggle_select(c.tree[Table::VirtualTable::PseudoFields::Rank])
    c.run
end

# The Sales table with its Configurator and the fields' lids, so a spec can untick a field
private def configured_filter_table : {Table::VirtualTable::Configurator(Cell, BaseCell), Hash(String, FieldLID | TableLID | RecordLID)}
    p = Persistency::Default.new
    hash = Hash(String, FieldLID | TableLID | RecordLID).new
    TableReader(Persistency::Default, Persistency::Cell).new(p, hash) << <<-EOT
        Sales
        region | product | amount
        north | widget | 10
        south | gadget | 20
        EOT
    c = Table::VirtualTable::Configurator(Cell, BaseCell).new(p, hash["Sales"].as(TableLID))
    c.toggle_select(c.tree)
    c.toggle_select(c.tree[Table::VirtualTable::PseudoFields::Rank])
    {c, hash}
end

# The bytes `block` asks the GC for on this thread (PerfCounters' gc_bytes, on a pinned thread), not GC.stats'
# process-wide total, where the runtime's monitor thread adds a few KB a second - wall time
private def allocated(&block : ->) : Int64
    bytes = 0_i64
    CrymbleUI.on_gui_thread do
        counters = CrymbleUI::Testing::PerfCounters.open
        bytes = counters.measure { block.call }.gc_bytes
        counters.close
    end
    bytes
end

# The stable id of a table's column, found by its name
private def id(table : Table::Lazy::Base(Cell), name : String) : Int32
    table.hyperplane_get_id(1, [0, (0...table.size[1]).find! { |c| table.hyperplane_get_name(1, [0, c]) == name }]).not_nil!
end

private def state(*filters : Table::Lazy::Filter::ColumnFilter) : Table::Lazy::Filter::State
    Table::Lazy::Filter::State.new(filters.to_a)
end

private def keep(table : Table::Lazy::Base(Cell), column : String, *values : Cell) : Table::Lazy::Filter::ColumnFilter
    keep(id(table, column), *values)
end

# A filter on the column whose id is `column` - for a State read apart from any table
private def keep(column : Int32, *values : Cell) : Table::Lazy::Filter::ColumnFilter
    Table::Lazy::Filter::ColumnFilter.new(column, values.map(&.as(Cell)).to_set)
end

describe Table::Lazy::Filter do

    it "empty filter is pass-through" do
        table = make_filter_table
        filtered = Table::Lazy::Filter.apply(table, Table::Lazy::Filter::State.new)
        # Identity: same object reference (no wrapping when no filters)
        filtered.should be(table.as(Table::Lazy::Raw::Base(Cell)))
        filtered.size.should eq([5, 3])
    end

    it "single-value filter: rows with one specific value" do
        table = make_filter_table
        cf = keep(table, "region", "north")
        filtered = Table::Lazy::Filter.apply(table, state(cf))
        filtered.size.should eq([3, 3])
        filtered.to_a2.should eq([
            ["north".as(Cell), "widget".as(Cell), 10i64.as(Cell)],
            ["north".as(Cell), "gadget".as(Cell), 30i64.as(Cell)],
            ["north".as(Cell), "widget".as(Cell), 50i64.as(Cell)],
        ])
    end

    it "OR within column: multiple values selected" do
        table = make_filter_table
        cf = keep(table, "region", "north", "south")
        filtered = Table::Lazy::Filter.apply(table, state(cf))
        # All rows match (OR over all distinct values)
        filtered.size.should eq([5, 3])
    end

    it "AND between columns: composes filters" do
        table = make_filter_table
        cf_region = keep(table, "region", "north")
        cf_product = keep(table, "product", "widget")
        filtered = Table::Lazy::Filter.apply(table, state(cf_region, cf_product))
        filtered.size.should eq([2, 3])
        filtered.to_a2.should eq([
            ["north".as(Cell), "widget".as(Cell), 10i64.as(Cell)],
            ["north".as(Cell), "widget".as(Cell), 50i64.as(Cell)],
        ])
    end

    it "filter with empty selected_values means zero rows (user unchecked everything)" do
        table = make_filter_table
        cf = Table::Lazy::Filter::ColumnFilter.new(id(table, "region"), Set(Cell).new)
        filtered = Table::Lazy::Filter.apply(table, state(cf))
        filtered.size.should eq([0, 3])
    end

    it "ColumnFilter equality" do
        a = Table::Lazy::Filter::ColumnFilter.new(0, Set{"x".as(Cell)})
        b = Table::Lazy::Filter::ColumnFilter.new(0, Set{"x".as(Cell)})
        c = Table::Lazy::Filter::ColumnFilter.new(0, Set{"y".as(Cell)})
        d = Table::Lazy::Filter::ColumnFilter.new(1, Set{"x".as(Cell)})
        a.should eq(b)
        a.should_not eq(c)
        a.should_not eq(d)
    end

    it "ColumnFilter dup is deep (independent set)" do
        a = Table::Lazy::Filter::ColumnFilter.new(0, Set{"x".as(Cell)})
        b = a.dup
        b.selected_values.add("y".as(Cell))
        a.selected_values.includes?("y".as(Cell)).should be_false
    end

    it "reactivity: filter reflects parent edits on next access" do
        table = make_filter_table
        cf = keep(table, "region", "north")
        filtered = Table::Lazy::Filter.apply(table, state(cf))
        filtered.size.should eq([3, 3])
        # Change row 1 (was "south") to "north"
        table[[1, 0]] = "north".as(Cell)
        filtered.size.should eq([4, 3]) # the same Filtered, re-selected
    end

    # A RECORD ADDED IS SHOWN: each filter that would hide it ticks the record's own value (State#widen), the index
    # returned is the record's in the filter's frame, and on_widen is told once what was ticked.
    it "shows a record it adds, ticking its values in the filters that would hide it" do
        table = make_filter_table
        filters = state(keep(table, "region", "south"), keep(table, "product", "widget", "gadget"))
        told = [] of Array({Int32, Cell})
        filters.on_widen = ->(ticks : Array({Int32, Cell})) { told << ticks; nil }
        filtered = Table::Lazy::Filter::Filtered.new(table, filters)
        filtered.size.should eq([2, 3]) # rows 1 and 3: an earlier row hidden
        token, builds = filters.token, filtered.builds
        filtered.hyperplane_add(0, clusters: {1 => "gizmo".as(Cell)}).should eq([2, 0])
        filtered[[2, 1]].should eq("gizmo")
        filters.should eq(state(keep(table, "region", "south", nil), keep(table, "product", "widget", "gadget", "gizmo")))
        told.should eq([[{id(table, "region"), nil.as(Cell)}, {id(table, "product"), "gizmo".as(Cell)}]])
        filters.token.should_not eq(token)
        filtered.builds.should eq(builds + 1)
    end

    it "ticks nothing for a record its filters pass, and says nothing" do
        table = make_filter_table
        filters = state(keep(table, "region", "north"))
        told = 0
        filters.on_widen = ->(ticks : Array({Int32, Cell})) { told += 1; nil }
        filtered = Table::Lazy::Filter::Filtered.new(table, filters)
        token = filters.token
        filtered.hyperplane_add(0, [-1, 2], clusters: {0 => "north".as(Cell)}).should eq([3, 2]) # the column handed back
        filters.token.should eq(token)
        told.should eq(0)
    end

    it "re-selects once after an edit of its State, without a new Filtered" do
        table = make_filter_table
        filters = state(keep(table, "region", "north"))
        filtered = Table::Lazy::Filter::Filtered.new(table, filters)
        filtered.size.should eq([3, 3])
        builds, structure = filtered.builds, filtered.structure_version
        filters.set_values(id(table, "region"), Set{"south".as(Cell)})
        decided = filtered.structure_version
        decided.should_not eq(structure)
        filtered.structure_version.should eq(decided) # decided once, minted once
        filtered.size.should eq([2, 3])
        filtered.size.should eq([2, 3])
        filtered.builds.should eq(builds + 1)
    end

    it "takes back the ticks of the adds since a token, as a refused act does" do
        table = make_filter_table
        filters = state(keep(table, "region", "north"))
        filtered = Table::Lazy::Filter::Filtered.new(table, filters)
        before = filters.token
        filtered.hyperplane_add(0)
        filters.should eq(state(keep(table, "region", "north", nil)))
        filters.take_back(before)
        filters.should eq(state(keep(table, "region", "north")))
        filtered.size.should eq([3, 3]) # the record stays (nothing removed it), hidden again
        filters.take_back(filters.token) # nothing ticked since: nothing to take back
        filters.should eq(state(keep(table, "region", "north")))
    end

    # A refused act's mark is taken where its State is resolved: a filter whose field left the table is dropped
    # before the mark, so the add's widening is the one edit since it, and take_back finds it (a plain token taken
    # before the drop would not: the drop is an edit of its own between them).
    it "takes back the ticks of an add since a mark, when a filter's field left the table before" do
        c, hash = configured_filter_table
        table = c.run
        filters = state(keep(table, "product", "gadget"), keep(table, "region", "north", "south"))
        filtered = Table::Lazy::Filter::Filtered.new(table, filters)
        filtered.size.should eq([1, 3]) # precondition: the product filter hides a record
        c.toggle_select(c.tree[hash["product"]])
        before = filters.mark(table)
        filters.should eq(state(keep(table, "region", "north", "south"))) # dropped at the mark
        filtered.hyperplane_add(0)
        filters.should eq(state(keep(table, "region", "north", "south", nil)))
        filters.take_back(before)
        filters.should eq(state(keep(table, "region", "north", "south")))
        filtered.size.should eq([2, 2]) # the record stays (nothing removed it), hidden again
    end

    # Every read of a filter resolves it - the Filter section at every rebuild: no filter costs nothing, and a few
    # find their columns in the table's ids, with no map of them.
    it "finds its filters' columns asking the collector for nothing, with filters or none" do
        table = make_filter_table
        none = Table::Lazy::Filter::State.new
        two = state(keep(table, "amount", 10i64), keep(table, "region", "north"))
        found = [] of {Int32, Int32}
        two.resolve(table) { |cf, column| found << {cf.column_id, column} }
        found.should eq([{id(table, "amount"), 2}, {id(table, "region"), 0}])
        none.resolve(table) { raise "no filter to yield" }
        allocated { 100.times { none.resolve(table) { } } }.should eq(0)
        allocated { 100.times { two.resolve(table) { } } }.should eq(0)
    end

    it "decides nothing inside a multiassign, and adds nothing there - a queued record has no row to show" do
        table = make_filter_table
        filters = state(keep(table, "region", "north"))
        filtered = Table::Lazy::Filter::Filtered.new(table, filters)
        filtered.size.should eq([3, 3])
        table.multiassign_begin
        filters.set_values(id(table, "region"), Set{"south".as(Cell)})
        filtered.size.should eq([3, 3]) # the selection held
        expect_raises(CrymbleUI::InvariantViolation) { filtered.hyperplane_add(0) }
        table.multiassign_end
        filtered.size.should eq([2, 3])
    end
end

describe Table::Lazy::Filter::State do
    it "is equal to a State with the same filters, and copies deep" do
        a = state(keep(0, "x"))
        b = a.dup
        b.should eq(a)
        b.token.should_not eq(a.token)
        b.set_values(0, Set{"y".as(Cell)})
        a.should eq(state(keep(0, "x")))
        a.values_of(0).should eq(Set{"x".as(Cell)})
    end

    it "mints its token on every edit" do
        a = Table::Lazy::Filter::State.new
        tokens = [a.token]
        a.add(1, Set{"x".as(Cell)}); tokens << a.token
        a.set_values(1, Set{"y".as(Cell)}); tokens << a.token
        a.widen([{1, "z".as(Cell)}]); tokens << a.token
        a.remove(1); tokens << a.token
        a.clear; tokens << a.token
        tokens.uniq.size.should eq(6)
    end

    it "refuses a second filter on a column, and values of a column without one" do
        a = state(keep(0, "x"))
        expect_raises(CrymbleUI::InvariantViolation) { a.add(0, Set{"y".as(Cell)}) }
        expect_raises(NilAssertionError) { a.values_of(1) }
        expect_raises(NilAssertionError) { a.set_values(1, Set{"y".as(Cell)}) }
    end
end

require "../../src/table/pivot"

# A pivot over a Filtered finds the record it adds in the filter's frame: the Filtered returns the record's index
# in its own frame, and the pivot reads its clusters back there (an earlier record hidden, so the raw row at that
# index is another record).
describe "a pivot over a filter, adding a record" do
    it "returns the new record's cell, not the cell of the raw row at its filtered index" do
        p = Persistency::Default.new
        hash = Hash(String, FieldLID | TableLID | RecordLID).new
        TableReader(Persistency::Default, Persistency::Cell).new(p, hash) << <<-EOT
            People
            Name | Group
            Al | g
            Bo | h
            Cy | g
            Di | h
            EOT
        c = Table::VirtualTable::Configurator(Cell, BaseCell).new(p, hash["People"].as(TableLID))
        c.toggle_select(c.tree)
        root = c.run # column 0: Rank
        filtered = Table::Lazy::Filter::Filtered.new(root, state(keep(root, "Name", "Bo", "Cy", "Di"))) # Al hidden
        fl = Helper(FieldlistCell).array2table(4, [
            0, Table::Lazy::Pivot::Classes::Row.value, 0, true,
            2, Table::Lazy::Pivot::Classes::Column.value, 0, true,
            1, Table::Lazy::Pivot::Classes::Aggregate.value, 0, true])
        pivot = Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell).new(filtered, Table::Lazy::Raw::Indexed.new(fl, 1))
        at = pivot.hyperplane_add(0)
        pivot[[at[0], 0]].should eq(5) # the new record's row: Rank 5
        pivot[at].should be_nil        # its Name, empty - not Di's
    end
end
