require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"
require "./support/table_probes"

# A VALUE WRITE PATCHES WHAT READ IT, AND PATCHED EQUALS FRESHLY BUILT. After every write, each Shape of the app is
# compared with a FRESH Shape built on the same arrangement, filters, drill and context: size, scroll order, and per
# cell its value, its class, its header info, its assignability and - for a reference cell - the candidate list the
# grid offers. Two-sided: a write that leaves a Shape's structure alone re-derives NONE of its tables (a patch), and
# a write to anything its structure rests on re-derives the table the row names. An implementation that patches
# everything fails the comparison on the rebuild rows; one that rebuilds everything fails the probes on the patch
# rows. Today every value write re-derives every table, so the patch rows are red.
#
# Which writes patch and which re-derive is fixed here, before any implementation (never taken from the mechanism under
# test). They patch: any column but the Shape's grouping, column-header, sort and filter columns; a field the Shape does
# not select; any field of another table it does not reach; a value of an inward-joined table; a joined value in a
# detail layout; a value of a record no row holds. They re-derive: a grouping, column-header, sort or filter column,
# whatever record the write lands on (the rules name fields, not records); a reference pick; a referenced display value;
# a reference field, orphaned too; any metadata write (a commit, a history step, a rollback, the write log overflowing).
# A Shape on a commit that does not see the write - the commit before, another branch - re-derives nothing.
#
# Mutations, run at the code commit and recorded with the rows they turn red:
# - the sync patching a STRUCTURE read too -> the grouping, sort, filter and reference rows;
# - Aggregate's sums not keyed on the content token -> the Σ rows;
# - the read capture only in the main query (not where the references are read) -> "a referenced display value";
# - the VirtualTable's constraint-values cache not cleared when its content moves -> "rows Home's Country > Rank:
#   a joined value (Linz's Country)" and "... a value of a record no row holds (Wien's Country)" (the read before the
#   write reads every Home list, which fills that cache with every City's Country; read again after it, a stale cache
#   lists a City under the Country it left). A group of the Shape's own table constrains no Home list - a list is
#   constrained only by the columns of the table it lists (and the tables that table references) - so no candidate
#   list of a kind grouping by A can show it (the cache's other reader, a record added inside a group, is not a row
#   here);
# - Filtered answering its changed columns without deciding first -> "filtered on D = q: Bo's A, read, then Bo's D"
#   and the drilled sequence;
# - a reference field of the graph not tested first -> "Home's table deleted (an orphaned reference): a reference
#   pick".

# The structure control's hold: one VirtualTable that never catches up with the store, so it serves the rows it last
# built and holds its tokens - a spec-only reopen, inert unless a row names the table. It holds the table's sync
# (rewritten with the code that replaced the version gate it held before - the one line here that moves with the
# code it holds).
class Table::VirtualTable::VirtualTable(T, U)
    class_property spike_held : UInt64? = nil

    private def sync
        return if VirtualTable.spike_held == object_id
        previous_def
    end
end

# === The comparator: what the grid can see of a Shape ===

private record CellView, value : String, kind : String, header : {Bool, Int32}?, assignability : String,
    candidates : Array(String)?

private record ShapeView, size : Array(Int32), order : {Array(Int32), Array(Int32)}, cells : Array(CellView)

# Every cell of the Shape's pivot read as the grid reads it, in the Shape's context. A reference cell's candidate
# list is read as the grid's list offers it: the fulfilling candidates, then the breaking ones.
private def view(shape : ShapeState) : ShapeView
    shape.persistency.with_context(shape.context) do
        rc = shape.matrix_userdata_rc.not_nil!
        size = rc.size
        order = rc.get_scrollorder
        order = {order[0].dup, order[1].dup}
        cells = (0...size[0]).flat_map do |r|
            (0...size[1]).map do |c|
                index = [r, c]
                header = rc.get_header_info(index)
                value = rc[index]?
                candidates = value.as?(ReferenceCell(BaseCell)).try do |ref|
                    (ref.each_defined_fulfilling.map { |x| "+#{x.rank}:#{x.value}" }.to_a +
                     ref.each_defined_breaking.map { |x| "-#{x.rank}:#{x.value}" }.to_a)
                end
                text = value.is_a?(ReferenceCell) ? "#{value.rank}:#{value.value}" : value.inspect
                CellView.new(text, value.class.name, header, rc.get_assignability(index).to_s, candidates)
            end
        end
        ShapeView.new(size, order, cells)
    end
end

