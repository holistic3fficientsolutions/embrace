# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

require "../persistency"

# TablePicker and FieldPicker - state management for table/field selection
# In CrymbleUI, rendering is done by the host (Shape) using combo_box DSL.
# These classes manage the data: available tables/fields, selection state, CRUD operations.

module GUI::Widget

# What a table picker and a field picker share: the list of lids and their names, with a "(no ...)" entry first
# unless suppressed, the one selected, and rename. The list is rebuilt when the context's metadata moves (or the
# selection is set); a subclass names its candidates and its "(no ...)" entry, and adds and removes.
abstract class LidPicker
    class_property rebuild_count : Int64 = 0_i64 # its lists rebuilt (a spec's probe), per subclass
    getter context : Persistency::Context
    @version : Int32? = nil
    @lid_index = 0
    @lids = Array(Int64?).new
    @names = Array(String).new
    @changed = false
    @added_lid : Int64? = nil

    def initialize(@persistency : Persistency::Default, @context : Persistency::Context, @lid : Int64?, @allow_create : Bool, @suppress_empty : Bool)
    end

    def lid : Int64?
        update
        @lid
    end

    def lid=(lid : Int64?) : Int64?
        if @lid != lid
            @lid = lid
            @changed = true
            update(true)
        end
        lid
    end

    def consume_added_lid : Int64?
        res, @added_lid = @added_lid, nil
        res
    end

    def changed? : Bool
        update
        res, @changed = @changed, false
        res
    end

    def names : Array(String)
        update
        @names
    end

    def lid_index : Int32
        update
        @lid_index
    end

    def lids : Array(Int64?)
        update
        @lids
    end

    def allow_create? : Bool
        @allow_create
    end

    def select_index(index : Int32) : Nil
        if index >= 0 && index < @lids.size && index != @lid_index
            @lid = @lids[index]
            @changed = true
            update(true)
        end
    end

    def rename_current(name : String) : Nil
        if lid = @lid
            @persistency.with_context(@context) do
                @persistency.set_value(MetaFieldLIDs::Names, lid, name)
            end
        end
    end

    # The lids it lists, in their order, each with its display name; read in the picker's context.
    private abstract def candidates : Array({Int64, String})
    # The entry for "none selected", listed first.
    private abstract def none_name : String

    private def update(force = false) : Nil
        @persistency.with_context(@context) do
            version = @persistency.meta_version_in(@context) # its list is metadata: tables / fields and their names
            if force || (@version != version)
                self.class.rebuild_count += 1
                listed = candidates
                @lids = [] of Int64?
                @names = [] of String
                if listed.empty? || !@suppress_empty
                    @lids << nil
                    @names << none_name
                end
                listed.each do |lid, name|
                    @lids << lid
                    @names << name
                end
                index = @lids.index(@lid)
                if index.nil?
                    @changed = true
                    index = 0
                end
                @lid_index = index
                @lid = @lids[index]
                @version = version
            end
        end
    end
end

class TablePicker < LidPicker
    def initialize(persistency : Persistency::Default, context : Persistency::Context, *, lid : Persistency::TableLID? = nil, allow_create : Bool = false, suppress_empty : Bool = false, @prefill_table : Bool = false)
        super(persistency, context, lid, allow_create, suppress_empty)
    end

    def add_table(name : String) : Nil
        table_lid = @persistency.with_context(@context) do
            @persistency.add_table(name).tap do |lid|
                if @prefill_table
                    @persistency.add_field(lid, "") # truth: un-named; displays as "(unnamed)"
                    @persistency.add_record(lid)
                end
            end
        end
        @added_lid = table_lid
        self.lid = table_lid
    end

    def remove_current : Nil
        if lid = @lid
            @persistency.with_context(@context) do
                @persistency.remove_table(lid)
            end
            @lid = nil
        end
    end

    private def candidates : Array({Int64, String})
        table = @persistency.get_table(MetaFieldLIDs::TableLastTable)
        table.sort! { |x, y| x[2].as(String) <=> y[2].as(String) }
        table.map do |row|
            lid = row[0].as(Persistency::TableLID)
            {lid, @persistency.display_name(lid)} # blank -> "(unnamed)"
        end
    end

    private def none_name : String
        "(no table)"
    end
end

class FieldPicker < LidPicker
    def initialize(persistency : Persistency::Default, context : Persistency::Context, @table_lid : Persistency::TableLID?, *, lid : Persistency::FieldLID? = nil, allow_create : Bool = true, @suppress_references : Bool = true)
        super(persistency, context, lid, allow_create, false)
    end

    def allow_create? : Bool
        super && !@table_lid.nil?
    end

    def add_field(name : String, ref_field_lid : Persistency::FieldLID? = nil) : Nil
        if table_lid = @table_lid
            field_lid = @persistency.with_context(@context) { @persistency.add_field(table_lid, name, ref_field_lid) }
            @added_lid = field_lid
            self.lid = field_lid
        end
    end

    def remove_current : Nil
        if (table_lid = @table_lid) && (lid = @lid)
            @persistency.with_context(@context) do
                @persistency.remove_field(table_lid, lid)
            end
            @lid = nil
        end
    end

    private def candidates : Array({Int64, String})
        return [] of {Int64, String} unless table_lid = @table_lid
        @persistency.get_field_lids(table_lid).compact_map do |lid|
            {lid, @persistency.display_name(lid)} if !@suppress_references || @persistency.get_value(MetaFieldLIDs::RefersTo, lid).nil? # blank -> "(unnamed)"
        end
    end

    private def none_name : String
        "(no field)"
    end
end

end # module GUI::Widget
