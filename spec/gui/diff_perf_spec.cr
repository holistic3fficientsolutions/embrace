require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "../support/table_helpers"
require "../../src/constants"
require "crymble-ui/testing/test_renderer"
require "crymble-ui/testing/perf_counters"

# Measurement output, not assertions — these lines told a full-suite run nothing and buried the
# dots. Set SPEC_VERBOSE=1 when you actually want the numbers.
PERF_VERBOSE = !ENV["SPEC_VERBOSE"]?.nil?

# The ratio bounds, each 2x its measured ratio (3 runs, 2026-11-01): diff / dup on the demo 4.4-4.85x in bytes,
# 4.88-4.9x in instructions; 500 / 5 records 35.0-35.4x in bytes, 43.6-43.8x in instructions
PERF1_BYTES        = 10.0
PERF1_INSTRUCTIONS = 10.0
PERF5_BYTES        = 72.0
PERF5_INSTRUCTIONS = 88.0

include Persistency

# Count get_value CALLS to make the diff-Shape construction budgets
# DETERMINISTIC (machine-load-independent) instead of absolute wall-clock.
# Reopened HERE in the spec only — production persistency.cr is byte-for-byte
# untouched; the counter exists solely in the test binary. (A clean
# Layer01(Cell) subclass can't compile: Layer01's Generic modules re-declare
# `abstract def get_value`, so a subclass `super` resolves into the abstract.)
# Counting CALLS above the cache is the algorithmic read count — a redundant
# walk bumps it regardless of caching. probe_reads is shared across every
# persistency instance in the test binary, so reset it right before each
# measured op (see reads_for).
class Persistency::Backend::Cacher(T)
  # Not part of the document: without this, every store in the test binary would save its probe count.
  @[JSON::Field(ignore: true)]
  property probe_reads : Int32 = 0
  def get_value(field_lid : FieldLID, record_lid : RecordLID) : T
    @probe_reads += 1
    previous_def
  end
end

# Performance specs for "Show changes" / diff-Shape feature.
#
# User report: spawning a diff-Shape burns ~1s at 100% CPU before anything
# shows up, while DUPLICATING a shape on the exact same data is fast. The
# difference is the right thing to measure:
#
#   - `ShapeState#dup_shape` uses the CLONE constructor (the protected
#     `initialize(title, other)`), which reuses the parent's Configurator and Fieldlist (cheap).
#   - `ShapeState#spawn_diff_shape` uses the REGULAR constructor
#     `ShapeState.new(title, persistency, ctx, table_lid)` which rebuilds
#     the Configurator from scratch + runs `fieldlist_normalize!` +
#     `apply_diff_record_filter!`. That's the hot path.
#
# Every assertion below is in counters load does not move:
#   - CONSTRUCTION read counts (det 1/2): get_value calls, 5 vs 500 records - a record walk creeping into the O(1)
#     dup path, a quadratic re-walk in spawn_diff_shape;
#   - CONSTRUCTION cost (perf 1/5): the GC's allocated bytes and this thread's instructions, diff vs dup and 500 vs 5
#     records - what the read count does not see (set operations, allocation).
# The FIRST FRAME after a spawn (render work: draws, fill, layout) is no spec: it is the scorecard's spawn_diff_frame
# (tools/scorecard.sh), whose ledger and renderer columns CI gates. See memory/feedback_perf_measurement.

# Parent Shape with 5 Sales rows + 2 pending edits, fully initialized
# (Configurator run, fieldlist built) so dup vs diff comparison is fair.
private def make_parent_shape : {ShapeState, TableLID}
    persistency = Persistency::Default.new
    hash = Hash(String, FieldLID | TableLID | RecordLID).new
    help = TableReader(Persistency::Default, Persistency::Cell).new(persistency, hash)
    help << <<-EOT
        Sales
        Region | Product | Amount
        north | widget | 10
        south | widget | 20
        north | gadget | 30
        south | gadget | 40
        north | widget | 50
    EOT
    persistency.close_and_add_commit
    persistency.close_and_add_commit  # open commit for pending edits
    table_lid = hash["Sales"].as(TableLID)
    amount_field = hash["Amount"].as(FieldLID)
    product_field = hash["Product"].as(FieldLID)
    amounts = persistency.get_field(amount_field)
    rec_10 = amounts.find { |_, v| v == 10i64 }.not_nil![0]
    rec_30 = amounts.find { |_, v| v == 30i64 }.not_nil![0]
    persistency.set_value(amount_field, rec_10, 999i64)
    persistency.set_value(product_field, rec_30, "gizmo")
    context = persistency.context.clone
    parent = ShapeState.new("Sales", persistency, context, table_lid)
    {parent, table_lid}
end