# A fresh Shape like this one: the same arrangement, filters, drill and context, every table built anew. A Shape
# that shows the changes of a commit is spawned anew from its parent, as the app spawns one.
private def fresh(shape : ShapeState, parents : Hash(ShapeState, ShapeState)) : ShapeState
    if parent = parents[shape]?
        parent.spawn_diff_shape.not_nil!
    else
        shape.dup_shape("fresh")
    end
end

# The first difference between two views, said - nil when they are equal.
private def difference(a : ShapeView, b : ShapeView) : String?
    return "size #{a.size} vs #{b.size}" unless a.size == b.size
    return "scroll order #{a.order} vs #{b.order}" unless a.order == b.order
    a.cells.zip(b.cells).each_with_index do |(x, y), i|
        return "cell #{i.divmod(a.size[1])}: #{x} vs #{y}" unless x == y
    end
    nil
end

# === The fixture ===

private DATA = <<-EOT
    Cities
    City | Country
    Graz | AT
    Linz | AT
    Bern | CH
    Wien | AT

    People
    Name | A | D | C | B | Ok | Home_City
    Al | x | p | 11 | b1 | | Graz
    Bo | x | q | 12 | b2 | | Linz
    Cy | y | p | 13 | b3 | | Bern
    Di | y | q | 14 | b4 | | Graz

    U
    X | Y
    u1 | 21
    u2 | 22
    EOT

# The app's Shapes: `main` (the Shape the row is about), the others beside it (a Shape on U always), and for each
# Shape the tables a write re-derives, by field: field name => :vt | :filtered | :pivot (or :new - every write
# builds a new chain). A field not listed patches.
private class Scene
    getter ui : EmbraceUI
    getter main : ShapeState
    getter lids : Fixtures::Lids
    getter structure = Hash(ShapeState, Hash(String, Symbol)).new
    getter shows = Hash(ShapeState, Set(String)).new
    getter diff_parents = Hash(ShapeState, ShapeState).new
    getter renewed = Set(ShapeState).new

    # Each table's records in Rank order and its fields by name, read once: a row may delete a table and still name
    # its records and fields.
    @records = Hash(String, Array(RecordLID)).new
    @fields = Hash({String, String}, FieldLID).new

    def initialize(@ui, @main, @lids)
        @lids.each do |name, lid|
            next unless persistency.get_table(MetaFieldLIDs::TableLastTable).any? { |row| row[0] == lid }
            @records[name] = persistency.get_record_lids(lid.as(TableLID))
            persistency.get_field_lids(lid.as(TableLID)).each { |f| @fields[{name, persistency.display_name(f)}] = f }
        end
    end

    def app : EmbraceApp
        @ui.app
    end

    def persistency : Persistency::Default
        app.persistency
    end

    def field(table : String, name : String) : FieldLID
        @fields[{table, name}]
    end

    def record(table : String, rank : Int32) : RecordLID
        @records[table][rank - 1]
    end

    def settle : Nil
        app.request_rebuild
        @ui.renderer.settle_rendering(app)
    end
end

# A reference field and the tables of the graph its Shape reads are structure for every Shape that reads them:
# a pick, a renamed referenced value (F3) - and so is a reference field that no Shape shows.
private PEOPLE_REFS = {"Home" => :vt, "City" => :vt}

private def people_shape_rules(extra = {} of String => Symbol) : Hash(String, Symbol)
    PEOPLE_REFS.merge(extra)
end

private def column_of(shape : ShapeState, name : String) : Int32
    shape.column_names.index(name) || raise ArgumentError.new("no column #{name}; columns: #{shape.column_names}")
end

private def refresh(scene : Scene, shape : ShapeState) : Nil
    Fixtures.refresh(scene.app, scene.ui.renderer, shape)
end

private ALL_PEOPLE = Set{"Name", "A", "D", "C", "Ok", "Home", "City"}

