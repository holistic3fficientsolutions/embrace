require "spec"
require "../spec_helper"
require "../../src/persistency"
require "../../src/virtualtable"
require "../../src/fieldlist"
require "../../src/table/filter"
require "../support/table_helpers"

include Persistency

# WHAT A STRUCTURE CACHE KEEPS ACROSS A VALUE WRITE, read at the model. A table below a pivot answers two tokens - its
# version (anything it serves may have changed) and its structure_version (its frame may have changed) - and, asked
# which columns moved since a pair it read, names them or says it cannot. A version read decides, never re-derives:
# the re-derive runs on the next data read. Red while every value write moves every token and no table can say.

private def document : {Persistency::Default, Hash(String, FieldLID | TableLID | RecordLID)}
    p = Persistency::Default.new
    hash = Hash(String, FieldLID | TableLID | RecordLID).new
    TableReader(Persistency::Default, Persistency::Cell).new(p, hash) << <<-EOT
        T
        A | D | C
        x | p | 11
        x | q | 12
        y | p | 13
        y | q | 14
        EOT
    {p, hash} # the commit the values were read into is open from here on
end

private def records(p : Persistency::Default, hash) : Array(RecordLID)
    p.get_record_lids(hash["T"].as(TableLID))
end

private def table(p : Persistency::Default, hash) : Table::VirtualTable::VirtualTable(Cell, BaseCell)
    c = Table::VirtualTable::Configurator(Cell, BaseCell).new(p, hash["T"].as(TableLID))
    c.toggle_select(c.tree)
    c.run
end

private def column(vt, name : String) : Int32
    (0...vt.size[1]).find! { |ci| vt.hyperplane_get_name(1, [0, ci]) == name }
end

private def pair(t) : {Int32, Int32}
    {t.version, t.structure_version}
end

describe "a filter, asked at its tokens" do
    # The filter decides FIRST: a pivot above it asks the filter which columns moved before the filter re-selects, so
    # the filter must say at that question, not at its next data read.
    it "takes a write to its filter column as a new frame at the token read, and cannot say which columns moved" do
        p, hash = document
        vt = table(p, hash)
        d = column(vt, "D")
        filtered = Table::Lazy::Filter::Filtered.new(vt, Table::Lazy::Filter::State.new([Table::Lazy::Filter::ColumnFilter.new(vt.hyperplane_get_id(1, [0, d]).not_nil!, Set{"q".as(Cell)})]))
        filtered.size.should eq([2, vt.size[1]]) # built: x/q and y/q
        seen = pair(filtered)
        builds = filtered.builds
        p.set_value(hash["D"].as(FieldLID), records(p, hash)[1], "p") # x/q leaves the selection
        filtered.structure_version.should_not eq(seen[1])
        filtered.changed_columns_since(seen).should be_nil
        filtered.builds.should eq(builds) # the token reads decided, nothing re-derived
        filtered.size[0].should eq(1)
        filtered.builds.should eq(builds + 1) # the data read did, once
    end

    it "keeps its frame across a write to another column, and names that column" do
        p, hash = document
        vt = table(p, hash)
        d, c = column(vt, "D"), column(vt, "C")
        filtered = Table::Lazy::Filter::Filtered.new(vt, Table::Lazy::Filter::State.new([Table::Lazy::Filter::ColumnFilter.new(vt.hyperplane_get_id(1, [0, d]).not_nil!, Set{"q".as(Cell)})]))
        filtered.size
        seen = pair(filtered)
        builds = filtered.builds
        p.set_value(hash["C"].as(FieldLID), records(p, hash)[1], 50_i64)
        filtered.version.should_not eq(seen[0]) # a value it serves moved
        filtered.structure_version.should eq(seen[1])
        filtered.changed_columns_since(seen).should eq(Set{c})
        filtered[[0, c]].should eq(50_i64)
        filtered.builds.should eq(builds)
    end
end

