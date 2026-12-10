# Spec support for the table layer: what only specs use, out of production (decision 2 of the 2026-11 elegance
# phase). Every spec that builds tables from text or reads them back requires it.
require "../../src/table_reader"
require "../../src/virtualtable"

module Helper(T)
    def self.string2table(columns : Int32, text : String) : Table::Lazy::Raw::Memory(T)
        arr = text.split(/[ \t\n,]+/).select{|el| el!=""}.map do |el|
            if res = el.to_i64?
            elsif res = el.to_f? # TODO(debug): must stay in line with T
            elsif el == "true"
                res = true
            elsif el == "false"
                res = false
            elsif el == "nil"
                res = nil
            else
                res = el
            end
            res.as(T) # cast avoids need of really creating all possible values in this block
        end.as(Array(T))
        Table::Lazy::Raw::Memory(T).new([arr.size//columns,columns]).load(arr)
    end
    def self.array2table(columns : Int32, arr : Array) : Table::Lazy::Raw::Memory(T)
        Table::Lazy::Raw::Memory(T).new([arr.size//columns,columns]).load(arr.map {|el| (el.is_a?(Int32) ? el.to_i64 : el).as(T)})
    end
end

def toBaseCellsArray(arr)
    arr.map do |el|
        if el.is_a?(Int)
            el.to_i64.as(Cell)
        else
            el.as(Cell)
        end
    end
end

class TableWriter(T,U)
    def initialize(@persistency : T)
    end
    def dump : String # counterpart to TableReader#<< (src/table_reader.cr)
        # beware: currently not doing top. sort (but silently assuming tables have been created in topsort order)
        res = Array(String).new
        recordlid2value = Hash(RecordLID,U).new
        tabletable = @persistency.get_table(MetaFieldLIDs::TableLastTable) # columns RecordLID==TableLID, rank, name
        tabletable.each do |row|
            table_lid, table_name = row[0].as(FieldLID), row[2].as(String)
            field_lids = @persistency.get_field_lids(table_lid) # : Array(FieldLID)
            target_fieldindex2name = Hash(Int32,String).new
            field_lids.each.with_index do |field_lid, i|
                if target_field_lid = @persistency.get_value(MetaFieldLIDs::RefersTo, field_lid).as(FieldLID?)
                    target_fieldindex2name[i] = @persistency.get_value(MetaFieldLIDs::Names, target_field_lid).as(String)
                    recordlid2value.merge!(@persistency.get_field(target_field_lid, false)) {|k,v1,v2| assert(v1==v2)} # record_lid=>value, all reference tags (dense)
                end
            end
            res << table_name
            field_names = field_lids.map {|lid| @persistency.get_value(MetaFieldLIDs::Names, lid).as(String)}
            res << field_names.map_with_index {|el,i| target_fieldindex2name.has_key?(i) ? el+"_"+target_fieldindex2name[i] : el}.join(" | ")
            content = @persistency.get_table(table_lid) # : Array(Array(T)) # a shorthand; including leading RecordLID and Rank columns
            content.each do |row|
                res << row[2..].map_with_index {|el,i| target_fieldindex2name.has_key?(i) ? recordlid2value[el]? : el}.map {|el| el.nil? ? "nil" : el}.join(" | ")
            end
            res << ""
        end
        res.join("\n")
    end
end

abstract class Table::Base(T)
    def to_a2 # 2-dim only due to Crystal's static typing; TODO(table): could generalise to a fixed number of dimensions via macros
        assert(!(size.size!=2))
        res = Array(Array(T)).new # convention: no rows unless every dimension has values (the iterator yields none)
        each.with_index2 do |el, index|
            res << Array(T).new if index[1] == 0 # a row starts
            res[-1] << el
        end
        res
    end
end

class Table::VirtualTable::Configurator(T,U)
    # The tree as the specs read it: per node its level and its display name (a table's indented)
    def to_a
        update
        arr = Array({Int32,String}).new
        @tree.dfs_down do |_,node,level|
            text = (level%2==0 ? "  " : "") + @display_name[node].join
            arr << {level,text}
        end
        arr
    end
end

# class for arbitrary permutation of dimensions
class Table::Lazy::Raw::Permuted(T) < Table::Lazy::Raw::Base(T)
    include Table::Lazy::Wrapper(T)
    private def upstream : Table::Lazy::Base(T); @parent; end
    def initialize(@parent : Table::Lazy::Base(T), @permutation : Array(Int32)|{Int32})
        assert(!(@permutation.size != @parent.size.size))
        assert(!(@permutation.to_a.uniq.size != @parent.size.size))
    end
    def size : Index
        s = @parent.size
        s.map_with_index {|_,i| s[@permutation[i]]}
    end
    protected def map_cell(index : Index) : {Table::Lazy::Base(T),Index}
        index2 = index.map_with_index {|_,i| index[@permutation[i]]}
        {@parent, index2}
    end
    protected def map_hyperplane(dimension : Int32, index : Index) : {Table::Lazy::Base(T),Int32,Index}|Nil
        {@parent, dimension, map_cell(index)[1]}
    end
end