# Each kind of Shape: its setup on a scene whose Shapes are [People, U] (the U Shape's rules already set).
private KINDS = {
    "detail" => ->(s : Scene) : ShapeState? {
        s.structure[s.main] = people_shape_rules
        s.shows[s.main] = ALL_PEOPLE
        nil
    },
    "rows A > Rank" => ->(s : Scene) : ShapeState? {
        Fixtures.pivot(s.main, ["A", "Rank"], aggregates: ["Name", "D", "C", "Ok", "Home"])
        refresh(s, s.main)
        s.structure[s.main] = people_shape_rules({"A" => :pivot})
        s.shows[s.main] = ALL_PEOPLE
        nil
    },
    "rows A, columns D, Σ C" => ->(s : Scene) : ShapeState? {
        Fixtures.pivot(s.main, ["A"], columns: ["D"], aggregates: ["C"])
        refresh(s, s.main)
        s.structure[s.main] = people_shape_rules({"A" => :pivot, "D" => :pivot})
        s.shows[s.main] = Set{"A", "D", "C"}
        nil
    },
    "kanban (columns A, Rank inside)" => ->(s : Scene) : ShapeState? {
        Fixtures.pivot(s.main, {"Rank" => 1}, columns: ["A"], aggregates: ["Name", "C"])
        refresh(s, s.main)
        s.structure[s.main] = people_shape_rules({"A" => :pivot})
        s.shows[s.main] = Set{"Name", "A", "C"}
        nil
    },
    "nested rows A > D > Rank" => ->(s : Scene) : ShapeState? {
        Fixtures.pivot(s.main, {"A" => 0, "D" => 1, "Rank" => 2}, aggregates: ["Name", "C", "Ok", "Home"])
        refresh(s, s.main)
        s.structure[s.main] = people_shape_rules({"A" => :pivot, "D" => :pivot})
        s.shows[s.main] = ALL_PEOPLE
        nil
    },
    "rows Ok > Rank" => ->(s : Scene) : ShapeState? {
        Fixtures.pivot(s.main, ["Ok", "Rank"], aggregates: ["Name", "C"])
        refresh(s, s.main)
        s.structure[s.main] = people_shape_rules({"Ok" => :pivot})
        s.shows[s.main] = Set{"Name", "C", "Ok"}
        nil
    },
    "rows C sorted descending > Rank" => ->(s : Scene) : ShapeState? {
        Fixtures.pivot(s.main, ["C", "Rank"], aggregates: ["Name", "A"])
        fl = s.main.fieldlist.not_nil!
        name_col = Table::Lazy::Pivot::FieldlistColumns::Name.value
        sort_col = Table::Lazy::Pivot::FieldlistColumns::SortAscending.value
        c = (0...fl.size[0]).find! { |ri| fl[[ri, name_col]] == "C" }
        fl[[c, sort_col]] = false
        refresh(s, s.main)
        s.structure[s.main] = people_shape_rules({"C" => :pivot})
        s.shows[s.main] = Set{"Name", "A", "C"}
        nil
    },
    "rows A > Rank, filtered on D = q" => ->(s : Scene) : ShapeState? {
        Fixtures.pivot(s.main, ["A", "Rank"], aggregates: ["Name", "C", "D"])
        s.main.filter_add(s.main.column_id(column_of(s.main, "D")), Set{"q".as(Cell)}) # Bo and Di
        refresh(s, s.main)
        s.structure[s.main] = people_shape_rules({"A" => :pivot, "D" => :filtered})
        s.shows[s.main] = Set{"Name", "A", "C", "D"}
        nil
    },
    "referencing (Home's City and Country)" => ->(s : Scene) : ShapeState? {
        s.ui.expand(s.main, "People", "Home")
        s.ui.expand(s.main, "People", "Home", "Cities")
        s.ui.select_field(s.main, "People", "Home", "Cities", "Country")
        refresh(s, s.main)
        s.structure[s.main] = people_shape_rules
        s.shows[s.main] = ALL_PEOPLE + Set{"Country"}
        nil
    },
    # A grouping column of the referenced table: each group constrains its rows' Home lists to the Cities of its
    # Country - a list the VirtualTable answers from the Country values it holds for every City, Wien too.
    "rows Home's Country > Rank" => ->(s : Scene) : ShapeState? {
        s.ui.expand(s.main, "People", "Home")
        s.ui.expand(s.main, "People", "Home", "Cities")
        s.ui.select_field(s.main, "People", "Home", "Cities", "Country")
        Fixtures.pivot(s.main, ["Home ► Cities:Country", "Rank"], aggregates: ["Name", "A", "C", "Home"])
        refresh(s, s.main)
        s.structure[s.main] = people_shape_rules({"Country" => :pivot})
        s.shows[s.main] = Set{"Name", "A", "C", "Home", "City", "Country"}
        nil
    },
    "ShowAll on a reference (every City, referenced or not)" => ->(s : Scene) : ShapeState? {
        s.ui.expand(s.main, "People", "Home")
        s.ui.expand(s.main, "People", "Home", "Cities")
        s.ui.select_field(s.main, "People", "Home", "Cities", "Country")
        s.ui.select_field(s.main, "People", "Home", "Cities", "(Show all records?)")
        refresh(s, s.main)
        s.structure[s.main] = people_shape_rules
        s.shows[s.main] = ALL_PEOPLE + Set{"Country"}
        nil
    },
    "drilled (the x group of rows A, Σ C)" => ->(s : Scene) : ShapeState? {
        Fixtures.pivot(s.main, ["A"], aggregates: ["C"])
        refresh(s, s.main)
        cell = s.ui.app.persistency.with_context(s.main.context) do
            rc = s.main.matrix_userdata_rc.not_nil!
            rows, cols = rc.size
            found = nil
            (0...rows).each do |r|
                (0...cols).each do |c|
                    found ||= {r, c} if rc.get_assignability([r, c]) == Table::Lazy::Pivot::Assignability::Drilldown
                end
            end
            found.not_nil!
        end
        drilled = s.main.drill_from_cell(cell).not_nil!
        s.structure[s.main] = people_shape_rules({"A" => :pivot})
        s.shows[s.main] = Set{"A", "C"}
        s.app.shapes << drilled
        s.settle
        s.structure[drilled] = people_shape_rules({"A" => :filtered})
        s.shows[drilled] = ALL_PEOPLE
        drilled
    },
    # The two beside it see the commit before the open one, and a branch of their own: no write here reaches them.
    "detail, beside a Shape on the commit before and one on another branch" => ->(s : Scene) : ShapeState? {
        p = s.persistency
        people = s.lids["People"].as(TableLID)
        older = ShapeState.new("People (the commit before)", p, s.main.context.clone, people)
        s.main.do_commit
        u = s.app.shapes.find! { |x| x.table_name == "U" } # U follows the open commit, so its writes need none
        p.with_context(u.context) { p.context.current_commit = s.main.context.current_commit }
        u.update(true)
        # Written BEFORE its Shape is made: a Shape whose commit is no leaf moves to the first leaf (the open one), so
        # the write that branches off must come first
        apart = older.context.clone
        p.with_context(apart) { p.set_value(s.field("People", "Name"), s.record("People", 4), "Dy") }
        branch = ShapeState.new("People (another branch)", p, apart, people)
        raise "not apart: #{branch.context.current_commit}" if branch.context.current_commit == s.main.context.current_commit
        s.app.shapes << older << branch
        s.settle
        s.structure[s.main] = people_shape_rules
        s.shows[s.main] = ALL_PEOPLE
        {older, branch}.each { |x| s.structure[x] = Hash(String, Symbol).new; s.shows[x] = Set(String).new }
        nil
    },
    # The referenced table deleted: Home refers to nothing any Shape reaches - and is still a reference field.
    "detail, Home's table deleted (an orphaned reference)" => ->(s : Scene) : ShapeState? {
        s.persistency.with_context(s.main.context) { s.persistency.remove_table(s.lids["Cities"].as(TableLID)) }
        s.settle
        s.structure[s.main] = {"Home" => :vt}
        s.shows[s.main] = Set{"Name", "A", "D", "C", "Ok"}
        nil
    },
    "showing the changes of the open commit" => ->(s : Scene) : ShapeState? {
        diff = s.main.spawn_diff_shape.not_nil!
        s.app.shapes << diff
        s.settle
        s.structure[s.main] = people_shape_rules
        s.shows[s.main] = ALL_PEOPLE
        s.diff_parents[diff] = s.main
        s.renewed << diff # every write builds it anew (its pivot is replaced)
        s.structure[diff] = Hash(String, Symbol).new
        s.shows[diff] = Set(String).new
        diff
    },
}

