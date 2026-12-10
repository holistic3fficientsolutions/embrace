require "spec"
require "../../spec/spec_helper"
require "../../src/gui/shape"
require "../support/table_helpers"
require "../../src/constants"
require "./support/fixtures"
require "crymble-ui/testing/perf_counters"

include Persistency

private def make_filter_shape : ShapeState
    persistency, table_lid = Fixtures.sales
    context = persistency.context.clone
    ShapeState.new("Sales", persistency, context, table_lid)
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

describe "ShapeState filter" do
    it "starts with empty filter_state" do
        shape = make_filter_shape
        shape.filter_state.empty?.should be_true
    end

    it "filter_add appends a column filter" do
        shape = make_filter_shape
        shape.filter_add(shape.column_id(0), Set{"north".as(Cell)})
        shape.filter_state.size.should eq(1)
        shape.filter_state[0].column_id.should eq(shape.column_id(0))
        shape.filter_state[0].selected_values.should eq(Set{"north".as(Cell)})
    end

    # A column has one filter: a second add is a caller's mistake (the Filter section offers "Add filter" only for
    # a column without one, a drill sets the values of one it has) - refused loudly, the filter as it was
    it "filter_add refuses a column that has a filter" do
        shape = make_filter_shape
        shape.filter_add(shape.column_id(0), Set{"north".as(Cell)})
        expect_raises(CrymbleUI::InvariantViolation) { shape.filter_add(shape.column_id(0), Set{"south".as(Cell)}) }
        shape.filter_state.size.should eq(1)
        shape.filter_state[0].selected_values.should eq(Set{"north".as(Cell)})
    end

    it "filter_set_values replaces values for a column" do
        shape = make_filter_shape
        shape.filter_add(shape.column_id(0), Set{"north".as(Cell)})
        shape.filter_set_values(shape.column_id(0), Set{"south".as(Cell), "north".as(Cell)})
        shape.filter_state[0].selected_values.should eq(Set{"south".as(Cell), "north".as(Cell)})
    end

    it "filter_set_values refuses a column without a filter" do
        shape = make_filter_shape
        expect_raises(NilAssertionError) { shape.filter_set_values(99, Set{"x".as(Cell)}) }
        shape.filter_state.empty?.should be_true
    end

    it "filter_remove drops a column filter" do
        shape = make_filter_shape
        shape.filter_add(shape.column_id(0), Set{"north".as(Cell)})
        shape.filter_add(shape.column_id(1), Set{"widget".as(Cell)})
        shape.filter_remove(shape.column_id(0))
        shape.filter_state.size.should eq(1)
        shape.filter_state[0].column_id.should eq(shape.column_id(1))
    end

    it "filter_clear! drops everything" do
        shape = make_filter_shape
        shape.filter_add(shape.column_id(0), Set{"north".as(Cell)})
        shape.filter_add(shape.column_id(1), Set{"widget".as(Cell)})
        shape.filter_clear!
        shape.filter_state.empty?.should be_true
    end

    it "exposes column_names from the underlying VirtualTable" do
        shape = make_filter_shape
        # 3 user columns + leading meta columns (RecordLID, Rank). Names should
        # include "Region", "Product", "Amount" somewhere in the list.
        names = shape.column_names
        names.should contain("Region")
        names.should contain("Product")
        names.should contain("Amount")
    end

    it "exposes column_distinct_values with counts" do
        shape = make_filter_shape
        region_idx = shape.column_names.index("Region").not_nil!
        values = shape.column_distinct_values(region_idx)
        # 3 north + 2 south rows
        h = values.to_h
        h["north".as(Cell)].should eq(3)
        h["south".as(Cell)].should eq(2)
    end

    it "applying a filter actually reduces the matrix row count" do
        shape = make_filter_shape
        adapter_before = shape.matrix_adapter.not_nil!
        rows_before = adapter_before.size[0]
        rows_before.should be > 0

        region = shape.column_id(shape.column_names.index("Region").not_nil!)
        shape.filter_add(region, Set{"north".as(Cell)})

        adapter_after = shape.matrix_adapter.not_nil!
        rows_after = adapter_after.size[0]
        rows_after.should be < rows_before
    end

    # An edit of a filter the Shape has re-selects the live Filtered by its State's token: the pivot the grid shows is
    # kept and built once, not replaced by a chain built anew. Only the chain gaining or losing its Filtered (the
    # first filter added, the last removed) builds a new pivot.
    it "re-selects the pivot it shows on an edit of a filter it has, built once" do
        shape = make_filter_shape
        adapter = shape.matrix_adapter.not_nil!
        rows = adapter.size[0]
        region = shape.column_id(shape.column_names.index("Region").not_nil!)
        shape.filter_add(region, Set{"north".as(Cell), "south".as(Cell)})
        pivot = shape.matrix_userdata_rc.not_nil!
        adapter.size[0].should eq(rows) # the precondition: every region ticked
        builds, all = pivot.builds, Table::Lazy::Pivot::Hierarchic.rebuild_count
        shape.filter_set_values(region, Set{"north".as(Cell)})
        adapter.size[0].should be < rows
        shape.matrix_userdata_rc.should be(pivot)
        pivot.builds.should eq(builds + 1)
        Table::Lazy::Pivot::Hierarchic.rebuild_count.should eq(all + 1)
        shape.filter_add(shape.column_id(0), Set{"north".as(Cell), "south".as(Cell)}) # a second filter: the same Filtered
        shape.matrix_userdata_rc.should be(pivot)
        shape.filter_remove(shape.column_id(0))
        shape.matrix_userdata_rc.should be(pivot)
        shape.filter_remove(region) # the last: no Filtered any more
        shape.matrix_userdata_rc.should_not be(pivot)
        adapter.size[0].should eq(rows)
    end

    it "duplicating a shape deep-copies the filter state" do
        shape = make_filter_shape
        shape.filter_add(shape.column_id(0), Set{"north".as(Cell)})
        shape.filter_add(shape.column_id(1), Set{"widget".as(Cell)})

        clone = shape.dup_shape("Clone")
        clone.filter_state.size.should eq(2)
        clone.filter_state.should eq(shape.filter_state) # the same filters...
        clone.filter_state.should_not be(shape.filter_state) # ... in a State of its own

        # Mutate clone — original untouched
        clone.filter_set_values(shape.column_id(0), Set{"south".as(Cell)})
        shape.filter_state[0].selected_values.should eq(Set{"north".as(Cell)})
        clone.filter_state[0].selected_values.should eq(Set{"south".as(Cell)})

        # Mutate original — clone untouched
        shape.filter_remove(shape.column_id(1))
        shape.filter_state.size.should eq(1)
        clone.filter_state.size.should eq(2)
    end

    # The Filter section asks its Shape for the filters at every rebuild. A Shape without a filter pays for nothing but
    # the empty list it returns, and a Shape's few filters find their columns without a map of every column id: the
    # list (exactly as long as the filters) is all a call asks the collector for.
    it "finds its filters' columns asking for no more than the list it returns" do
        shape = make_filter_shape
        shape.filters.should be_empty
        list = instance_sizeof(Array({Table::Lazy::Filter::ColumnFilter, Int32})).to_i64
        allocated { 100.times { shape.filters } }.should be <= 100 * list
        first, second = shape.column_id(0), shape.column_id(1)
        shape.filter_add(second, Set{"widget".as(Cell)})
        shape.filter_add(first, Set{"north".as(Cell)})
        shape.filters.map { |cf, column| {cf.column_id, column} }.should eq([{second, 1}, {first, 0}])
        allocated { 100.times { shape.filters } }.should be <= 100 * (list + 2 * sizeof({Table::Lazy::Filter::ColumnFilter, Int32}))
    end
end