# A FILTER IS ON ITS COLUMN'S ID, the table's stable column id: a column before it leaving moves the column, and the
# filter stays on it; its own column leaving drops the filter, where the filter's id no longer resolves.
describe "a filter's column" do
    it "stays the column it was added on when a column before it leaves the table" do
        p, hash = document
        c = Table::VirtualTable::Configurator(Cell, BaseCell).new(p, hash["T"].as(TableLID))
        c.toggle_select(c.tree)
        vt = c.run
        id = vt.hyperplane_get_id(1, [0, column(vt, "D")]).not_nil!
        state = Table::Lazy::Filter::State.new([Table::Lazy::Filter::ColumnFilter.new(id, Set{"q".as(Cell)})])
        filtered = Table::Lazy::Filter::Filtered.new(vt, state)
        filtered.size[0].should eq(2)
        c.toggle_select(c.tree[hash["A"]])
        d = column(vt, "D")
        (0...filtered.size[0]).map { |row| filtered[[row, d]] }.should eq(["q", "q"])
        state.size.should eq(1)
    end

    it "is dropped when its own column leaves the table: every row shows again" do
        p, hash = document
        c = Table::VirtualTable::Configurator(Cell, BaseCell).new(p, hash["T"].as(TableLID))
        c.toggle_select(c.tree)
        vt = c.run
        id = vt.hyperplane_get_id(1, [0, column(vt, "D")]).not_nil!
        state = Table::Lazy::Filter::State.new([Table::Lazy::Filter::ColumnFilter.new(id, Set{"q".as(Cell)})])
        filtered = Table::Lazy::Filter::Filtered.new(vt, state)
        filtered.size[0].should eq(2)
        c.toggle_select(c.tree[hash["D"]])
        filtered.size[0].should eq(4)
        state.empty?.should be_true
    end
end

# The Simples a pivot's tree is made of (the root one and every inner one), in tree order
class Table::Lazy::Pivot::Hierarchic(T, U, V)
    def gate_spec_simples : Array(Table::Lazy::Pivot::Simple(T, U))
        found = [] of Table::Lazy::Pivot::Simple(T, U)
        @tree.try &.dfs_down { |_, node, _| (s = node.value.table).is_a?(Table::Lazy::Pivot::Simple) && (found << s) }
        found
    end
end

# rows A > Rank, aggregate C; D unused
private def pivot(vt) : Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell)
    fl = Table::Lazy::Fieldlist(FieldlistCell, Cell).new(vt)
    name_col = Table::Lazy::Pivot::FieldlistColumns::Name.value
    class_col = Table::Lazy::Pivot::FieldlistColumns::Class.value
    level_col = Table::Lazy::Pivot::FieldlistColumns::Level.value
    (0...fl.size[0]).each do |ri|
        cls, level = case fl[[ri, name_col]]
                     when "A"    then {Table::Lazy::Pivot::Classes::Row, 0}
                     when "Rank" then {Table::Lazy::Pivot::Classes::Row, 1}
                     when "C"    then {Table::Lazy::Pivot::Classes::Aggregate, 0}
                     else             {Table::Lazy::Pivot::Classes::Unused, 0}
                     end
        fl[[ri, class_col]] = cls.value.to_i64
        fl[[ri, level_col]] = level.to_i64
    end
    Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell).new(vt, fl)
end

describe "a pivot's Simples" do
    it "are built once: a write to a column the pivot only shows keeps every Simple of its tree" do
        p, hash = document
        pivot = pivot(table(p, hash))
        before = pivot.to_a2
        simples = pivot.gate_spec_simples
        simples.size.should be > 1 # the root one and the inner ones
        builds = pivot.builds
        p.set_value(hash["C"].as(FieldLID), records(p, hash)[1], 50_i64)
        after = pivot.to_a2
        after.should_not eq(before) # control: the pivot shows the write
        after.flatten.should contain(50_i64)
        pivot.builds.should eq(builds)
        pivot.gate_spec_simples.map(&.object_id).should eq(simples.map(&.object_id))
        simples.map(&.builds).uniq.should eq([1])
    end

    it "are built anew when the pivot groups on the written column" do
        p, hash = document
        pivot = pivot(table(p, hash))
        pivot.to_a2
        simples = pivot.gate_spec_simples
        builds = pivot.builds
        p.set_value(hash["A"].as(FieldLID), records(p, hash)[1], "y")
        pivot.to_a2
        pivot.builds.should eq(builds + 1)
        pivot.gate_spec_simples.map(&.object_id).should_not eq(simples.map(&.object_id))
    end
end

describe "a pivot's version" do
    # A column the field list holds as Unused is part of the table, but nothing the pivot shows or arranges by: a write
    # to it leaves the pivot's version alone (and with it a pending cell cut, whose stamp is that version).
    it "stays across a write to a column it does not lay out, and moves with one it shows" do
        p, hash = document
        pivot = pivot(table(p, hash))
        pivot.to_a2
        v = pivot.version
        p.set_value(hash["D"].as(FieldLID), records(p, hash)[1], "p")
        pivot.version.should eq(v)
        p.set_value(hash["C"].as(FieldLID), records(p, hash)[1], 50_i64)
        pivot.version.should_not eq(v)
    end
end
