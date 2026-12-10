# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

require "./persistency"

# # install "Smart Column Indenter" VSC extension,
# # mark lines, hit Ctrl-I Ctrl-N (or from context menu)
# # use underscore for reference fields (new_referenced)
# # be careful: only first columns can define reference tags!

# persons
# name   | livesin_city | eyecolor_color
# Sauron | Mordor       | Red
# Alan   | Boston       | Grey
class TableReader(T,U)
    def initialize(@persistency : T, @hash = Hash(String, FieldLID|TableLID|RecordLID).new)
    end
    def <<(table_content : String) # its counterpart: the specs' TableWriter#dump (spec/support); the demo document and the specs read with it
        lines = table_content.split("\n")
        while !lines.empty?
            table_name = lines.shift.strip
            assert(!@hash.has_key?(table_name))
            @hash[table_name] = table_lid = @persistency.add_table(table_name)
            header = split(lines.shift, "|")
            index2field_lid = header.map do |field|
                field = split(field.as(String), "_")
                if isref = (field.size > 1)
                    lid = @persistency.add_field(table_lid, field[0].as(String), @hash[field[1].as(String)])
                    @hash[field[0].as(String)] = lid if !@hash.has_key?(field[0].as(String)) # still needed for (old) specs, but disturbs for more flexible (debug) table reading from file
                else
                    lid = @hash[field[0].as(String)] = @persistency.add_field(table_lid, field[0].as(String))
                end
                {lid, isref}
            end
            while (line = lines.shift?) && (line.strip.size > 0)
                record_lid = @persistency.add_record(table_lid)
                split(line, "|").each_with_index do |cell,field_index|
                    if index2field_lid[field_index][1]
                        # reference
                        cell2 = @hash[cell]? # reference -> we take the LID
                    else
                        # no reference
                        cell2 = cell
                        # attention: since at this point during parse it's not known if we will serve as a reference, we cannot check
                        @hash[cell.as(String)] = record_lid if (field_index==0)&&(cell.is_a?(String)) # if we _define_ referencable fields
                    end
                    @persistency.set_value(index2field_lid[field_index][0], record_lid, cell2)
                end
            end
            break if line.nil? # newline starts all over, EOF exists
        end
    end
    private def split(string : String, sep : String) : Array(U)
        string.split(sep).map(&.strip).map{|el| translate(el)}
    end
    private def translate(el : String) : U
        if res = el.to_i64?
        elsif res = el.to_f? # TODO(debug): must stay in line with U
        elsif el == "true"
            res = true
        elsif el == "false"
            res = false
        elsif el == "nil" || el == ""
            res = nil
        else
            res = el
        end
        res.as(U) # cast avoids need of really creating all possible values in this block
    end
end
