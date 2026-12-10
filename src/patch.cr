# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

require "json"
require "crymble-ui/core/assert" # the one assert: crymble-ui's, raising CrymbleUI::InvariantViolation

struct StaticArray(T, N)
    include JSON::Serializable
end

# see https://github.com/crystal-lang/crystal/pull/8893#issuecomment-2646330810
# make Hash more restrictive
class Hash(K, V)
    # def []?(key) # we are less restrictive for #[]?
    #     check_key(key)
    #     previous_def # directly from Hash
    # end
    def [](key)
        check_key(key)
        previous_def # directly from Hash
    end
    def has_key?(key) : Bool
        check_key(key)
        previous_def # directly from Hash
    end
    def includes?(obj) : Bool
        check_keyvalue(obj)
        super # indirectly from Enumerable
    end
    private def check_key(key : K)
    end
    private def check_keyvalue(keyvalue : {K,V})
    end
end

module Enumerable(T)
    def select_with_index(& : T, Int32 -> Bool) : Array(T) # adapted from https://github.com/crystal-lang/crystal/blob/a6fcb1029/src/enumerable.cr#L920
        ary = [] of T
        each_with_index {|e,i| ary << e if yield(e,i)}
        ary
    end
end

# 20240612: base from GPT4, but needed rework to compile
class Object
    def replace(other)
        {% for ivar in @type.instance_vars %}
            @{{ivar.id}} = other.@{{ivar.id}}
        {% end %}
    end
end

class Array(T)
    def self.mix(arrays)
        stride = arrays.size
        s = arrays.map(&.size).max
        res = typeof(arrays[0]).new
        s.times do |i|
            stride.times do |j|
                res << arrays[j][i] if arrays[j].size > i
            end
        end
        res
    end
    def <=>(other : Array(T)) # allow comparison of union typed Arrays by using mycmp
        {% if T.union? %}
            min_size = Math.min(size, other.size)
            0.upto(min_size - 1) do |i|
                n = mycmp(@buffer[i], other.to_unsafe[i])
                return n if n != 0
            end
            size <=> other.size
        {% else %}
            min_size = Math.min(size, other.size)
            0.upto(min_size - 1) do |i|
                n = @buffer[i] <=> other.to_unsafe[i]
                return n if n != 0
            end
            size <=> other.size
        {% end %}
    end
end

# define default constructors (i.e. w/o arguments)
struct Int32
    def self.new : self
        self.new(0)
    end
end
struct Int64
    def self.new : self
        self.new(0)
    end
end

struct Bool
    def self.new : self
        false
    end
    def <=>(other : Bool)
        if self == other
            0
        elsif self
            1
        else
            -1
        end
    end
end

struct Nil
    def self.new : self
        nil
    end
    def <=>(other : Nil)
        0
    end
end

# defines a total order, also for different types and union (compile time) types
def mycmp(x : T, y : U) : Int32 forall T, U
    res = nil
    {% for name in T.union_types %} # union_types also works if T isn't a union -> e.g. [Int32] array literal
        if !res && x.is_a?({{name}})
            if y.is_a?({{name}})
                res = x <=> y
            else
                res = (x.class.name <=> y.class.name)
            end
        end
    {% end %}
    assert(!(res.nil?))
    res
end

module Iterator(T)
    def last
        cur = old = first
        while !cur.is_a?(Iterator::Stop)
            old = cur
            cur = self.next
        end
        old
    end
end

# e.g. pseudo_enum MyEnum, 0i64, 1, [A, B, C]
macro pseudo_enum(name, init, step, values)
    {% for v, i in values %}
        {{name}}::{{v}} = {{init}} + {{i}}*{{step}}
    {% end %}
end
# {% debug %}

class Hash(K,V)
    def sort(&block : {K,V},{K,V} -> Int32) # e.g. to be used `h=h.sort{...}`
        to_a.sort do |x,y|
            block.call(x, y)
        end.to_h
    end
end

struct Set(T)
    def sort(&block : T,T -> Int32) # e.g. to be used `s=s.sort{...}`
        to_a.sort do |x,y|
            block.call(x, y)
        end.to_set
    end
end