# Kinds whose main Shape is on another table: its setup replaces the scene's People Shape.
private INWARD = "Cities, with the People living there (inward through Home)"

# A scene of this kind, settled: [People (or Cities), U], the kind applied. Every Shape's rules are set; the
# returned Shape is the one the row is about (a derived Shape for drill and diff).
private def scene(kind : String) : {Scene, ShapeState}
    app, lids = Fixtures.app_on(DATA, [kind == INWARD ? "Cities" : "People", "U"])
    ui = EmbraceUI.new(app)
    s = Scene.new(ui, app.shapes[0], lids)
    u = app.shapes[1]
    s.structure[u] = Hash(String, Symbol).new
    s.shows[u] = Set{"X", "Y"}
    # Ok as real checkboxes: Al true, Cy false, Bo and Di empty
    ok = s.field("People", "Ok")
    s.persistency.with_context(s.main.context) do
        s.persistency.set_value(ok, s.record("People", 1), true)
        s.persistency.set_value(ok, s.record("People", 3), false)
    end
    s.settle
    if kind == INWARD
        ui.expand(s.main, "Cities", "City")
        ui.expand(s.main, "Cities", "City", EmbraceUI::Inward.new("People", via: "Home"))
        %w(Name C).each { |f| ui.select_field(s.main, "Cities", "City", EmbraceUI::Inward.new("People", via: "Home"), f) }
        refresh(s, s.main)
        s.structure[s.main] = {"Home" => :vt, "City" => :vt}
        s.shows[s.main] = Set{"City", "Country", "Name", "C"}
        return {s, s.main}
    end
    ui.select_field(s.main, "People", "B") # B: a field no People Shape selects
    s.settle
    derived = KINDS[kind].call(s)
    {s, derived.is_a?(ShapeState) ? derived : s.main}
