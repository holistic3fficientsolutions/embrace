# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

require "../patch"

# The tokens a table's caches key on (a VirtualTable's, a filter's, a pivot's) - minted from ONE process-wide counter,
# so no mint is answered twice and every table's tokens only rise (a field list over a filter sums two of them and
# its memory's counter, which the bound leaves room for); `same?` tells a replaced table from the one before.
module Table::Lazy::Token
    @@last = 0

    def self.mint : Int32
        assert(@@last < Int32::MAX // 4)
        @@last += 1
    end
end

# THE STRUCTURE CACHES' ONE GATE - a filter's row selection, a pivot's tree, a Simple's headers: a cache re-derives
# iff a parent cannot say its structure held, or the columns it says moved meet the columns the cache's last derive
# read. Each parent answers a pair, {version, structure_version}, and `changed_columns_since` a pair it answered
# earlier (Table::Lazy::Base). A decision to re-derive is sticky until the derive, which runs on the next DATA read;
# the parents' pairs and the read columns are recorded AT the derive. Deciding re-derives nothing.
#
# The read columns are captured where a table below reads its root's cells (VirtualTable#[]?, #hyperplane_get_rank,
# #hyperplane_get_default note the root's user column into the innermost open scope); a scope nested in another -
# a Simple built inside its pivot's rebuild, a filter re-selecting inside it - adds its columns to the enclosing one.
module Table::Lazy::Gate
    private SCOPES = [] of Set(Int32)
    @@open = 0 # SCOPES.size, read by #note without touching the stack (every cell read of a root notes)

    # The root user columns read inside the block
    def self.capture(& : -> _) : Set(Int32)
        scope = Set(Int32).new
        SCOPES << scope
        @@open += 1
        begin
            yield
        ensure
            SCOPES.pop
            @@open -= 1
            SCOPES.last?.try &.concat(scope)
        end
        scope
    end

    def self.note(column : Int32) : Nil
        SCOPES.last.add(column) unless @@open == 0
    end

    # Each parent's pair when the cache last looked at it, in the order the cache names its parents
    @gate_seen = [] of {Int32, Int32}
    # A derive decided (or none yet): it runs on the next data read
    @gate_pending = true
    @gate_reads = Set(Int32).new

    # Whether the cache's tokens hold across its `i`th parent's moves since it last looked: the columns of a move it
    # keeps its structure across are yielded. False decides the re-derive (sticky until it runs) - or, while one is
    # pending, says a parent moved again: either way the caller mints. The first look only records.
    # (One parent a call, never a Tuple of them: a Tuple of virtual table types dispatched a call to the wrong class
    # in Crystal 1.22.)
    @[AlwaysInline]
    private def gate_keeps?(parent, i : Int32, & : Set(Int32) ->) : Bool
        version = parent.version
        seen = @gate_seen[i]?
        return true if seen && seen[0] == version # a structure move moves the version too
        gate_moved?(parent, i, seen) { |moved| yield moved }
    end

    # A parent moved since the cache last looked at it: what it moved, and whether the cache's tokens hold
    private def gate_moved?(parent, i : Int32, seen : {Int32, Int32}?, & : Set(Int32) ->) : Bool
        moved = parent.changed_columns_since(seen) if seen && !@gate_pending
        gate_saw(parent, i)
        return true if seen.nil?
        if moved.nil? || moved.intersects?(@gate_reads)
            @gate_pending = true
            return false
        end
        yield moved
        true
    end

    private def gate_pending? : Bool
        @gate_pending
    end

    # The derive, under a read capture; what it read recorded - and, by #gate_saw after it, each parent's pair
    private def gate_derive(& : -> _) : Nil
        @gate_reads = Gate.capture { yield }
        @gate_pending = false
    end

    private def gate_saw(parent, i : Int32) : Nil
        pair = {parent.version, parent.structure_version}
        i < @gate_seen.size ? (@gate_seen[i] = pair) : (@gate_seen << pair)
    end

    # A re-derive forced whatever the parents say (the caller mints)
    private def gate_force! : Nil
        @gate_pending = true
    end
end