# Large parent (500 rows, 2 edited cells) for the scaling assertion.
private def make_large_parent_shape(record_count : Int32 = 500) : {ShapeState, TableLID}
    persistency = Persistency::Default.new
    hash = Hash(String, FieldLID | TableLID | RecordLID).new
    help = TableReader(Persistency::Default, Persistency::Cell).new(persistency, hash)
    header = "Sales\nRegion | Product | Amount"
    rows = String.build(record_count * 24) do |b|
        record_count.times do |i|
            b << "\n" << (i.even? ? "north" : "south")
            b << " | " << (i % 3 == 0 ? "widget" : (i % 3 == 1 ? "gadget" : "gizmo"))
            b << " | " << (10 + i).to_s
        end
    end
    help << (header + rows)
    persistency.close_and_add_commit
    persistency.close_and_add_commit
    table_lid = hash["Sales"].as(TableLID)
    amount_field = hash["Amount"].as(FieldLID)
    amounts = persistency.get_field(amount_field)
    first_rec = amounts.first[0]
    last_rec = amounts.to_a.last[0]
    persistency.set_value(amount_field, first_rec, 9999i64)
    persistency.set_value(amount_field, last_rec, 8888i64)
    context = persistency.context.clone
    parent = ShapeState.new("Sales", persistency, context, table_lid)
    {parent, table_lid}
end

# What `op` costs on a fresh parent - the GC's allocated bytes and this thread's instructions (-1 without
# perf_event) - each the median of 3, after a warm-up call and GC.collect. Counters load does not move.
private def median_cost_3(setup : -> ShapeState, &op : ShapeState -> _) : CrymbleUI::Testing::PerfCounters::Sample
    samples = [] of CrymbleUI::Testing::PerfCounters::Sample
    CrymbleUI.on_gui_thread do # pinned: the counters refuse a fiber the runtime may move
        counters = CrymbleUI::Testing::PerfCounters.open
        samples = (1..3).map do
            op.call(setup.call) # warm-up: first-use allocations do not count
            fresh = setup.call
            GC.collect
            counters.measure { op.call(fresh) }
        end
        counters.close
    end
    CrymbleUI::Testing::PerfCounters::Sample.new(samples.map(&.instructions).sort[1], samples.map(&.cycles).sort[1],
        samples.map(&.gc_bytes).sort[1], counted: samples.all?(&.counted))
end

# get_value reads incurred by `op` on a freshly-built parent. Deterministic —
# one run suffices (no median/warmup). Resets the shared counter right before
# the op so build/meta reads from earlier don't leak in. dup_shape and
# spawn_diff_shape both reuse the parent's persistency instance, so their reads
# land on the same counter.
private def reads_for(parent : ShapeState, &op : ShapeState -> _) : Int32
    pers = parent.persistency
    pers.probe_reads = 0
    op.call(parent)
    pers.probe_reads
end