end

# === Writes ===

# A write: its field (table, name), the record it lands on (Rank), its new value - written through the store, in
# the context of the scene's Shape on that table. `shown`: whether the record is one the Shapes show where they show
# the field (for the comparator's control (a)).
private record Write, table : String, field : String, rank : Int32, value : Persistency::Cell | Symbol, shown = true do
    def stored(s : Scene) : Persistency::Cell
        f = s.field(table, field)
        v = value
        case v
        when :same    then s.persistency.with_context(s.main.context) { s.persistency.get_value(f, s.record(table, rank)) }
        when :bern    then s.record("Cities", 3) # a reference pick: Bo's Home from Linz to Bern
        when Symbol   then raise ArgumentError.new("no write value #{v}")
        else               v
        end
    end

    def apply(s : Scene, shape : ShapeState) : Nil
        value = stored(s)
        s.persistency.with_context(shape.context) do
            s.persistency.set_value(s.field(table, field), s.record(table, rank), value)
        end
        s.settle
    end
end

private WRITES = {
    "an aggregate value"                   => Write.new("People", "C", 2, 50_i64),
    "a Bool"                               => Write.new("People", "Ok", 2, true),
    "a grouping column"                    => Write.new("People", "A", 2, "y"),
    "a column-header and filter column"    => Write.new("People", "D", 2, "p"),
    "a reference pick"                     => Write.new("People", "Home", 2, :bern),
    "a referenced display value"           => Write.new("Cities", "City", 2, "Lienz"),
    "a joined value (Linz's Country)"      => Write.new("Cities", "Country", 2, "DE"),
    # Wien is no one's Home: no row of a Shape on People holds it (one showing every City does)
    "a value of a record no row holds (Wien's Country)" => Write.new("Cities", "Country", 4, "DE", shown: false),
    "a field no Shape selects"             => Write.new("People", "B", 2, "bb"),
    "a field of another table"             => Write.new("U", "Y", 2, 99_i64),
    "a value cleared"                      => Write.new("People", "C", 2, nil),
    "the value already stored"             => Write.new("People", "C", 2, :same),
    "nil over nil (an empty checkbox)"     => Write.new("People", "Ok", 2, nil),
}

# Whether a write changes a value this Shape shows - the comparator's control (a) applies then.
private def changes_shown?(s : Scene, shape : ShapeState, write : Write) : Bool
    return false if !write.shown || write.value == :same || (write.field == "Ok" && write.value.nil?)
    s.shows[shape].includes?(write.field)
end

# The Shape a write is made in: the scene's Shape on the written table (People's main, or U's).
private def writer(s : Scene, write : Write) : ShapeState
    s.app.shapes.find { |shape| shape.table_name == write.table } || s.main
end

# Every Shape of the scene judged: what it re-derived against its rules for `fields`, and its view against a fresh
# Shape's. Each claim that fails is said - all of them, so a red row shows every way it is red.
private def judge(s : Scene, chains : Hash(ShapeState, TableProbes::Chain), fields : Array(String)) : Array(String)
    problems = [] of String
    s.app.shapes.each do |shape|
        after = view(shape) # the Shape read in full: a lazy re-derive happens here, before the probes are read
        rules = s.structure[shape]
        tables = s.renewed.includes?(shape) ? [:new] : fields.compact_map { |f| rules[f]? }.uniq
        chain = chains[shape]
        if tables.empty?
            again = chain.rederived(shape)
            problems << "#{shape.title}: re-derived #{again.join(", ")} (must patch)" unless again.empty?
        else
            tables.each { |t| problems << "#{shape.title}: did not re-derive its #{t}" unless chain.rebuilt?(shape, t) }
        end
        if diff = difference(after, view(fresh(shape, s.diff_parents)))
            problems << "#{shape.title}: patched differs from fresh - #{diff}"
        end
    end
    problems
end

private def chains(s : Scene) : Hash(ShapeState, TableProbes::Chain)
    # each read in full first: warm, as the user left it
    s.app.shapes.to_h { |shape| view(shape); {shape, TableProbes::Chain.of(shape)} }
end

