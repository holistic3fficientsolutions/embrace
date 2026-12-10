require "spec"
require "./spec_helper"
require "../src/persistency"
require "../src/virtualtable"
require "./support/table_helpers"
require "crymble-ui/testing/perf_counters"

include Persistency

# THE NEW WALKS OF A VALUE WRITE'S PATCH, BOUNDED: the write log's lookup, the read capture's cost inside a rebuild,
# and the rows of a record a table indexes on its first patch. Exact instructions in-process and the bytes the
# measuring thread asks the collector for; each row also checks the walk did its work, so a walk that does nothing
# cannot pass.

private def generated(rows : Int32) : {Persistency::Default, TableLID, Array(FieldLID)}
    p = Persistency::Default.new
    hash = Hash(String, FieldLID | TableLID | RecordLID).new
    records = (1..rows).map { |i| "a#{i} | b#{i} | #{i}" }.join("\n")
    TableReader(Persistency::Default, Persistency::Cell).new(p, hash) << "T\nA | B | C\n#{records}\n"
    {p, hash["T"].as(TableLID), %w(A B C).map { |f| hash[f].as(FieldLID) }}
end

# (on a pinned thread: the counters refuse a fiber the runtime may move - a spec's default context)
private def instructions(&block : ->) : Int64
    sample = nil
    CrymbleUI.on_gui_thread do
        counters = CrymbleUI::Testing::PerfCounters.open
        begin
            sample = counters.measure { block.call }
        ensure
            counters.close
        end
    end
    got = sample.not_nil!
    pending!("the group got no counters here: pinned events before it leave it too few") unless got.counted
    got.instructions
end

private def perf! : Nil
    pending!("no perf_event here (kernel.perf_event_paranoid > 2, or no PMU)") unless CrymbleUI::Testing::PerfCounters.available?
end

describe "the write log's lookup" do
    # O(log N + k): a binary search to the first entry after the version asked, then the k entries
    it "answers the last 4 of a full log in at most 2,000 instructions" do
        perf!
        p, table, fields = generated(10)
        record = p.get_record_lids(table).first
        Persistency.log_limit.times { |i| p.set_value(fields[2], record, i.to_i64) } # the log full
        since = p.version - 4
        p.value_writes_since(since).try(&.size).should eq(4) # warm, and the walk answers
        instructions { p.value_writes_since(since) }.should be <= 2_000
    end
end

describe "the read capture inside a query" do
    it "notes every column a query reads and costs it at most 3 % more" do
        perf!
        p, table, fields = generated(2000)
        query = {table_lids: [table], field_lids: [fields], table_joins: [] of {Int32, Int32}, where_not_nil_columns: [] of Int32}
        p.complex_query(query, true) # warm
        p.capture_reads { p.complex_query(query, true) }.should eq(fields.to_h { |f| {f, Persistency::Role::Value} })
        plain = instructions { p.complex_query(query, true) }
        captured = instructions { p.capture_reads { p.complex_query(query, true) } }
        captured.should be <= plain + plain * 3 // 100
    end
end

# The bytes a table allocates to take its first value write after a rebuild (the sync and one data read), at `rows`
private def first_patch_bytes(rows : Int32) : Int64
    p, table, fields = generated(rows)
    c = Table::VirtualTable::Configurator(Cell, BaseCell).new(p, table)
    c.toggle_select(c.tree)
    vt = c.run
    col = (0...vt.size[1]).find! { |ci| vt.hyperplane_get_name(1, [0, ci]) == "C" } # built
    p.set_value(fields[2], p.get_record_lids(table)[0], 0_i64)
    bytes = 0_i64
    CrymbleUI.on_gui_thread do # pinned: the counters refuse a fiber the runtime may move
        counters = CrymbleUI::Testing::PerfCounters.open
        begin
            bytes = counters.measure do
                vt.version
                vt[[0, col]]
            end.gc_bytes
        ensure
            counters.close
        end
    end
    vt[[0, col]].should eq(0_i64) # control: the write is served
    bytes
end

describe "the rows of a record, indexed on a table's first patch" do
    # One Int32 a row a table node (the rows sorted by the record they hold), allocated at exact capacity: 8000 rows
    # more cost at most 4 bytes a row more, plus 4 KiB of headroom (measured: exactly 4 bytes a row, none of the
    # headroom used). A record => rows Hash, or {record, row} pairs, would cost several times that. The bytes are the
    # ones this thread asks the collector for inside the window (PerfCounters' GC hook): exact, the same in every run -
    # not the collector's process-wide total, which other threads add to.
    it "costs at most 4 bytes a row" do
        small, large = first_patch_bytes(1000), first_patch_bytes(9000)
        puts "    [patch index] 1000 rows #{small} B, 9000 rows #{large} B" if ENV["SPEC_VERBOSE"]?
        (large - small).should be <= 4 * 8000 + 4096
    end
end