describe "diff-Shape performance — failing baseline vs dup_shape" do
    # (det 1) dup_shape is the fast reference: the clone constructor REUSES the
    # parent's Configurator and never walks persistency per record, so its
    # get_value count is O(1) — flat from 5 to 500 records. Deterministic
    # replacement for the old "dup < 50ms" anchor: if a record-walk crept into
    # the fast path, reads would jump ~R-fold (≈130×), not stay flat.
    it "(det 1) dup_shape read-count is flat in record count (O(1) fast path)" do
        reads_small = reads_for(make_parent_shape[0]) { |p| p.dup_shape("copy") }
        reads_big = reads_for(make_large_parent_shape(500)[0]) { |p| p.dup_shape("copy") }
        ratio = reads_big.to_f / {reads_small, 1}.max
        puts "    [det 1] dup reads: 5-rec=#{reads_small} / 500-rec=#{reads_big} / ratio=#{ratio.round(1)}×" if PERF_VERBOSE
        ratio.should be <= 2.0,
            "dup_shape reads scaled #{ratio.round(1)}× from 5→500 records (#{reads_small}→#{reads_big}); the clone fast path must stay O(1) — a record-walk crept in"
    end

    # (perf 1) spawn_diff_shape against dup_shape on the demo, in what load does not move: the bytes the GC
    # allocated and the instructions retired (this thread), each the median of 3 after GC.collect. dup is the
    # clone constructor (O(1)); diff rebuilds the Configurator, so its ratio is large by design - the bound is
    # 2x the measured ratio: it catches a diff spawn that costs ~2.1x what it does (three spawns in one go red, two
    # do not). The planted re-walk (tools/scorecard/plants.cr) does not cross it on 5 records - perf 5 and det 2 see
    # that one.
    it "(perf 1) spawn_diff_shape allocates no more than #{PERF1_BYTES}x dup_shape on demo" do
        setup = -> { make_parent_shape[0] }
        dup = median_cost_3(setup) { |p| p.dup_shape("copy") }
        diff = median_cost_3(setup) { |p| p.spawn_diff_shape }
        ratio = diff.gc_bytes / {dup.gc_bytes, 1i64}.max.to_f
        puts "    [perf 1] bytes dup = #{dup.gc_bytes} / diff = #{diff.gc_bytes} / ratio = #{ratio.round(2)}x" if PERF_VERBOSE
        ratio.should be <= PERF1_BYTES,
            "spawn_diff_shape allocated #{diff.gc_bytes} bytes vs dup_shape #{dup.gc_bytes} - #{ratio.round(2)}x (budget: #{PERF1_BYTES}x)"
    end

    it "(perf 1) spawn_diff_shape retires no more than #{PERF1_INSTRUCTIONS}x dup_shape's instructions on demo" do
        pending!("no perf_event here (kernel.perf_event_paranoid > 2, or no PMU)") unless CrymbleUI::Testing::PerfCounters.available?
        setup = -> { make_parent_shape[0] }
        dup = median_cost_3(setup) { |p| p.dup_shape("copy") }
        diff = median_cost_3(setup) { |p| p.spawn_diff_shape }
        pending!("the group got no counters here: pinned events before it leave it too few") unless dup.counted && diff.counted
        ratio = diff.instructions / {dup.instructions, 1i64}.max.to_f
        puts "    [perf 1] instructions dup = #{dup.instructions} / diff = #{diff.instructions} / ratio = #{ratio.round(2)}x" if PERF_VERBOSE
        ratio.should be <= PERF1_INSTRUCTIONS,
            "spawn_diff_shape retired #{diff.instructions} instructions vs dup_shape #{dup.instructions} - #{ratio.round(2)}x (budget: #{PERF1_INSTRUCTIONS}x)"
    end

    # (det 2) spawn_diff_shape stays ~linear (O(R·F)) in record count, NOT
    # quadratic. This is the deterministic guard for the historical regression:
    # the original diff walk was ~100× slower than dup — a redundant read-walk.
    # By get_value count, linear is ≈23× for 100× the records; a re-introduced
    # quadratic walk (inner record loop) would be ≈5900×. Budget 50× sits well
    # inside that gap, replacing the old absolute 200ms/500ms wall-clock budgets.
    it "(det 2) spawn_diff_shape read-count scales near-linearly 5→500 records (no quadratic walk)" do
        reads_small = reads_for(make_parent_shape[0]) { |p| p.spawn_diff_shape }
        reads_big = reads_for(make_large_parent_shape(500)[0]) { |p| p.spawn_diff_shape }
        ratio = reads_big.to_f / {reads_small, 1}.max
        puts "    [det 2] spawn_diff reads: 5-rec=#{reads_small} / 500-rec=#{reads_big} / ratio=#{ratio.round(1)}×" if PERF_VERBOSE
        ratio.should be < 50.0,
            "spawn_diff_shape reads scaled #{ratio.round(1)}× from 5→500 records (#{reads_small}→#{reads_big}); linear is ~23×, a quadratic re-walk would be ~5900× (budget: 50×)"
    end

    # (perf 5) spawn_diff_shape from 5 to 500 records, in bytes and instructions (median of 3 after GC.collect).
    # Near-linear by design (the Configurator's one-time O(R x F) build); a quadratic walk would be ~100x more. The
    # bound is 2x the measured ratio.
    it "(perf 5) spawn_diff_shape allocates no more than #{PERF5_BYTES}x from 5 to 500 records" do
        small = median_cost_3(-> { make_parent_shape[0] }) { |p| p.spawn_diff_shape }
        big = median_cost_3(-> { make_large_parent_shape(500)[0] }) { |p| p.spawn_diff_shape }
        ratio = big.gc_bytes / {small.gc_bytes, 1i64}.max.to_f
        puts "    [perf 5] bytes 5 = #{small.gc_bytes} / 500 = #{big.gc_bytes} / ratio = #{ratio.round(2)}x" if PERF_VERBOSE
        ratio.should be <= PERF5_BYTES,
            "spawn_diff_shape's bytes grew #{ratio.round(2)}x from 5 to 500 records (#{small.gc_bytes} -> #{big.gc_bytes}; budget: #{PERF5_BYTES}x)"
    end

    it "(perf 5) spawn_diff_shape retires no more than #{PERF5_INSTRUCTIONS}x the instructions from 5 to 500 records" do
        pending!("no perf_event here (kernel.perf_event_paranoid > 2, or no PMU)") unless CrymbleUI::Testing::PerfCounters.available?
        small = median_cost_3(-> { make_parent_shape[0] }) { |p| p.spawn_diff_shape }
        big = median_cost_3(-> { make_large_parent_shape(500)[0] }) { |p| p.spawn_diff_shape }
        pending!("the group got no counters here: pinned events before it leave it too few") unless small.counted && big.counted
        ratio = big.instructions / {small.instructions, 1i64}.max.to_f
        puts "    [perf 5] instructions 5 = #{small.instructions} / 500 = #{big.instructions} / ratio = #{ratio.round(2)}x" if PERF_VERBOSE
        ratio.should be <= PERF5_INSTRUCTIONS,
            "spawn_diff_shape's instructions grew #{ratio.round(2)}x from 5 to 500 records (#{small.instructions} -> #{big.instructions}; budget: #{PERF5_INSTRUCTIONS}x)"
    end
end