# One row: a scene of `kind` (and the row's own `setup`), every Shape read in full, the act (it returns the rule
# keys it wrote - fields, or a pseudo key the row adds to the rules), then every Shape judged. With `control` (true,
# or a write that changes something the row's Shape shows), the comparator's control (a) too: that Shape must
# differ from a fresh one built BEFORE the act.
private def oracle(kind : String, control : Bool | Write = false, setup : Proc(Scene, ShapeState, Nil)? = nil,
                    & : Scene, ShapeState -> Array(String)) : Nil
    s, main = scene(kind)
    setup.try &.call(s, main)
    before = chains(s)
    fresh_before = view(fresh(main, s.diff_parents))
    fields = yield s, main
    problems = judge(s, before, fields)
    control = changes_shown?(s, main, control) if control.is_a?(Write)
    if control && difference(view(main), fresh_before).nil?
        problems << "#{main.title}: the comparator does not see the change (patched equals fresh BEFORE it)"
    end
    problems.should eq([] of String)
ensure
    Persistency.log_limit = 4096
    Table::VirtualTable::VirtualTable.spike_held = nil
end

# Every Shape of the scene re-derives for this pseudo key - a write that reaches every table (metadata, the floor).
private def everywhere(s : Scene, key : String, table : Symbol = :vt) : Array(String)
    s.app.shapes.each { |shape| s.structure[shape][key] = table }
    [key]
end

private ALL_KINDS = KINDS.keys + [INWARD]

describe "a value write through the store, in every Shape kind" do
    ALL_KINDS.each do |kind|
        WRITES.each do |what, write|
            it "#{kind}: #{what}" do
                oracle(kind, control: write) do |s, main|
                    write.apply(s, writer(s, write))
                    [write.field]
                end
            end
        end
    end
end

# The first cell of the Shape's grid satisfying the block, as {row, col} - read in the Shape's context.
private def grid_cell(shape : ShapeState, what : String, & : Cell, {Bool, Int32}? -> Bool) : {Int32, Int32}
    shape.persistency.with_context(shape.context) do
        rc = shape.matrix_userdata_rc.not_nil!
        rows, cols = rc.size
        (0...rows).each { |r| (0...cols).each { |c| return {r, c} if yield rc[[r, c]]?, rc.get_header_info([r, c]) } }
    end
    raise ArgumentError.new("no #{what} in #{shape.title}")
end

private def showing(shape : ShapeState, text : String) : {Int32, Int32}
    grid_cell(shape, "cell showing #{text}") { |v, _| (v.is_a?(ReferenceCell) ? v.value.to_s : v.to_s) == text }
end

# The Shape the grid rows type into: the row's Shape, or - when it refuses edits (one showing a commit's changes) -
# the Shape it was spawned from.
private def editable(s : Scene, shape : ShapeState) : ShapeState
    s.diff_parents[shape]? || shape
end

# Writes through the edited Shape's grid - the bridge its editor and its list commit through (cell_assign,
# cell_assign_reference: Hierarchic#[]=, VirtualTable#[]=, the multiassign), then the app's rebuild.
private GRID_WRITES = {
    "Bo's C typed into its cell" => ->(s : Scene, shape : ShapeState) {
        r, c = showing(shape, "12")
        shape.matrix_adapter.not_nil!.cell_assign(r, c, "50")
        "C"
    },
    "a new name typed into the first cell showing x (a group header renames the group)" => ->(s : Scene, shape : ShapeState) {
        r, c = showing(shape, "x")
        shape.matrix_adapter.not_nil!.cell_assign(r, c, "z")
        "A"
    },
    "Bern picked from the list of Bo's Home" => ->(s : Scene, shape : ShapeState) {
        r, c = grid_cell(shape, "Home showing Linz") { |v, h| h.nil? && v.is_a?(ReferenceCell) && v.value == "Linz" }
        shape.matrix_adapter.not_nil!.cell_assign_reference(r, c, 3)
        "Home"
    },
}

# The kinds each grid write is made in: those whose grid shows the cell it types into.
private SHOWS_HOME = ["detail", "rows A > Rank", "nested rows A > D > Rank", "referencing (Home's City and Country)",
                      "rows Home's Country > Rank",
                      "ShowAll on a reference (every City, referenced or not)", "drilled (the x group of rows A, Σ C)",
                      "detail, beside a Shape on the commit before and one on another branch",
                      "showing the changes of the open commit"]
private GRID_KINDS = {
    "Bo's C typed into its cell" => ALL_KINDS - [INWARD, "detail, Home's table deleted (an orphaned reference)"],
    "a new name typed into the first cell showing x (a group header renames the group)" => ALL_KINDS - [INWARD, "rows Ok > Rank"],
    "Bern picked from the list of Bo's Home" => SHOWS_HOME,
}

