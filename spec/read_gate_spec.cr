require "spec"
require "./spec_helper"
require "../src/persistency"
require "../src/virtualtable"
require "./support/table_helpers"
require "crymble-ui/testing/perf_counters"

include Persistency

# A cell read asks every gate below it whether its inputs moved - the table's and its field tree's. The question names
# the context the table is bound to; answering it needs no context switch. Only a rebuild reads the store, and only
# a rebuild switches to the table's context. Every change the gates key on still reaches the reads.

# Context switches counted - a spec-only reopen, the production stack is unchanged
class Persistency::ContextStack
    class_property pushes = 0_i64

    def push(context : Context = top) : Nil
        ContextStack.pushes += 1
        previous_def
    end
end

private ROWS = 200

private def document : {Persistency::Default, TableLID}
    p = Persistency::Default.new
    hash = Hash(String, FieldLID | TableLID | RecordLID).new
    records = (1..ROWS).map { |i| "a#{i} | b#{i}" }.join("\n")
    TableReader(Persistency::Default, Persistency::Cell).new(p, hash) << "T\nA | B\n#{records}\n"
    {p, hash["T"].as(TableLID)}
end

# A table bound to a context of its own (a Shape's), not the one on top of the stack
private def table(p, table_lid, context = p.context.clone) : {Table::VirtualTable::Configurator(Cell, BaseCell), Table::VirtualTable::VirtualTable(Cell, BaseCell)}
    c = Table::VirtualTable::Configurator(Cell, BaseCell).new(p, table_lid, context)
    c.toggle_select(c.tree)
    {c, c.run}
end

private def column(vt, name) : Int32
    (0...vt.size[1]).find! { |ci| vt.hyperplane_get_name(1, [0, ci]) == name }
end

private def read_all(vt) : Nil
    rows, cols = vt.size
    rows.times { |r| cols.times { |c| vt[[r, c]] } }
end

# The bound, between the two measured costs a read (a spec build, 2026-11-05): 945-947 instructions; with the context
# switched twice a read (each gate's question inside a with_context) 1494
private READ_INSTRUCTIONS = 1200

describe "a cell read of a built table" do
    it "switches no context" do
        p, t = document
        _, vt = table(p, t)
        read_all(vt) # built
        before = Persistency::ContextStack.pushes
        read_all(vt)
        (Persistency::ContextStack.pushes - before).should eq(0)
    end

    it "costs at most #{READ_INSTRUCTIONS} instructions (the gates' questions only)" do
        pending!("no perf_event here (kernel.perf_event_paranoid > 2, or no PMU)") unless CrymbleUI::Testing::PerfCounters.available?
        p, t = document
        _, vt = table(p, t)
        read_all(vt) # built
        rows, cols = vt.size
        sample = nil
        CrymbleUI.on_gui_thread do # pinned: the counters refuse a fiber the runtime may move
            counters = CrymbleUI::Testing::PerfCounters.open
            sample = counters.measure { read_all(vt) }
            counters.close
        end
        got = sample.not_nil!
        pending!("the group got no counters here: pinned events before it leave it too few") unless got.counted
        per_read = got.instructions // (rows * cols)
        puts "    [read gate] #{per_read} instructions a read" if ENV["SPEC_VERBOSE"]?
        per_read.should be <= READ_INSTRUCTIONS
    end
end

describe "every change the read gates key on still reaches the reads" do
    it "a value written in the table's context" do
        p, t = document
        ctx = p.context.clone
        _, vt = table(p, t, ctx)
        a = column(vt, "A")
        vt[[0, a]].should eq("a1") # control
        p.with_context(ctx) { p.set_value(p.get_field_lids(t)[0], p.get_record_lids(t)[0], "x") }
        vt[[0, a]].should eq("x")
    end

    it "a value written in another context on the same commit" do
        p, t = document
        p.close_and_add_commit # an open commit both contexts share
        _, vt = table(p, t)
        a = column(vt, "A")
        vt[[1, a]].should eq("a2") # control
        p.set_value(p.get_field_lids(t)[0], p.get_record_lids(t)[1], "y") # the top context, not the table's
        vt[[1, a]].should eq("y")
    end

    it "the table's context moved to another commit (a history step), both ways" do
        p, t = document
        ctx = p.context.clone
        one = ctx.current_commit
        _, vt = table(p, t, ctx)
        a = column(vt, "A")
        p.with_context(ctx) do
            p.close_and_add_commit
            p.set_value(p.get_field_lids(t)[0], p.get_record_lids(t)[0], "two")
        end
        two = ctx.current_commit
        vt[[0, a]].should eq("two") # control
        ctx.current_commit = one
        vt[[0, a]].should eq("a1")
        ctx.current_commit = two
        vt[[0, a]].should eq("two")
    end

    it "a field added (metadata): the field tree and the table show it once selected" do
        p, t = document
        ctx = p.context.clone
        c, vt = table(p, t, ctx)
        cols = vt.size[1]
        field = p.with_context(ctx) { p.add_field(t, "C") }
        c.toggle_select(c.tree[field]) # the tree's hook re-lists the table's fields on the read
        vt.size[1].should eq(cols + 1)
        vt.hyperplane_get_name(1, [0, column(vt, "C")]).should eq("C")
    end

    it "a record added: the table grows by one row" do
        p, t = document
        ctx = p.context.clone
        _, vt = table(p, t, ctx)
        vt.size[0].should eq(ROWS) # control
        p.with_context(ctx) { p.add_record(t) }
        vt.size[0].should eq(ROWS + 1)
    end
end
