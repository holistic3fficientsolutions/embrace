require "../../../src/gui/embrace"

# What a Shape's tables re-derived - per INSTANCE, so a neighbour's re-derive (another Shape, a fresh Shape built to
# compare with) cannot pollute a row: each table object's own build count (the probes the tables keep), and whether
# the Shape still holds the same table objects. Spec support for the specs that judge a write by what it re-derived.

class Table::Lazy::Pivot::Hierarchic(T, U, V)
    # The table the pivot reads (a Filtered, or the VirtualTable) - a spec's probe.
    def spec_parent : Table::Lazy::Raw::Base(T)
        @parent
    end

    # The Simples of its current tree (the root one and every inner one), in tree order - a spec's probe.
    def spec_simples : Array(Table::Lazy::Base(T))
        found = [] of Table::Lazy::Base(T)
        @tree.try &.dfs_down { |_, node, _| found << node.value.table if node.value.table.is_a?(Table::Lazy::Pivot::Simple) }
        found
    end
end

class Table::Lazy::Fieldlist(T, U)
    # The table the field list lists the columns of - a spec's probe.
    def spec_parent : Table::Lazy::Raw::Base(U)
        @parent
    end
end

module TableProbes
    alias VT = Table::VirtualTable::VirtualTable(Cell, BaseCell)
    alias Pivot = Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell)
    alias Filtered = Table::Lazy::Filter::Filtered
    alias Simple = Table::Lazy::Pivot::Simple(Cell, BaseCell)

    # A Shape's tables as objects, and how often each has been built.
    record Chain, pivot : Pivot, filtered : Filtered?, vts : Array(VT), simples : Array(Table::Lazy::Base(Cell)),
        builds : Array(Int32) do
        def self.of(shape : ShapeState) : Chain
            pivot = shape.matrix_userdata_rc.not_nil!
            parent = pivot.spec_parent
            filtered = parent.as?(Filtered)
            vts = [shape.unfiltered_vt, filtered.try(&.raw) || parent, shape.fieldlist.not_nil!.spec_parent]
                .compact_map(&.as?(VT)).uniq(&.object_id)
            simples = shape.persistency.with_context(shape.context) { pivot.size; pivot.spec_simples }
            new(pivot, filtered, vts, simples, counts(pivot, filtered, vts, shape))
        end

        def self.counts(pivot, filtered, vts, shape) : Array(Int32)
            [pivot.builds, filtered.try(&.builds) || 0, shape.fieldlist.not_nil!.structure_builds] + vts.map(&.builds)
        end

        # What re-derived since `self`, by name: nothing when the Shape kept every table object and none was built again
        # (the Simples of its tree included: the same objects, each built once).
        def rederived(shape : ShapeState) : Array(String)
            now = Chain.of(shape)
            names = [] of String
            return ["a new pivot"] unless now.pivot.same?(pivot)
            names << "a new Filtered" unless now.filtered.same?(filtered)
            names << "a new VirtualTable" unless now.vts.map(&.object_id) == vts.map(&.object_id)
            again = Chain.counts(pivot, filtered, vts, shape).zip(builds).map { |n, b| n - b }
            {"the pivot", "the Filtered", "the field list"}.each_with_index { |name, i| names << name if again[i] > 0 }
            names << "the VirtualTable" if again[3..].any?(&.> 0)
            kept = now.simples.map(&.object_id) == simples.map(&.object_id)
            names << "the pivot's Simples" unless kept && now.simples.all? { |s| s.as(Simple).builds == 1 }
            names
        end

        # Whether the named table was built again (or replaced) since `self`.
        def rebuilt?(shape : ShapeState, table : Symbol) : Bool
            now = Chain.of(shape)
            case table
            when :pivot    then !now.pivot.same?(pivot) || now.pivot.builds > builds[0]
            when :filtered then !now.filtered.same?(filtered) || now.filtered.not_nil!.builds > builds[1]
            when :vt       then now.vts.map(&.object_id) != vts.map(&.object_id) ||
                                now.vts.zip(builds[3..]).any? { |v, b| v.builds > b }
            else                !now.pivot.same?(pivot) # :new - a new chain
            end
        end
    end
end
