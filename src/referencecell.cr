# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

require "./global"

# this file is strongly bound to virtualtable.cr

# Test-observability: counts ReferenceCell item materializations (each_defined_* iteration steps —
# the O(referenced_table) cost of enumerating a reference dropdown). The lazy reference dropdown
# builds items only on expand, so painting a COLLAPSED reference cell must add ZERO here.
# Reset + read around a single cell_paint to assert the collapse is O(1). Same intent as the
# render/enumeration counters used elsewhere for headless perf assertions.
module ReferenceCellStats
    class_property materialized : Int32 = 0
end

module Interface::ReferenceModifier(T)
    # Every includer must be a class (see ReferenceModifier in virtualtable.cr): with a generic struct includer
    # ReferenceCell's size depends on the compiler's typing order (crystal-lang/crystal PR #17609), and its copies
    # can lose their tail.
    macro included
        {% raise "#{@type} includes Interface::ReferenceModifier: it must be a class, not a struct" if @type.struct? %}
    end
    abstract def modify(rank : Int32, value : T)
end

module Interface::ReferenceConstrainer(T)
    # Every includer must be a class (see ReferenceModifier in virtualtable.cr): with a generic struct includer
    # ReferenceCell's size depends on the compiler's typing order (crystal-lang/crystal PR #17609), and its copies
    # can lose their tail.
    macro included
        {% raise "#{@type} includes Interface::ReferenceConstrainer: it must be a class, not a struct" if @type.struct? %}
    end
    # {column => rank} constraints -> {all ranks ordered fulfilling first, the index of the first breaking one}, or nil
    # when no constraint reaches the column: the cell then lists its unconstrained order.
    abstract def constrain(constraints : Hash(Int32,Int32)) : {Array(Int32), Int32}?
end

# TODO(refcell): this maps to a searchable dropdown widget (a plain String maps to a text input)
# beware: the rank here is starting from 0 (GUI rank from 1)!
# workflow:
# - gets constructed by somebody calling VT#[]
# - updates VT by somebody calling VT#[]=(index,self); since "somebody" is done from outside: no need to store index here
# - should only deal with rank and value here (VT takes care about recordLID)
# be aware: rank==0 is for "(no reference)"
class ReferenceCell(T)
    include Interface::Referenceable
    @constraints = Hash(Int32,Int32).new
    # The dropdown order: the constrainer's {ranks, first breaking index}, asked only when the dropdown is listed. nil is
    # the unconstrained order, derived, never built (a VT builds one cell per row): ranks 1..n-1 fulfil, then 0
    # "(no reference)" breaks.
    @order : {Array(Int32), Int32}? = nil
    def initialize(@rank : Int32, @showall : Bool, @values : Array(T),
        @modifier : Interface::ReferenceModifier(T),
        @constrainer : Interface::ReferenceConstrainer(T))

        assert(@rank < @values.size)
        @constraints_dirty = false
    end
    def hash(hasher) # needed since struct doesn't work (in class two "identical" instances are treated as not equal)
        @rank.hash(hasher) # attention: assuming only instances of the same ReferenceCell(T)s are put into a Hash!
    end
    def ==(other : ReferenceCell(T))
        rank == other.rank
    end
    property rank : Int32 # gets read (a) from widget or (b) when somebody calls VT#[]= (which modifies DB)
    getter values
    def showall : Bool
        @showall
    end
    protected getter modifier, constrainer
    def constrain(constraints : Hash(Int32,Int32)) # constraints are only used for iterators!
        @constraints = constraints.dup # need to dup because of lazy evaluation
        @constraints_dirty = true
    end
    def value : T # the value to be displayed
        @values[@rank]
    end
    def value=(v : T) : T # directly modifies DB (renames the pointed-to cell)
        @modifier.modify(@rank, v)
        v
    end
    def inspect(io : IO) : Nil # used for p'ing a RC (e.g. when debugging)
        io << "\"#{rank}-#{value}\""
    end
    def each_defined_fulfilling(&) # enumerates all but the undefined ReferenceCell(T)s (e.g. not {0, "(no reference)"}) _and_ not breaking constraints
        update_constraints
        ReferenceCellIterator(T).new(self, @order, @constraints, 0, first_broken_index).each {|el| yield(el)}
    end
    def each_defined_fulfilling
        update_constraints
        ReferenceCellIterator(T).new(self, @order, @constraints, 0, first_broken_index).each
    end
    def each_defined_breaking(&) # enumerates all breaking constraints and the undefined ReferenceCell(T)s (e.g. not {0, "(no reference)"})
        update_constraints
        ReferenceCellIterator(T).new(self, @order, @constraints, first_broken_index, @values.size).each {|el| yield(el)}
    end
    def each_defined_breaking
        update_constraints
        ReferenceCellIterator(T).new(self, @order, @constraints, first_broken_index, @values.size).each
    end
    private def update_constraints
        if @constraints_dirty
            @order = @constrainer.constrain(@constraints)
            @constraints_dirty = false
        end
    end
    private def first_broken_index : Int32
        (order = @order) ? order[1] : @values.size - 1
    end
    private class ReferenceCellIterator(T)
        include Iterator(ReferenceCell(T))
        # The order and the constraints are taken when the listing starts (#constrain replaces the hash, never mutates
        # it): a later #constrain on the cell does not reach a running listing.
        def initialize(@refcell : ReferenceCell(T), @order : {Array(Int32), Int32}?, @constraints : Hash(Int32,Int32),
                       first : Int32, @last : Int32) # last is exclusive
            @index = first
        end
        def next
            if @index < @last
                index = (order = @order) ? order[0][@index] : (@index + 1) % @refcell.values.size # position -> rank
                @index += 1
                ReferenceCellStats.materialized += 1 # one dropdown item built — nonzero iff we enumerated
                rc = ReferenceCell(T).new(index, @refcell.showall, @refcell.values, @refcell.modifier, @refcell.constrainer)
                rc.constrain(@constraints)
                rc
            else
                stop
            end
        end
    end
end
