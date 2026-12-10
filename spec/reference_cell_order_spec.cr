require "spec"
require "../spec/spec_helper"
require "../src/global"
require "../src/virtualtable"
require "crymble-ui/testing/perf_counters"

# A ReferenceCell's dropdown order (the fulfilling ranks, then the breaking ones) costs nothing until the dropdown is
# listed: a VirtualTable builds one cell per row of a reference column, and an order per cell would make the build
# rows x referenced records. The costs are read from the GC's allocation counter, never from a clock.

private class NoModifier
    include Interface::ReferenceModifier(String)
    def modify(rank : Int32, value : String)
        raise "not written in this spec"
    end
end

# Answers every constraint with one fixed order - nil: no constraint reaches the column - and records what it was asked.
private class FixedOrder
    include Interface::ReferenceConstrainer(String)
    getter asked = [] of Hash(Int32,Int32)
    def initialize(@order : {Array(Int32), Int32}?)
    end
    def calls : Int32
        @asked.size
    end
    def constrain(constraints : Hash(Int32,Int32)) : {Array(Int32), Int32}?
        @asked << constraints
        @order
    end
end

private def ranks_of(cells) : Array(Int32)
    cells.map(&.rank).to_a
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

# `targets` records in "cities", `rows` records in "persons" each referencing one of them; built, the VT holds one
# ReferenceCell per person.
private def persons_over_cities(targets : Int32, rows : Int32) : Table::VirtualTable::VirtualTable(Cell,BaseCell)
    l = Persistency::Default.new
    cities = l.add_table("cities")
    city = l.add_field(cities, "city")
    city_records = (0...targets).map { |i| r = l.add_record(cities); l.set_value(city, r, "city#{i}"); r }
    persons = l.add_table("persons")
    livesin = l.add_field(persons, "livesin", city)
    rows.times { |i| l.set_value(livesin, l.add_record(persons), city_records[i % targets]) }
    c = Table::VirtualTable::Configurator(Cell,BaseCell).new(l, persons)
    c.toggle_select(c.tree)
    c.run
end

private def reference_column(vt) : Int32
    (0...vt.size[1]).find { |col| vt[[0, col]].is_a?(ReferenceCell(BaseCell)) }.not_nil!
end

describe "ReferenceCell dropdown order" do
    values = %w[(none) a b c d e]
    it "lists every defined value as fulfilling, in rank order, and only '(no reference)' as breaking, unconstrained" do
        cell = ReferenceCell(String).new(2, true, values, NoModifier.new, FixedOrder.new(nil))
        ranks_of(cell.each_defined_fulfilling).should eq([1, 2, 3, 4, 5])
        ranks_of(cell.each_defined_breaking).should eq([0])
        fulfilling = [] of Int32
        cell.each_defined_fulfilling { |item| fulfilling << item.rank }
        fulfilling.should eq([1, 2, 3, 4, 5])
        breaking = [] of Int32
        cell.each_defined_breaking { |item| breaking << item.rank }
        breaking.should eq([0])
    end

    it "lists the unconstrained order when no constraint reaches the column" do
        constrainer = FixedOrder.new(nil)
        cell = ReferenceCell(String).new(2, true, values, NoModifier.new, constrainer)
        cell.constrain({7 => 1})
        ranks_of(cell.each_defined_fulfilling).should eq([1, 2, 3, 4, 5])
        ranks_of(cell.each_defined_breaking).should eq([0])
        constrainer.calls.should eq(1)
    end

    it "lists only '(no reference)', as breaking, over an empty referenced table" do
        cell = ReferenceCell(String).new(0, true, %w[(none)], NoModifier.new, FixedOrder.new(nil))
        ranks_of(cell.each_defined_fulfilling).should be_empty
        ranks_of(cell.each_defined_breaking).should eq([0])
    end

    it "keeps a running listing on the order it started with when the cell is constrained meanwhile" do
        constrainer = FixedOrder.new({[5, 0, 1, 2, 3, 4], 1})
        cell = ReferenceCell(String).new(2, true, values, NoModifier.new, constrainer)
        listing = cell.each_defined_fulfilling
        cell.constrain({7 => 1})
        cell.each_defined_fulfilling.to_a # the new order is taken
        items = listing.to_a
        ranks_of(items).should eq([1, 2, 3, 4, 5])
        items.first.each_defined_fulfilling.to_a
        constrainer.asked.last.should eq({} of Int32 => Int32) # an item carries the constraints its listing started with
    end

    it "lists the constrainer's order once constrained, split at its first breaking index" do
        constrainer = FixedOrder.new({[4, 2, 0, 1, 3, 5], 2})
        cell = ReferenceCell(String).new(2, true, values, NoModifier.new, constrainer)
        cell.constrain({7 => 1})
        ranks_of(cell.each_defined_fulfilling).should eq([4, 2])
        ranks_of(cell.each_defined_breaking).should eq([0, 1, 3, 5])
        cell.each_defined_fulfilling.map(&.value).to_a.should eq(%w[d b])
        constrainer.calls.should eq(1) # asked once per constrain, not per listing
    end

    it "hands its constraints to each listed item, which lists the same order" do
        constrainer = FixedOrder.new({[3, 0, 1, 2, 4, 5], 1})
        cell = ReferenceCell(String).new(2, true, values, NoModifier.new, constrainer)
        cell.constrain({7 => 1})
        item = cell.each_defined_breaking.to_a.last
        item.rank.should eq(5)
        ranks_of(item.each_defined_fulfilling).should eq([3])
        ranks_of(item.each_defined_breaking).should eq([0, 1, 2, 4, 5])
    end

    it "builds a VirtualTable's reference column at a cost per row that does not grow with the referenced table" do
        targets = 20_000
        reference_column(persons_over_cities(targets, 1)) # warms every path once; the column under measure is a reference
        few = persons_over_cities(targets, 20)
        many = persons_over_cities(targets, 120)
        per_row = (allocated { many.size } - allocated { few.size }) // 100
        # an order per cell would be at least one Int32 per referenced record (it was two: Range#to_a, then `+ [0]`)
        per_row.should be < 4 * targets
    end

    it "lists a reference dropdown at a cost per item that does not grow with the referenced table" do
        targets = 2_000
        vt = persons_over_cities(targets, 1)
        cell = vt[[0, reference_column(vt)]].as(ReferenceCell(BaseCell))
        cell.each_defined_fulfilling.first(1).to_a # warm
        items = 0
        bytes = allocated { cell.each_defined_fulfilling.each { items += 1 } }
        items.should eq(targets)
        (bytes // items).should be < 4 * targets # each listed item is a ReferenceCell: building one must not build an order
    end
end