describe "a value write through the edited Shape's grid, in every Shape kind" do
    GRID_WRITES.each do |what, act|
        GRID_KINDS[what].each do |kind|
            it "#{kind}: #{what}" do
                oracle(kind, control: true) do |s, main|
                    field = act.call(s, editable(s, main))
                    s.settle
                    [field]
                end
            end
        end
    end

    it "detail: C typed with the keyboard (EmbraceUI), then Ok set with Ctrl+T" do
        oracle("detail", control: true) do |s, main|
            s.ui.type_into_cell(main, 2, "C", "50")
            s.ui.press_on_cell(main, 2, "Ok", "Ctrl+T")
            ["C", "Ok"]
        end
    end

    # Twins: a City lived in by two people shows on two rows; both show the write.
    it "#{INWARD}: Graz's Country typed into one of its two rows" do
        oracle(INWARD, control: true) do |s, main|
            r, c = showing(main, "AT")
            main.matrix_adapter.not_nil!.cell_assign(r, c, "SI")
            s.settle
            ["Country"]
        end
    end

    # A second write through the patched Shape lands on its own record.
    it "rows A > Rank: Bo's C, then Di's Name, typed into their cells" do
        oracle("rows A > Rank", control: true) do |s, main|
            r, c = showing(main, "12")
            main.matrix_adapter.not_nil!.cell_assign(r, c, "50")
            s.settle
            r, c = showing(main, "Di")
            main.matrix_adapter.not_nil!.cell_assign(r, c, "Dee")
            s.settle
            name = s.persistency.with_context(main.context) do
                s.persistency.get_value(s.field("People", "Name"), s.record("People", 4))
            end
            name.should eq("Dee")
            ["C", "Name"]
        end
    end

    # A move writes several fields in one multiassign: the record takes the clusters of the cell it lands on - in
    # rows A > Rank its Rank too, a rank moved (metadata: every table re-derives).
    {"rows A > Rank" => true, "rows A, columns D, Σ C" => false}.each do |kind, moves_rank|
        it "#{kind}: Bo's cell dragged onto Cy's" do
            oracle(kind, control: true) do |s, main|
                from = kind == "rows A > Rank" ? showing(main, "Bo") : showing(main, "12")
                to = kind == "rows A > Rank" ? showing(main, "Cy") : showing(main, "13")
                meta = s.persistency.meta_version
                main.matrix_adapter.not_nil!.cell_move(from[0], from[1], to[0], to[1])
                s.settle
                (s.persistency.meta_version != meta).should eq(moves_rank) # control: a rank moved iff Rank groups
                moves_rank ? ["A", "D"] + everywhere(s, "(a rank moved)") : ["A", "D"]
            end
        end
    end

    # Refused before anything is written (text into a reference cell): nothing re-derives.
    it "detail: text typed into a reference cell, refused" do
        oracle("detail") do |s, main|
            r, c = grid_cell(main, "Home showing Linz") { |v, h| h.nil? && v.is_a?(ReferenceCell) && v.value == "Linz" }
            version = s.persistency.version
            main.matrix_adapter.not_nil!.cell_assign(r, c, "Paris")
            s.settle
            s.persistency.version.should eq(version) # control: the refusal wrote nothing
            [] of String
        end
    end
end

