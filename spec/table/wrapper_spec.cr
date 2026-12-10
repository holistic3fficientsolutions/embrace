require "spec"
require "../../spec/spec_helper"
require "../../src/table/raw"
require "../../src/table/pivot"
require "../../src/table/filter"
require "../../src/global"

include Table # in order to be able to test protected methods

# A WRAPPER TABLE ANSWERS ITS UPSTREAM'S MULTIASSIGN, and the version of one that serves nothing its upstream could not
# change is its upstream's: a multiassign opened through it is open at its root, read through it, and closed there by
# its end; a write below moves its version to the root's.

private def root : Table::Lazy::Raw::Memory(Cell)
    Table::Lazy::Raw::Memory(Cell).new([2, 2]).load([1i64, 2i64, 3i64, 4i64] of Cell)
end

# A Simple over a table, with no headers (its constructor is a pivot's) - a spec's factory
class Table::Lazy::Pivot::Simple(T, U)
    def self.spec_over(parent : Table::Lazy::Raw::Base(T)) : self
        new(parent, {} of Int32 => Int32, [] of {column: Int32, sort_asc?: Bool}, [] of {column: Int32, sort_asc?: Bool})
    end
end

# Each wrapper over its own root - the wrapper, and whether its version is its root's
private def wrappers : Array({String, Table::Lazy::Raw::Memory(Cell), Table::Lazy::Base(Cell), Bool})
    list = [] of {String, Table::Lazy::Raw::Memory(Cell), Table::Lazy::Base(Cell), Bool}
    m = root; list << {"Sliced", m, Table::Lazy::Raw::Sliced(Cell).new(m, [nil, 0..1]), true}
    m = root; list << {"Reduced", m, Table::Lazy::Raw::Reduced(Cell).new(m, 0, [1]), true}
    m = root; list << {"Derived", m, Table::Lazy::Raw::Derived(Cell).new(m) { |t| t }, true}
    m = root
    derived = Table::Lazy::Raw::Derived(Cell).new(root) { |t| Table::Lazy::Raw::Sliced(Cell).new(t, [nil, 0]) } # over its own root: naming the wrong upstream goes RED
    list << {"Combined", m, Table::Lazy::Raw::Combined(Cell).new(m, 1, derived), true}
    m = root; list << {"Indexed", m, Table::Lazy::Raw::Indexed(Cell).new(m, 1), true}
    m = root; list << {"Permuted", m, Table::Lazy::Raw::Permuted(Cell).new(m, [1, 0]), true}
    m = root; list << {"Aggregate", m, Table::Lazy::Aggregate(Cell).new(m, [[0, 1]]), true}
    m = root; list << {"Simple", m, Table::Lazy::Pivot::Simple(Cell, BaseCell).spec_over(m), true}
    m = root
    list << {"Hierarchic", m, Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell).new(m, Table::Lazy::Raw::Memory(FieldlistCell).new([0, 0])), false}
    m = root
    list << {"Filtered", m, Table::Lazy::Filter::Filtered.new(m, Table::Lazy::Filter::State.new), false}
    list
end

describe "a wrapper table" do
    it "is in a multiassign exactly while its root is, and closes the root's with its end" do
        wrappers.each do |name, m, w, _|
            m.multiassign_begin
            {name, w.is_multiassign?}.should eq({name, true})
            w.multiassign_end
            {name, m.is_multiassign?, w.is_multiassign?}.should eq({name, false, false})
        end
    end

    it "opens its root's multiassign with its begin" do
        wrappers.each do |name, m, w, _|
            w.multiassign_begin
            {name, m.is_multiassign?}.should eq({name, true})
            m.multiassign_end
        end
    end

    it "follows its root's version, when it serves nothing its root could not change" do
        wrappers.each do |name, m, w, follows|
            next unless follows
            before = w.version
            m[[0, 0]] = 9i64
            {name, w.version == before, w.version == m.version}.should eq({name, false, true})
        end
    end

    # The begin flushes a stale derivation first: inside the multiassign it holds what it derived (update is not
    # called there), so a write before the begin shows only if the begin re-derived.
    it "re-derives at its begin when stale (Derived)" do
        m = root
        derived = Table::Lazy::Raw::Derived(Cell).new(m) { |t| Table::Lazy::Raw::Memory(Cell).new(t.size).load(t.to_a) }
        derived[[0, 0]].should eq(1i64)
        m[[0, 0]] = 9i64
        derived.multiassign_begin
        derived[[0, 0]].should eq(9i64)
        m.multiassign_end
    end
end