describe "a sequence of value writes, read between" do
    it "rows A > Rank: Bo's A to y, read, back to x" do
        oracle("rows A > Rank") do |s, main|
            Write.new("People", "A", 2, "y").apply(s, main)
            view(main)
            Write.new("People", "A", 2, "x").apply(s, main)
            ["A"]
        end
    end

    it "detail: two writes to one cell, no read between" do
        oracle("detail", control: true) do |s, main|
            ok = s.field("People", "C")
            s.persistency.with_context(main.context) do
                s.persistency.set_value(ok, s.record("People", 2), 50_i64)
                s.persistency.set_value(ok, s.record("People", 2), 60_i64)
            end
            s.settle
            ["C"]
        end
    end

    # The filter decides first: after a grouping write kept its selection, a write to the filter column must reach
    # the pivot as a re-selection.
    it "rows A > Rank, filtered on D = q: Bo's A (a grouping column), read, then Bo's D (the filter column)" do
        oracle("rows A > Rank, filtered on D = q", control: true) do |s, main|
            Write.new("People", "A", 2, "y").apply(s, main)
            view(main)
            Write.new("People", "D", 2, "p").apply(s, main)
            ["A", "D"]
        end
    end

    it "drilled (the x group of rows A, Σ C): Bo's C, read, then Bo's A (the drill's filter column)" do
        oracle("drilled (the x group of rows A, Σ C)", control: true) do |s, main|
            Write.new("People", "C", 2, 50_i64).apply(s, main)
            view(main)
            Write.new("People", "A", 2, "y").apply(s, main)
            ["C", "A"]
        end
    end

    it "rows A > Rank: a patch, then a field-list drag, then a read" do
        oracle("rows A > Rank", control: true) do |s, main|
            Write.new("People", "C", 2, 50_i64).apply(s, main)
            Fixtures.pivot(main, ["D", "Rank"], aggregates: ["Name", "A", "C"])
            refresh(s, main)
            s.structure[main]["(arrangement)"] = :pivot
            ["C", "(arrangement)"]
        end
    end

    # F2: past the log's bound a table re-derives by the metadata path - every table.
    it "detail: one write more than the log keeps (log_limit = 2)" do
        oracle("detail", control: true) do |s, main|
            Persistency.log_limit = 2
            c = s.field("People", "C")
            s.persistency.with_context(main.context) do
                (50..52).each { |v| s.persistency.set_value(c, s.record("People", 2), v.to_i64) }
            end
            s.settle
            everywhere(s, "(past the log)")
        end
    end

    # The VirtualTable keeps up (read after each write); the pivot, not read, falls behind the log: it cannot be told
    # which columns moved, so it re-derives - and every Simple of its new tree is built once.
    it "rows A > Rank: more patches than the log keeps while the pivot is not read (log_limit = 2)" do
        oracle("rows A > Rank") do |s, main|
            Persistency.log_limit = 2
            c = s.field("People", "C")
            vt = main.unfiltered_vt.not_nil!
            (50..52).each do |v|
                s.persistency.with_context(main.context) { s.persistency.set_value(c, s.record("People", 2), v.to_i64) }
                s.persistency.with_context(main.context) { vt.size; vt[[0, 0]]? }
            end
            s.settle
            s.structure[main]["(past the log, downstream)"] = :pivot
            s.app.shapes.each { |shape| s.structure[shape]["(past the log, downstream)"] ||= :vt }
            view(main)
            simples = main.persistency.with_context(main.context) { main.matrix_userdata_rc.not_nil!.spec_simples }
            simples.map { |x| x.as(Table::Lazy::Pivot::Simple(Cell, BaseCell)).builds }.uniq.should eq([1])
            ["(past the log, downstream)"]
        end
    end
end

describe "a write that is no value write re-derives every table it reaches" do
    it "a rolled-back transaction" do
        oracle("rows A > Rank") do |s, main|
            c = s.field("People", "C")
            expect_raises(Exception, "refused") do
                s.persistency.with_context(main.context) do
                    s.persistency.transaction { s.persistency.set_value(c, s.record("People", 2), 77_i64); raise "refused" }
                end
            end
            s.settle
            everywhere(s, "(rollback)")
        end
    end

    it "a commit that keeps U's writes open (float_writes)" do
        oracle("detail") do |s, main|
            u = s.app.shapes.find! { |x| x.table_name == "U" }
            Write.new("U", "Y", 2, 99_i64).apply(s, main)
            main.do_commit(Set{s.lids["U"].as(TableLID)})
            s.settle
            s.structure[main]["(commit)"] = :vt
            s.structure[u]["(commit)"] = :vt
            ["(commit)", "Y"]
        end
    end

    it "a history step back and forward again" do
        commit_and_write = ->(s : Scene, main : ShapeState) {
            main.do_commit
            s.settle
            Write.new("People", "C", 2, 50_i64).apply(s, main)
            nil
        }
        oracle("rows A > Rank", setup: commit_and_write) do |s, main|
            main.navigate_history(-1)
            s.settle
            view(main)
            main.navigate_history(1)
            s.settle
            s.structure[main]["(history)"] = :vt
            ["(history)"]
        end
    end
end

describe "the comparator's structure control" do
    # One Shape's VirtualTable held (its gate never opens): a write that adds a group must leave it different from
    # a fresh Shape in size - the comparator sees a structure that did not follow.
    it "rows A, columns D, Σ C: Bo's A to a new group z, the VirtualTable held" do
        s, main = scene("rows A, columns D, Σ C")
        chains(s)
        Table::VirtualTable::VirtualTable.spike_held = main.unfiltered_vt.not_nil!.object_id
        Write.new("People", "A", 2, "z").apply(s, main)
        held, built = view(main), view(fresh(main, s.diff_parents))
        (held.size != built.size || held.order != built.order).should be_true
    ensure
        Table::VirtualTable::VirtualTable.spike_held = nil
    end
end
