# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

require "./referencecell" # this file is strongly bound to referencecell.cr
require "./weakkeymap"
require "./tree"
require "./persistency"
require "./table/base"
require "./table/raw"
require "./table/gate"
require "./exception"
require "./bidirhash"
require "./constants"
require "./graph"
require "./graphalgos"
require "./idcontainer"

# rules for Configurator
# - tree
#     - level 0 node is a TableLID, alternating per level FieldLID or TableLID as node
#     - FieldLID|PseudoFields as edge
# - a table is always expandable
# - a field is expandable only if its table is expanded _and_ if the field has at least one downward link
# - in an expanded table its upward linked field will stay the first mentioned field
# - fields should always look like
#     - ?? person # if its table is not expanded yet _or_ if the field has no downward link
#     - ?? person (2,0) +/- # if its table is expanded _and_ field has at least one downward link
#     - <- # if it has an upward outgoing link
#     - -> # if it has an upward incoming link
#     -    # if no upward link
# - tables should always look like
#     -   mytable +/- # and be on same indentation as its following field(s)
#     - tables should be boxed (implies potentially large empty areas) with table name boxed by itself
# - a table or its fields can only be selected if table is expanded
# - a collapsed table loses all its selections statuses

# design decisions for algorithms & data structures
# - when fields are created or removed: (a) #is_selected? and #is_expanded? should be preserved, (b) field order should be reflected in tree
#   -> we need an update procedure, which preserves the field DB order
#   -> this update procedure needs a cache for prior tree nodes (incl. all attributes); the key to the cache is the edge FieldLID to the parent
#   -> update should only run when DB changes its meta data (otherwise huge performance penalty; some unit test already took several seconds)
# - the states of #is_* could be part of the tree nodes, since the key for the cache is the FieldLID (not the tree node)
#   - however, records (or mutable_records) led to some issues -> still going for external storage with WeakKeyMap
# - multiple assignments needed; needs to work on topologically sorted tables
#   - consider use case "person","city"->"state","country"; where both "city" and "country" are used as clusters; "city" needs to always be assigned first
#   - also consider that assignment needs to be deterministic in the sense that independent of exploration order in Configurator the outcome of a move should always be the same
# - ReferenceCell is used in VirtualTable, and also supported by #constrain_reference for constraining, but remember:
#   - VT itself does not store the constraints (i.e. #[]? will always return unconstrained references), they are only stored outside (e.g. in Hierarchic or in other ReferenceCells)

# (further) observations for VirtualTable
# - VT has no global rank (only subtables have local ranks)
# - Configurator defines tables (nodes) and references (directed edges)
#   - this defines a directed (non-rooted) tree
#   - this could be topologically sorted, starting with nodes having only out-edges
# - (even) root node rows can show up multiple times in VT

module Table::VirtualTable # part of Table so that e.g. pivot tables can call our protected #version

include Persistency # e.g. for FieldLID
# include Table # e.g. for Table::Index

# from Cantarell-Regular.otf, all have to have equal width
module FieldAffixes
    Empty = " "
    Left = "◄" # e.g. via `font-manager Cousine-Regular.ttf`
    Right = "►" # neither latin nor greek; needs a special glyph range in the font
    Collapsed = "+"
    Expanded = "-"
end

enum PseudoFields
    RecordLID   # only used by VirtualTable (not by Configurator)
    ShowAll     # used by both
    Rank        # used by both
end
PseudoFieldNames = {PseudoFields::Rank => Constant::Rank, PseudoFields::ShowAll => Constant::ShowAll}

alias Tree = RootedTree(FieldLID|PseudoFields, FieldLID|PseudoFields)
# class Tree < RootedTree(FieldLID|PseudoFields, FieldLID|PseudoFields) # FieldLID|PseudoFields as edge, alternating per level FieldLID or TableLID as node
# end

class Configurator(T,U) # TODO(vtable): collapse this Configurator namespace into VirtualTable
    def is_expanded?(node : Tree) : Bool
        update
        @is_expanded[node]
    end
    def is_selected?(node : Tree) : Bool|SomeStruct
        update
        @is_selected[node]
    end

    getter display_name = WeakKeyMap(Tree, {String,String,String}).new # {prefix, main, postfix}
    getter tree : Tree # beware: gets updated by Tree hook mechanism
    @meta_version = 0
    @version = 0
    getter level = WeakKeyMap(Tree, Int32).new
    getter is_incoming = WeakKeyMap(Tree, Bool).new # TODO(vtable): exposed (was protected); only set for table nodes, i.e. every even level
    protected getter user_ids = Set(Int32).new # owned by Configurator, but populated by VT (since VT knows the column order)
    protected getter user_id_mgr = IDContainer(Array(TableLID|FieldLID|PseudoFields)).new # dito
    getter persistency : Persistency::Default
    @is_expanded = WeakKeyMap(Tree, Bool).new
    @is_selected = WeakKeyMap(Tree, Bool|SomeStruct).new
    @is_used = WeakKeyMap(Tree, Bool).new
    @dirty = true
    # The context this Configurator - and the VirtualTable it builds - reads and writes, whatever context is on top
    # of the stack: a Shape's, so its view stays its own after a commit or a history step. Given none, the context
    # on top at construction.
    getter context : Persistency::Context
    def context=(ctx : Persistency::Context) : Persistency::Context
        # The table built on it keys on `version_in(context) + version`: a re-pin must raise that sum - also onto a
        # context of equal or lower version - or the table meets a number it has seen before, for other contents.
        @version += Math.max(@context.version - ctx.version, 0) + 1
        @context = ctx
        @dirty = true
        ctx
    end
    def initialize(@persistency : Persistency::Default, table : TableLID, context : Persistency::Context? = nil)
        @context = context || @persistency.context
        @block_update = true
        @tree = Tree.new(table) {update}
        @persistency.with_context(@context) do
            @display_name[@tree] = {"", @persistency.get_value(MetaFieldLIDs::Names, table).as(String), ""}
            @level[@tree] = 0
            @is_expanded[@tree] = true
            @is_selected[@tree] = false
            @block_update = false
            update(@tree)
        end
    end
    protected def initialize(other : Configurator(T,U), persistency : Persistency::Default)
        @context = other.context
        @block_update = true
        @tree = Tree.new(0i64) # dummy
        @meta_version = 0
        @persistency = persistency
        old2new = Hash(Tree,Tree).new
        other.tree.dfs_down do |e,nold,_|
            # first, clone tree
            nnew = Tree.new(nold.value) {update}
            old2new[nold] = nnew
            if pold = nold.parent
                old2new[pold].add_subtree(e.not_nil!, nnew)
            else
                @tree = nnew
            end
            # second, clone data
            @is_expanded[nnew] = other.is_expanded?(nold)
            @is_selected[nnew] = other.is_selected?(nold)
            @level[nnew] = other.@level[nold]
            @is_incoming[nnew] = other.@is_incoming[nold] if !other.@is_incoming[nold]?.nil?
            @display_name[nnew] = other.@display_name[nold]
            @is_used[nnew] = other.@is_used[nold]
        end
        @meta_version = other.@meta_version
        @version = other.@version
        @user_ids = other.@user_ids.clone
        @user_id_mgr = other.@user_id_mgr.clone
        @block_update = false
    end
    def clone(clone_persistency : Bool) : Configurator(T,U)
        persistency = (clone_persistency ? @persistency.clone : @persistency)
        Configurator(T,U).new(self, persistency)
    end
    def toggle_expand(node : Tree)
        update
        if is_expandable?(node) && (node != @tree) # root always expanded by initialize
            @is_expanded[node] ^= true
            @version += 1
            # needs to be done afterwards, since otherwise new tree cannot be referenced from outside (since we don't
            # change metadata, general `update` does not help)
            @persistency.with_context(@context) { update(node) }
        end
        @dirty = true
    end
    # A new field in `table`'s table, written in this Configurator's context and selected - so whatever shows the
    # Configurator shows it. A collapsed table lists no fields (one reached through a reference starts so): it is
    # opened first, so the field has its row. The one owner for adding a field through the tree (VirtualTable's
    # hyperplane_add, a table's menu).
    def add_field(table : Tree, name : String, refers_to : FieldLID?) : FieldLID
        field = @persistency.with_context(@context) { @persistency.add_field(table.value.as(TableLID), name, refers_to) }
        toggle_expand(table) unless is_expanded?(table)
        field_node = table[field] # read after the write: the tree hook has re-listed the table's fields
        assert(!is_selected?(field_node))
        toggle_select(field_node)
        field
    end
    def toggle_select(node : Tree)
        update
        if is_selectable?(node)
            @is_selected[node] = @is_selected[node] != true # a partly selected table (Some) selects all
            dependable_select(node)
            @version += 1
        end
        @dirty = true
    end
    private def dependable_select(node : Tree)
        is_table = (@level[node] % 2 == 0)
        if is_table # copy selection state from table to (most) children fields
            node.each do |_,n|
                @is_selected[n] = @is_selected[node] if n.value != PseudoFields::ShowAll
            end
        else # field node
            # copy selection state from (most) sibling fields to parent table
            none_selected = all_selected = true
            node.parent.not_nil!.each do |_,n|
                if n.value != PseudoFields::ShowAll
                    if @is_selected[n]
                        none_selected = false
                    else
                        all_selected = false
                    end
                end
            end
            @is_selected[node.parent.not_nil!] = (none_selected ? false : (all_selected ? true : Some))
        end
    end
    def is_used?(node : Tree) : Bool
        update
        @is_used[node]
    end
    def is_expandable?(node : Tree) : Bool
        update
        is_table = (@level[node] % 2 == 0)
        # a table is always expandable
        # a field is expandable iff its table is expanded _and_ has at least one downward link
        is_table || (@is_expanded[node.parent.not_nil!] && @display_name[node][2]!="") # TODO(vtable): infers "has a reference" from the display postfix; query the reference directly
    end
    def is_selectable?(node : Tree) : Bool
        update
        if @level[node] % 2 == 0 # table
            @is_expanded[node]
        else # field
            @is_expanded[node.parent.not_nil!]
        end
    end
    def get_reference(node : Tree) : Tree?
        update
        level = @level[node]
        return nil unless (level % 2 == 1) && (level > 1) # a field node (vs. a table node) of a second or later table
        parent = node.parent.not_nil!
        parent.parent.not_nil! if node.edge_to_parent == parent.edge_to_parent # the field its table was reached through
    end
    # The fully qualified name of a field or a table node, as the walk from the Shape's table writes it: each hop
    # "<field> ►|◄ <table>", joined by ":", a field node's own name last - "Age", "Home ► Cities:Country",
    # "Name ◄ Teams:Team"; a table node ends with the hop reaching it ("Home ► Cities", "Name ◄ Teams"), and the
    # Shape's own table, reached by no hop, is its name ("People")
    def get_fqn(node : Tree) : String
        path = [] of Tree
        while node != @tree
            path.unshift(node)
            node = node.parent.not_nil!
        end
        return @display_name[@tree][1] if path.empty?
        path.each_slice(2).join(":") do |hop| # a field, then the table it reaches (none after a field node's own)
            name = @display_name[hop[0]][1]
            hop[1]?.try { |table| "#{name} #{@is_incoming[table] ? FieldAffixes::Right : FieldAffixes::Left} #{@display_name[table][1]}" } || name
        end
    end
    def run
        update
        VirtualTable(T,U).new(@persistency, self)
    end
    # Did EVERY displayed column arrive without crossing a reference?
    #
    # A base column's user-id path is `[field]`; every reference hop appends `[field1, field2]`, both
    # FieldLIDs - table1's reference field and table2's end of that reference (its edge_to_parent) -
    # so lengths run 1, 3, 5 and a TableLID never appears, though the type admits one. A path
    # longer than 1 means the column was pulled in across a reference, which makes one record
    # paint into several rows.
    #
    # CALLER CONTRACT: the VirtualTable must be current first. `user_ids` is populated by
    # *VirtualTable#update*, never by Configurator#update — so this reads whatever the last VT
    # build left behind, and would answer from a stale set otherwise. ShapeState#alias_free?
    # forces that refresh before calling. Deliberately NOT via Configurator#run, which
    # allocates a fresh VirtualTable and costs O(rows).
    #
    # O(user_id_mgr, ~= displayed columns), allocation-free, short-circuiting.
    def columns_are_unreferenced? : Bool
        ids = user_ids
        return false if ids.empty? # nothing has been built yet — cannot prove it, so don't claim it
        user_id_mgr.each_entry { |path, uid| return false if path.size != 1 && ids.includes?(uid) }
        true
    end
    # Syncs first, unlike a table's version: VirtualTable#update reads this Configurator's tree shape, is_incoming,
    # display_name and level through plain getters right after reading this version - the read is their sync. The
    # counter itself moves only on a toggle (which syncs first). O(schema), never the rows.
    def version : Int32
        update
        @version
    end
    class_property rebuild_count : Int64 = 0_i64 # the tree rebuilt (a spec's probe, as VirtualTable's)
    # The gate reads its key (meta_version_in names the context) without switching to the context: every cell read
    # of the table built on this tree asks it, and only a rebuild reads the store.
    protected def update
        return if @block_update
        meta_version = @persistency.meta_version_in(@context) # the tree reads metadata only
        return unless (@meta_version != meta_version) || @dirty
        @persistency.with_context(@context) do
            @meta_version = meta_version # TODO(vtable): this reset may belong at the end of #update, not here — unverified
            @dirty = false # TODO(vtable): this reset may belong at the end of #update, not here — unverified
            Configurator.rebuild_count += 1
            update(@tree)
            update_caches
        end
    end
    protected def multiassign_begin
        @block_update = true
    end
    protected def multiassign_end
        @block_update = false
    end
    private def update(node : Tree, path = Array(FieldLID|TableLID|PseudoFields).new)
        # triggers the recursive recalculation of all subtrees...
        # ... while preserving the selection status (if possible) and using the current field ordering
        stash = Hash({Tree,FieldLID|PseudoFields}, Tree).new # {parent,field} => child
        node.each do |e,_|
            stash[{node,e}] = node.remove_subtree(e)
        end
        # now update next level
        is_table = (@level[node] % 2 == 0)
        if is_table
            update_table(node, stash)
        else
            update_field(node, path, stash)
        end
        # now recurse to next level
        node.each do |field, child|
            update(child, path + [field])
        end
    end
    private def update_table(node : Tree, stash)
        name = @persistency.display_name(node.value.as(TableLID)) # blank -> "(unnamed)"
        postfix = ""
        if @is_expanded[node]
            update_node(node, PseudoFields::ShowAll, PseudoFields::ShowAll, stash)
            update_node(node, PseudoFields::Rank, PseudoFields::Rank, stash)
            @persistency.get_field_lids(node.value.as(FieldLID)).each do |field|
                update_node(node, field, field, stash)
            end
            postfix = " "+FieldAffixes::Expanded
        elsif @level[node] > 0
            @is_selected[node] = false
            field = node.edge_to_parent.as(FieldLID)
            child = update_node(node, field, field, stash)
            # need to override:
            @is_expanded[child] = false
            @is_selected[child] = false
            postfix = " "+FieldAffixes::Collapsed
        end
        @display_name[node] = {"", name, postfix}
    end
    private def update_field(node : Tree, path : Array(FieldLID|TableLID|PseudoFields), stash)
        field = node.value
        if field.is_a?(PseudoFields)
            @display_name[node] = {FieldAffixes::Empty+" ", PseudoFieldNames[field], ""}
        else # FieldLID
            if node.edge_to_parent == node.parent.not_nil!.edge_to_parent
                if @is_incoming[node.parent.not_nil!]
                    prefix = FieldAffixes::Right+" "
                else
                    prefix = FieldAffixes::Left+" "
                end
            else
                prefix = FieldAffixes::Empty+" "
            end
            field_name = @persistency.display_name(field) # blank -> "(unnamed)"
            postfix = ""
            if @is_expanded[node.parent.not_nil!] # we only show the numbers if the parent table is expanded
                num_outs = @persistency.get_outward_reference(field) ? 1 : 0
                num_ins = @persistency.get_inward_references(field).size
                if num_ins+num_outs > 0
                    postfix = " #{FieldAffixes::Left}#{num_ins},#{FieldAffixes::Right}#{num_outs}"
                    postfix += (@is_expanded[node] ? " "+FieldAffixes::Expanded : " "+FieldAffixes::Collapsed)
                end
            else
                @is_expanded[node] = false # field might have been erroneously set as expanded
            end
            @display_name[node] = {prefix, field_name, postfix}
        end
        if @is_expanded[node]
            out_ref = @persistency.get_outward_reference(node.value.as(FieldLID))
            update_field_node(node, true, out_ref ? [out_ref] : [] of FieldLID, stash)
            update_field_node(node, false, @persistency.get_inward_references(node.value.as(FieldLID)), stash)
        end
        dependable_select(node) # we need this in case of newly created fields in order to propagate the (maybe) changed selection status to the table
    end
    private def update_field_node(node : Tree, is_downward : Bool, fields : Array(FieldLID), stash)
        prefix = (is_downward ? FieldAffixes::Right+" " : FieldAffixes::Left+" ")
        fields.each do |field|
            table = @persistency.get_table_lid(field)
            if !table.nil?
                child = update_node(node, field, table, stash)
                @is_incoming[child] = is_downward
            end
        end
    end
    private def update_node(parent : Tree, edge : FieldLID|PseudoFields, child_value : FieldLID|PseudoFields, stash) : Tree
        # preserving @is_selected and @is_expanded
        if !(child = stash[{parent,edge}]?)
            child = Tree.new(child_value) {update}
            @is_selected[child] = false
            @is_expanded[child] = false
        end
        @level[child] = @level[parent] + 1
        parent.add_subtree(edge, child)
    end
    private def update_caches
        # "cutting off" unused subtrees
        @tree.dfs_up do |_,n,_|
            is_used = (@is_selected[n] != false)
            n.each do |_,n2|
                is_used ||= @is_used[n2] # collecting from children
            end
            @is_used[n] = is_used
        end
    end
end

# ReferenceModifier and ReferenceConstrainer are CLASSES, and so must every includer of their Interface modules be.
# ReferenceCell holds them through those module types; a module whose includers are generic structs may not have its
# final size yet when the compiler folds instance_sizeof(ReferenceCell) (Reference#dup) - Crystal 1.22.1's defect,
# crystal-lang/crystal PR #17609 (cf. #13688). Typed early, the fold is short and every ReferenceCell#dup loses its tail (the constrainer's column).
# A module of class includers is a pointer at any typing order. The modules' `included` hook refuses a struct.
class ReferenceModifier(T,U)
    include Interface::ReferenceModifier(U)
    def initialize(@vt : VirtualTable(T,U), @field_lid : FieldLID)
    end
    def modify(rank : Int32, value : U)
        @vt.modify_reference(@field_lid, rank, value)
    end
end

class ReferenceConstrainer(T,U)
    include Interface::ReferenceConstrainer(U)
    def initialize(@vt : VirtualTable(T,U), @int_col : Int32)
    end
    def constrain(constraints : Hash(Int32,Int32)) : {Array(Int32), Int32}? # see Interface::ReferenceConstrainer
        @vt.constrain_reference(@int_col, constraints)
    end
end

# always 2D table, rows are records, cols are fields
# we assume that ReferenceCell(T) is (indirectly) part of T
# U separately specifies the ReferenceCell(T)
class VirtualTable(T, U) < Table::Lazy::Raw::Base(T)
    private struct MyTree(T,U) # used for grouping; bookkeeping for Configurator related data
        property configurator : Configurator(T,U)
        property tables = BidirHash(Int32, Tree).new # for mapping; necessary e.g. for #join
        property indices = BidirHash({Tree,FieldLID|PseudoFields}, Int32).new # => flat column
        property user_columns = Array(Int32).new # UserColumn => FlatInternalColumn
        property column_user_ids = BidirHash(Int32, Int32).new # stable user id (the #hyperplane_get_ids currency) => FlatInternalColumn
        def initialize(@configurator : Configurator(T,U))
        end
    end
    private struct MyGraph # used for grouping; bookkeeping for table related data (coarser than Tree above)
        property graph = DiGraph::Graph.new # only for used parts of the tree; needed to do topologic sorting for multiassignment
        property table_lids = WeakKeyMap(DiGraph::Node, TableLID?).new # incl. Nil (orphaned field might not have a referencing table anymore)
        property field_lids = WeakKeyMap(DiGraph::Edge, {FieldLID, FieldLID}).new # source and target FieldLID
        property reference_rank_maps = WeakKeyMap(DiGraph::Edge, Hash(Int32, Int32)).new # for constraining; source rank => target rank
    end
    private struct Multiassign(T) # used for grouping
        property count = 0
        property buffer = Hash(Int32, Array({Index,T})).new # row => [assignment1, assignment2, ...]
    end
    def initialize(@persistency : Persistency::Default, configurator : Configurator(T,U))
        @tree = MyTree(T,U).new(configurator)
        @graph = MyGraph.new
        @tree2graph = BidirHash(Tree, DiGraph::Node).new
        @multiassign = Multiassign(T).new
        @query = {table_lids: Array(TableLID).new, field_lids: Array(Array(FieldLID)).new, table_joins: Array({Int32,Int32}).new, where_not_nil_columns: Array(Int32).new}
        @table_raw = Array(Array(T)).new # the result of the DB query, including hidden fields
        @referencing = Hash(FieldLID, FieldLID).new # referencing=>referenced FieldLID
        @references = Hash(FieldLID, {BidirHash(RecordLID, Int32), Array(U)}?).new # (referenced) FieldLID => {record2rank, rank2value}
        @field2recordlidvalues = Hash(FieldLID,Array({RecordLID,T})).new # cache for non-reference clusters
        # built lazily, on the first data read
    end
    def size : Index
        update
        [@table_raw.size, @tree.user_columns.size]
    end
    def []?(index : Index) : T|Nil
        update
        Table::Lazy::Gate.note(index[1])
        row, col = index[0], @tree.user_columns[index[1]]
        row_arr = @table_raw[row]?
        if row_arr
            cell = row_arr[col]
            if cell.is_a?(ReferenceCell(U))
                cell.dup
            else
                cell
            end
        else
            nil
        end
    end
    def []=(index : Index, value : T) : Index
        within_own_context do
            if is_multiassign?
                # in parallel assign mode we just first just store all the assignments
                @multiassign.buffer[index[0]] ||= Array({Index,T}).new
                @multiassign.buffer[index[0]] << {index, value}
                index
            else
                update
                structure = @structure
                old_row = @table_raw[index[0]].dup
                raw_assignment(index, value) # no update inside, but patching
                fingerprint = fingerprint_patch_and_get(old_row, @table_raw[index[0]]) # continue patching, return fresh fingerprint
                update
                [row_after(index[0], structure, fingerprint).not_nil!, index[1]] # find fingerprint
            end
        end
    end
    def hyperplane_is_rank(norm_dimension : Int32, index : Index) : Bool # must be overridden by root tables
        update
        col = @tree.user_columns[index[1]]
        table, _ = @tree.indices.bwd(col)
        rank_column = @tree.indices[{table,PseudoFields::Rank}]
        (norm_dimension == 1) && (col == rank_column)
    end
    def hyperplane_get_rank(norm_dimension : Int32, index : Index) : Int32? # must be overridden by root tables
        if norm_dimension == 1 # columns are the norm vector
            update
            Table::Lazy::Gate.note(index[1])
            row, col = index[0], @tree.user_columns[index[1]]
            table, _ = @tree.indices.bwd(col)
            rank_column = @tree.indices[{table,PseudoFields::Rank}]
            row_arr = @table_raw[row]?
            if row_arr
                value = row_arr[rank_column]
                case value
                when Int64
                    value.to_i32
                when nil, NilRecordStruct # only user columns are NilRecord, RecordLID (and Rank, if hidden) columns stay nil
                    nil
                else
                    assert(false)
                end
            else
                nil
            end
        else
            nil
        end
    end
    def hyperplane_add(dimension : Int32, index=Index.new(size.size, -1), **args) : Index # append hyperplane globally (with nil values); need not necessarily show up in "self" table; must be overridden by root tables
        within_own_context do
            # `index` only selects _table_
            # will always be appended, independent of "index" (hence no move done here)
            update
            col = index[1]
            res = [-1,-1]
            case dimension
            when 0 # row, hence record; might set PseudoFields::ShowAll
                col = 0 if (col < 0) || (col >= @tree.user_columns.size) # default is first user column
                internal_col = @tree.user_columns[col]
                node = @tree.indices.bwd(internal_col)[0]
                table_lid = node.value.as(TableLID)
                is_showall = was_showall = @tree.configurator.is_selected?(node[PseudoFields::ShowAll])
                begin
                    @persistency.transaction do
                        if (candidates = args[:candidates]?) && (clusters = args[:clusters]?)
                            # special case, we try to make a record on a lower level, _indirectly_ creating a higher level entry in VT
                            ri = make_sibling(index, clusters, candidates) # this is more complex...
                            is_showall = @tree.configurator.is_selected?(node[PseudoFields::ShowAll])
                        else # "normal" #hyperplane_add
                            record_lid_new = @persistency.add_record(table_lid)
                            is_showall = true if show_all_for_new_record(node)
                            # now construct a new index (to return)
                            update
                            record_lid_column = @tree.indices[{node, PseudoFields::RecordLID}]
                            new_rows = @table_raw.map_with_index {|row,ri| {row[record_lid_column], ri}}.select {|record_lid,ri| record_lid==record_lid_new}
                            assert(new_rows.size >= 1) # TODO(vtable): verify whether new_rows.size is always exactly 1
                            ri = new_rows[0][1]
                        end
                        if clusters = args[:clusters]? # column => value
                            if !clusters.empty?
                                multiassign_begin
                                clusters.each do |col,value|
                                    self[[ri,col]] = value
                                end
                                index2 = multiassign_end.not_nil!
                                ri = index2[0]
                            end
                        end
                        res = [ri,col] # default result (the new index)
                        if is_showall && !was_showall # in this case we try to reduce again
                            # the better match, if it shows without; else we stick with the default index
                            reduce_show_all(node, fingerprint_patch_and_get(@table_raw[ri])).try { |better| res = [better, col] }
                        end
                    end
                rescue ex
                    if is_showall && !was_showall # in case of exception we revert again (both in case for #make_sibling and the non-referencecell)
                        @tree.configurator.toggle_select(node[PseudoFields::ShowAll])
                    end
                    raise(ex)
                end
            when 1 # col, hence field
                if (col < 0) || (col >= @tree.user_columns.size)
                    node = @tree.configurator.tree # we default to the first table here
                    internal_col = nil
                else
                    internal_col = @tree.user_columns[col]
                    node = @tree.indices.bwd(internal_col)[0]
                end
                    # Storage keeps the TRUTH: an un-named field stores "" (the AddField dialog
                    # submits ""). The "(unnamed)" placeholder is applied at READ time by
                    # Persistency#display_name — one owner for every display surface, and rename/
                    # table-create can't leak a differently-rendered blank.
                    name = args[:name]? || ""
                refers_to_field_lid = args[:refers_to_field_lid]? || nil
                # finally, mark in Configurator
                field_lid = @tree.configurator.add_field(node, name, refers_to_field_lid)
                # now construct a new index (to return)
                update
                ci = @tree.indices[{node,field_lid}] # internal column
                user_ci = @tree.user_columns.map_with_index {|el,i| {el,i}}.select {|el,i| el==ci}
                assert(user_ci.size == 1)
                res = [index[0],user_ci[0][1]] # we return the user column index
            else
                assert(false)
            end
            res
        end
    end
    def hyperplane_remove(dimension : Int32, index : Index, **args)
        within_own_context do
            # `index` only selects table and either record or field
            update
            internal_col = @tree.user_columns[index[1]]
            case dimension
            when 0 # row, hence record
                row = index[0]
                node = @tree.indices.bwd(internal_col)[0]
                table_lid = node.value.as(TableLID)
                record_lid_col = @tree.indices[{node, PseudoFields::RecordLID}]
                record_lid = @table_raw[row][record_lid_col].as(RecordLID)
                if args[:transform_to_names]? # special side effect requested?
                    node.each do |field_lid,child|
                        if field_lid.is_a?(FieldLID) && @tree.configurator.is_selected?(child)
                            col = @tree.indices[{node, field_lid}]
                            name = @table_raw[row][col]
                            if !name.is_a?(ReferenceCell(U))
                                @persistency.set_value(MetaFieldLIDs::Names, field_lid, name.to_s)
                            end
                        end
                    end
                end
                @persistency.remove_record(table_lid, record_lid)
            when 1 # col, hence field
                node, field_lid = @tree.indices.bwd(internal_col)
                table_lid = node.value.as(TableLID)
                if field_lid.is_a?(FieldLID)
                    @persistency.remove_field(table_lid, field_lid)
                else
                    raise ConditionsNotMet.new("Cannot remove pseudo fields")
                end
            else
                assert(false)
            end
        end
    end
    def hyperplane_move(dimension : Int32, index_from : Index, index_to : Index) : Index
        assert(false)
    end
    def hyperplane_get_name(dimension : Int32, index : Index) : T
        assert(dimension == 1)
        update
        col = @tree.user_columns[index[1]]
        tree, field_lid = @tree.indices.bwd(col)
        @tree.configurator.get_fqn(tree[field_lid])
    end
    # The path to the record a column's value lives on, as the configurator names it: "Home ► Cities" for
    # "Home ► Cities:Country", the Shape's table ("People") for its own fields - what a filter names a missing one by
    def record_path(column : Int32) : String
        update
        @tree.configurator.get_fqn(@tree.indices.bwd(@tree.user_columns[column])[0])
    end
    def hyperplane_get_id(dimension : Int32, index : Index) : Int32?
        assert(dimension == 1)
        update
        @tree.column_user_ids.bwd(@tree.user_columns[index[1]]) # the STABLE user id — the #hyperplane_get_ids currency (path-keyed, survives tree rebuilds), NOT the positional flat column
    end
    # Structural identity of a stable user column id (as returned by #hyperplane_get_id and
    # #hyperplane_get_ids, and as persisted in the fieldlist's Column values): the FieldLID
    # the column renders, or its pseudo field (Rank, ...).
    # Deliberately scoped to the FIELD part: in a multi-table VT the same FieldLID can occur
    # via different reference paths (distinct tree nodes), so a caller needing path identity
    # needs the {node, field} pair — this resolver serves per-field consumers (e.g. the diff).
    def column_identity(col_id : Int32) : FieldLID | PseudoFields
        update
        @tree.indices.bwd(@tree.column_user_ids[col_id])[1]
    end
    # The configurator node a stable user column id renders - the {table, field} pair
    # column_identity deliberately drops, as the tree node that holds it; nil for an id this VT no
    # longer shows. GUI::Ids.path_key turns it into the column's logical key.
    def column_node?(col_id : Int32) : Tree?
        update
        flat = @tree.column_user_ids[col_id]? || return nil
        table, field = @tree.indices.bwd(flat)
        table[field]?
    end
    # The stable user column id of the table's own Rank (the Shape's table's, not a referenced table's); nil while it
    # is unticked
    def rank_id : Int32?
        update
        @tree.column_user_ids.bwd?(@tree.indices[{@tree.configurator.tree, PseudoFields::Rank}])
    end
    def hyperplane_get_default(dimension : Int32, index : Index) : T|Nil
        assert(dimension == 1) # only columns have types
        update
        Table::Lazy::Gate.note(index[1])
        col = @tree.user_columns[index[1]]
        _, field_lid = @tree.indices.bwd(col)
        if @referencing[field_lid]? # are we a reference?
            create_reference(col, nil)
        else
            nil
        end
    end
    def hyperplane_get_ids(norm_dimension : Int32)
        assert(norm_dimension == 0)
        update
        user_ids = @tree.configurator.user_ids
        assert(@tree.user_columns.size == user_ids.size)
        user_ids
    end
    protected def map_cell(index : Index) : {Table::Lazy::Raw::Base(T),Index}
        assert(false)
    end
    protected def map_hyperplane(dimension : Int32, index : Index) : {Table::Lazy::Raw::Base(T),Int32,Index}|Nil
        nil # root table has to return nil
    end
    # THE ROOT'S TOKENS. `version` moves whenever anything the table serves may have changed (it re-derived, or a
    # value write was patched into its rows), `structure_version` whenever its frame may have (its rows, columns and
    # what they mean: a re-derive). Reading either syncs (#sync) - patches, decides, never re-derives: a stale table
    # re-derives on its next DATA read, once, under the tokens already minted. While a multiassign is open both are
    # held: writes go to persistency DURING one (a hyperplane_remove through a pivot), so the store runs ahead of what
    # is served - held here at the root, which owns is_multiassign?, and every table above inherits it.
    def version : Int32
        sync
        @content
    end

    def structure_version : Int32
        sync
        @structure
    end

    # The user columns whose values may have changed since `seen` - nil unless the frame held since then and every
    # patch since is still recorded (the record keeps Persistency.log_limit of them).
    def changed_columns_since(seen : {Int32, Int32}) : Set(Int32)?
        sync
        return nil unless seen[1] == @structure && seen[0] >= @floor
        moved = Set(Int32).new
        @patches.reverse_each do |token, columns|
            break if token <= seen[0]
            moved.concat(columns)
        end
        moved
    end

    @content = 0 # both minted by the first sync (it finds the table stale)
    @structure = 0
    @stale = true # a re-derive decided: the next data read runs it
    # The store's, the context's and the Configurator's versions the table last synced to (none yet: below any)
    @seen : {Int32, Int32, Int32} = {-1, -1, -1}
    # The fields the last re-derive read, each in its role (Memory#capture_reads)
    @reads = Hash(FieldLID, Persistency::Role).new
    # Each patch since the re-derive: its content token and the user columns it wrote; the oldest dropped past
    # Persistency.log_limit, raising @floor (the oldest content token the record still covers) to its token
    @patches = Deque({Int32, Set(Int32)}).new
    @floor : Int32 = 0
    # Found on the first patch after a re-derive, dropped at the next: per field, where its cells lie - {column, its
    # node's record column, its user column (nil when not shown)}; per record column, the rows sorted by the record
    # they hold (one Int32 a row); the commits this table's context sees
    @places : Hash(FieldLID, Array({Int32, Int32, Int32?}))? = nil
    @rows_by_record : Hash(Int32, Array(Int32))? = nil
    @visible : Set(CommitLID)? = nil

    # Catches up with the store, one log entry at a time, in this order: a write on a commit this context does not
    # see changes nothing it reads; a reference field of the graph (orphaned included - its column is reworked) and a
    # field read as STRUCTURE make the table stale; a field read as a VALUE is patched into every row holding its
    # record; a field it did not read changes nothing. A move of the context or the Configurator, or a store that
    # cannot say (a metadata write, the log's bound), makes it stale. Steady state: three compares.
    @[AlwaysInline]
    private def sync : Nil
        now = {@persistency.version, @tree.configurator.context.version, @tree.configurator.version}
        catch_up(now) unless now == @seen || is_multiassign? # the steady state, kept small enough to inline
    end

    private def catch_up(now : {Int32, Int32, Int32}) : Nil
        seen, @seen = @seen, now
        return go_stale if @stale # a decided re-derive reads everything anew: a further move only moves its tokens
        writes = @persistency.value_writes_since(seen[0]) if seen[1] == now[1] && seen[2] == now[2]
        return go_stale unless writes
        moved = nil
        writes.each do |write|
            next unless visible?(write.commit)
            role = @referencing.has_key?(write.field) ? Persistency::Role::Structure : @reads[write.field]?
            next unless role
            return go_stale if role.structure?
            patch(write.field, write.record, moved ||= Set(Int32).new)
        end
        patched(moved) if moved
    end

    # A re-derive decided: both tokens move now, the rows follow on the next data read
    private def go_stale : Nil
        @stale = true
        @structure = Table::Lazy::Token.mint
        @floor = @content = Table::Lazy::Token.mint
        @patches.clear
        @places = @rows_by_record = @visible = nil
        @field2recordlidvalues.clear
    end

    # A sync's patches done: the content moved (a value it serves - a cell of a row, or one its constraint-values
    # cache holds for a record no row shows), recorded with the user columns written
    private def patched(columns : Set(Int32)) : Nil
        @content = Table::Lazy::Token.mint
        @patches << {@content, columns}
        while @patches.size > Persistency.log_limit
            @floor = @patches.shift[0]
        end
        @field2recordlidvalues.clear
    end

    # The stored value of one cell, into every row that holds its record (the twin rows of a joined record too). Its
    # user column moved even where no row holds the record: the constraint-values cache held its values, and a pivot
    # constrained by them must be told (its candidate lists rest on them).
    private def patch(field : FieldLID, record : RecordLID, moved : Set(Int32)) : Nil
        places = (@places ||= field_places)[field]? || return
        value = within_own_context { @persistency.stored_value(field, record) }.as(T)
        places.each do |col, record_col, user|
            rows = rows_by_record(record_col)
            first = rows.bsearch_index { |row| @table_raw[row][record_col].as(RecordLID) >= record } || rows.size
            (first...rows.size).each do |i|
                row = rows[i]
                break unless @table_raw[row][record_col] == record
                @table_raw[row][col] = value
            end
            moved << user if user
        end
    end

    private def field_places : Hash(FieldLID, Array({Int32, Int32, Int32?}))
        user_of = @tree.user_columns.each_with_index.to_h
        places = Hash(FieldLID, Array({Int32, Int32, Int32?})).new
        @tree.indices.fwd.each do |(node, field), col|
            next unless field.is_a?(FieldLID)
            (places[field] ||= [] of {Int32, Int32, Int32?}) << {col, @tree.indices[{node, PseudoFields::RecordLID}], user_of[col]?}
        end
        places
    end

    # The rows holding a record in `record_col`, sorted by the record: allocated at exact capacity, sorted in place
    private def rows_by_record(record_col : Int32) : Array(Int32)
        (@rows_by_record ||= Hash(Int32, Array(Int32)).new)[record_col] ||= begin
            rows = Array(Int32).new(@table_raw.count(&.[record_col].is_a?(RecordLID)))
            @table_raw.each_with_index { |row, i| rows << i if row[record_col].is_a?(RecordLID) }
            rows.unstable_sort! { |a, b| @table_raw[a][record_col].as(RecordLID) <=> @table_raw[b][record_col].as(RecordLID) }
        end
    end

    private def visible?(commit : CommitLID) : Bool
        (@visible ||= within_own_context { @persistency.net_path.to_set }).includes?(commit)
    end

    # The row a write's fingerprint names once the table caught up: where it was while the frame held (a value write
    # moves no row), else the row the fingerprint matches
    private def row_after(row : Int32, structure : Int32, fingerprint : Array(RecordLID|NilRecordStruct|Nil)) : Int32?
        @structure == structure ? row : fingerprint_match(fingerprint)
    end
    # Every read and write of this table goes through the context it is bound to - its Configurator's - not the one
    # on top of the stack: the rebuild and each entry that reaches the persistency. Its sync names
    # the same context, so what it reads and what it keys on cannot drift apart.
    private def within_own_context(&)
        @persistency.with_context(@tree.configurator.context) { yield }
    end
    # called from next layer table
    # be aware: multiassignment only resolves column conflicts in single rows, not conflicts between rows!
    # i.e. multiple rank assignments to different rows are not recommended
    protected def multiassign_begin # typically passed on to parent; root keeps track of multiassign_begin
        if !is_multiassign? # sort of flushing the cache (and the tokens it holds from here)
            update
            @tree.configurator.multiassign_begin
        end
        @multiassign.count += 1
    end
    # called from next layer table
    protected def multiassign_end : Index?
        within_own_context do
            @multiassign.count -= 1
            res = nil
            if !is_multiassign?
                @tree.configurator.multiassign_end
                all_assignments = Array({Index,T}).new
                # reordering, checking and flushing @multiassign.buffer
                begin
                    @multiassign.buffer.each do |tried_row, assignments| # row by row
                        # bring assignments in proper (topological) order
                        sorted_nodes = DiGraph::Algorithms::TopSort.new(@graph.graph).do.map {|el| {@tree2graph.bwd?(el[:node]), [] of {Index, T}}}.to_h
                        assignments.each do |index,value| # all assignments in current row
                            row, col = index[0], @tree.user_columns[index[1]]
                            table, _ = @tree.indices.bwd(col)
                            sorted_nodes[table] << {index, value}
                        end
                        # check assignments in topological order
                        # TODO(vtable): extra checking needed here because Persistency isn't ACID yet
                        # BTW: this is all necessary, despite #fingerprint_* below! example: #hyperplane_move changes NilRecord to a defined record, along with dependent assigment
                        # The row is patched in place to try the assignments out, and put back whether they pass or not:
                        # the real assignments follow below, and a refusal must leave the table showing what is stored.
                        row_old = @table_raw[tried_row].dup
                        begin
                            patch_checker = Hash(Int32,T).new
                            sorted_nodes.each_value do |node_assignments|
                                node_assignments.each do |index, value|
                                    all_assignments << {index, value}
                                    row, col = index[0], @tree.user_columns[index[1]]
                                    if @table_raw[row][col].is_a?(NilRecord)
                                        raise ConditionsNotMet.new("Cannot store a value in a record that does not exist (it is reached through a reference)")
                                    end
                                    if value.is_a?(NilRecord)
                                        raise ConditionsNotMet.new("Cannot indirectly unreference a record")
                                    end
                                    raw_assignment(index, value, true) # dryrun (mostly to catch non-Int64 assignments to Ranks)
                                    row_old2 = @table_raw[row].dup
                                    @table_raw[row][col] = value
                                    fingerprint_patch_and_get(row_old2, @table_raw[row], patch_checker) # we just want to patch here (and check for incompatibilities)
                                end
                            end
                        ensure
                            @table_raw[tried_row] = row_old
                        end
                    end
                    # now we can execute all assignments: the table raises nothing more - the store still may (a read-only
                    # window refuses the first write), and each assignment patches the table only once stored
                    structure = @structure
                    all_assignments.each_with_index do |index_value, i|
                        index, value = index_value
                        row_old = @table_raw[index[0]].dup
                        raw_assignment(index, value)
                        fingerprint = fingerprint_patch_and_get(row_old, @table_raw[index[0]])
                        if i == all_assignments.size-1
                            update
                            row_id = row_after(index[0], structure, fingerprint)
                            if row_id.nil?
                                # can e.g. get nil if user sets a reference to "(no reference)" and table is not "(Show all)"
                                col = index[1]
                                internal_col = @tree.user_columns[col]
                                node = @tree.indices.bwd(internal_col)[0]
                                if !@tree.configurator.is_selected?(node[PseudoFields::ShowAll])
                                    @tree.configurator.toggle_select(node[PseudoFields::ShowAll])
                                    update
                                end
                                row_id = fingerprint_match(fingerprint).not_nil! # with "(Show all)" it has to show up now
                            end
                            res = [row_id, index[1]]
                        end
                    end
                ensure
                    @multiassign.buffer.clear # finally flush
                end
                res
            end
        end
    end
    # called from next layer table
    protected def is_multiassign? : Bool # if locked, #update should not be called (for all non-root tables)
        @multiassign.count > 0
    end
    # called from ReferenceModifier
    protected def modify_reference(field_lid : FieldLID, rank : Int32, value : U)
        within_own_context do
            record_lid = @references[field_lid].not_nil![0].bwd(rank)
            @persistency.set_value(field_lid, record_lid, value.as(Persistency::Cell))
        end
    end
    # called from ReferenceConstrainer
    protected def constrain_reference(int_col : Int32, constraints : Hash(Int32,Int32)) : {Array(Int32), Int32}?
        within_own_context do
            # `int_col` is the (already) internal column index of the reference to be constrained
            # `constraints` maps user column indices to ranks
            # if column is a RC, we constrain the referenced table; otherwise the original one (there is no referenced anyhow :))
            # first, convert to @graph based constraints (and already Sets)
            on_graph = constrain_translate_constraints(constraints)
            # second, do constraint propagation
            on_graph = constrain_all(on_graph)
            # third, navigate to needed node
            node, field_lid = @tree.indices.bwd(int_col)
            referenced_field_lid = @referencing[field_lid.as(FieldLID)]
            node = @tree2graph[node].out_edges.select {|e| @graph.field_lids[e] == {field_lid.as(FieldLID), referenced_field_lid}} [0].target # need to operate on @graph (more leaves)
            # finally, calculate fulfilling ranks
            # no entry (shorthand for all ranks): no constraint reaches this column - nil, the cell's unconstrained order
            if ranks = on_graph[node]?
                breaking_ranks = (0...@references[referenced_field_lid].not_nil![1].size).to_set - ranks
                {ranks.to_a + breaking_ranks.to_a, ranks.size}
            end
        end
    end
    private def constrain_translate_constraints(constraints : Hash(Int32,Int32)) : Hash(DiGraph::Node,Array(Set(Int32)))
        constraints.to_a.map do |col,rank|
            node, field_lid = @tree.indices.bwd(@tree.user_columns[col]) # rooted tree node, referencing field_lid
            node = @tree2graph[node] # convert tree node into graph node
            if referenced_field_lid = @referencing[field_lid]?
                edge = node.out_edges.select {|e| @graph.field_lids[e] == {field_lid.as(FieldLID), referenced_field_lid}} [0]
                {edge.target, [Set{rank}]} # now referenced graph node
            elsif field_lid == PseudoFields::Rank
                {node, [Set{rank}]}
            else
                field_lid = field_lid.as(FieldLID)
                recordlidvalues = (@field2recordlidvalues[field_lid] ||= @persistency.get_field(field_lid, false).map{|k,v| {k,v.as(T)}})
                value = recordlidvalues[rank-1][1] # rank starts with 1 (0==noref, in case of RC)
                set = recordlidvalues.map_with_index {|kv,i| {kv[1]==value,i} }.select {|match,i| match}.map {|el| el[1]+1}.to_set
                {node, [set]}
            end
        end.to_h
    end
    private def constrain_all(constraints : Hash(DiGraph::Node,Array(Set(Int32)))) : Hash(DiGraph::Node,Set(Int32))
        res = constraints.map {|node,sets| {node, constrain_fusion(sets)}}.to_h
        # propagates constraints to all edge.source nodes (i.e. not to outside leaves): each node after every node it
        # references (the DFS's post-order, each node once), fused over ALL its out-edges - a table referenced from two
        # places constrains both; a node with no entry is unconstrained
        DiGraph::Algorithms::DFS.new(@graph.graph, false, true, false).do.each do |el|
            node = el[:node]
            sets = node.out_edges.compact_map {|e| res[e.target]?.try {|target_ranks| constrain_backward(e, target_ranks)}}
            sets << res[node] if res.has_key?(node)
            res[node] = constrain_fusion(sets) unless sets.empty?
        end
        res
    end
    # The ranks of `edge`'s source whose reference along it points to one of `target_ranks` - the backward step of
    # constraint propagation; nil for an orphaned edge (no rank mapping)
    private def constrain_backward(edge : DiGraph::Edge, target_ranks : Set(Int32)) : Set(Int32)?
        rank_mapping = @graph.reference_rank_maps[edge]? || return nil
        rank_mapping.select {|_, target| target_ranks.includes?(target)}.keys.to_set
    end
    private def constrain_fusion(ranks : Array(Set(Int32))) : Set(Int32)
        ranks.reduce do |s1, s2|
            s1 & s2
        end
    end
    # Instrumentation: how many times the table was re-derived from persistency (O(rows)); a version read must not.
    class_property rebuild_count : Int64 = 0_i64
    # The same, for this table alone - a spec's probe that a neighbour's re-derive cannot pollute.
    getter builds = 0

    # The main update handler: the sync (no context switched - every cell read runs it), and a decided re-derive. Only
    # the re-derive reads the store in bulk, in its own context, its reads captured.
    private def update
        sync
        return unless @stale && !is_multiassign?
        @reads = @persistency.capture_reads { rebuild }
        @stale = false
    end

    private def rebuild : Nil
        within_own_context do
            VirtualTable.rebuild_count += 1
            @builds += 1
            old_user_ids = @tree.configurator.user_ids.to_a

            @tree = typeof(@tree).new(@tree.configurator)
            @graph = typeof(@graph).new
            @tree2graph = typeof(@tree2graph).new
            @query = {table_lids: Array(TableLID).new, field_lids: Array(Array(FieldLID)).new, table_joins: Array({Int32,Int32}).new, where_not_nil_columns: Array(Int32).new}
            @tree.configurator.user_id_mgr.age
            @tree.configurator.user_ids.clear
            @field2recordlidvalues.clear
            # now we start to build the table
            update_push(@tree.configurator.tree) # pushing the root table and then...
            update_recurse(@tree.configurator.tree) # ... starting the recursion (pushing and joining all relevant tables)
            # drop empty subtables on request
            # (the logic is documented 4.7.2023 in booklet; see also spec/virtualtable_spec.cr)
            # (slightly extended, since tables with only ShowAll have got separate meaning and are excluded here)
            proper_table_nodes = @tree.tables.fwd.values.select do |tree|
                select_count = tree.map {|_,child| @tree.configurator.is_selected?(child) ? 1 : 0}.sum
                select_count -= 1 if @tree.configurator.is_selected?(tree[PseudoFields::ShowAll])
                select_count > 0
            end
            showall_table_nodes = proper_table_nodes.select {|tree| @tree.configurator.is_selected?(tree[PseudoFields::ShowAll])}
            if showall_table_nodes.size == 0
                record_lid_cols = proper_table_nodes.map {|tree| @tree.indices[{tree, PseudoFields::RecordLID}]}
                where_not_nil_anding = true
            else
                record_lid_cols = showall_table_nodes.map {|tree| @tree.indices[{tree, PseudoFields::RecordLID}]}
                where_not_nil_anding = false
            end
            @query[:where_not_nil_columns].replace(record_lid_cols)

            # finally, launch the complex query
            @table_raw = @persistency.complex_query(@query, where_not_nil_anding).map(&.map(&.as(T)))

            update_references
            update_rework_table

            # Stabilize user_ids/user_columns order: preserve the old insertion
            # order so that fieldlist column mapping stays stable after configurator
            # field moves. New fields are appended; removed fields are dropped.
            if !old_user_ids.empty? && @tree.user_columns.size > 0
                new_id_to_col = @tree.configurator.user_ids.to_a.zip(@tree.user_columns).to_h
                @tree.configurator.user_ids.clear
                @tree.user_columns.clear
                old_user_ids.each do |id|
                    if col = new_id_to_col.delete(id)
                        @tree.configurator.user_ids.add(id)
                        @tree.user_columns << col
                    end
                end
                new_id_to_col.each do |id, col|
                    @tree.configurator.user_ids.add(id)
                    @tree.user_columns << col
                end
            end
        end
    end
    private def update_recurse(node table1 : Tree, path = Array(FieldLID|TableLID|PseudoFields).new)
        if @tree.configurator.is_used?(table1)
            table1.each do |field1,node_field1| # all field nodes
                node_field1.each do |field2,table2| # all table nodes, so table node.value is expanded to table n2.value
                    if @tree.configurator.is_used?(table2)
                        # Each hop extends ITS PARENT's path only: a sibling hop's segments never enter it,
                        # so a column's user id does not depend on which sibling references are in use.
                        hop = path + [field1,field2]
                        update_push(table2, hop)

                        # make proper edge in table graph
                        graph_nodes = {table2, table1}.map {|el| @tree2graph[el]}
                        graph_fields = {field2.as(FieldLID), field1.as(FieldLID)}
                        if @tree.configurator.is_incoming[table2]
                            graph_nodes = graph_nodes.reverse
                            graph_fields = graph_fields.reverse
                        end
                        e = @graph.graph.add_edge(*graph_nodes)
                        @graph.field_lids[e] = graph_fields

                        update_join(table1, table2)
                        update_recurse(table2, hop) # the real recursion
                    end
                end
            end
        end
    end
    private def update_push(table : Tree, path = Array(FieldLID|TableLID|PseudoFields).new)
        @query[:table_lids] << table.value.as(TableLID)
        @query[:field_lids] << Array(FieldLID).new
        n = @graph.graph.add_node
        @graph.table_lids[n] = table.value.as(TableLID)
        @tree2graph[table] = n
        @tree.tables[@tree.tables.size] = table
        # populate @tree.indices, first one is always record_lid
        @tree.indices[{table,PseudoFields::RecordLID}] = @tree.indices.size
        @tree.indices[{table,PseudoFields::Rank}] = @tree.indices.size
        if @tree.configurator.is_incoming[table]? != false # root tree doesn't have this set
            extra_field = nil # need to go in here in case of "nil" and also "is_incoming"
        else
            extra_field = table.edge_to_parent.not_nil! # we need an auto-select for proper incoming fields
        end
        table.each do |_,n|
            f = n.value
            if f != PseudoFields::ShowAll # treated elsewhere
                if @tree.configurator.is_selected?(n) || @tree.configurator.is_used?(n) || (f == extra_field)
                    case f
                    when PseudoFields::Rank
                        user_column = @tree.indices[{table,PseudoFields::Rank}]
                        # no join, since rank is already part of lhs above
                        # likewise no @tree.indices_*
                    when PseudoFields
                        assert(false) # we already caught that outside
                    else
                        @query[:field_lids][-1] << f.as(FieldLID)
                        user_column = @tree.indices.size
                        @tree.indices[{table,f}] = user_column
                    end
                    if @tree.configurator.is_selected?(n) # user requested field
                        user_id = @tree.configurator.user_id_mgr.get_id(path + [f])
                        @tree.configurator.user_ids.add(user_id) # we populate in Configurator in the order of VT
                        @tree.user_columns << user_column # those columns need IDs; we need to pass the "path" as an arg Array
                        @tree.column_user_ids[user_id] = user_column # queryable form of the pairwise user_ids/user_columns order
                    end
                end
            end
        end
        # now we have the full table in this form: %w(record_lid rank value1 value2 ...)
    end
    private def update_join(table1 : Tree, table2 : Tree)
        is_downward = @tree.configurator.is_incoming[table2]
        # be aware: table2 is not yet joined, hence its indices start counting at 0
        if is_downward
            field_lid = table2.parent.not_nil!.value # of table1
            table1_joinfield = @tree.indices[{table1, field_lid}] # index of field_lid in table1
            table2_joinfield = 0 # position of record_lid in table2
        else
            field_lid = table2.edge_to_parent.not_nil! # of table2
            table1_joinfield = @tree.indices[{table1, PseudoFields::RecordLID}] # index of record_lid in table1
            table2_joinfield = @tree.indices[{table2, field_lid}] - @tree.indices[{table2, PseudoFields::RecordLID}] # index of field_lid of table2
        end
        # we always need to do a full join first (and later drop empty subtables)
        @query[:table_joins] << {table1_joinfield, table2_joinfield}
    end
    private def update_references
        # first, we need to extend @graph.graph for all "leaf" referenced nodes (but _incl. indirect_ references)
        @graph.graph.nodes.each do |node| # #each on Set runs on an iterator, _not_ incl. new elements
            # first, we collect all outgoing fields
            table_lid = @tree2graph.bwd(node).value.as(TableLID)
            edges = Set({FieldLID,FieldLID}).new
            @persistency.get_field_lids(table_lid).each do |field_lid|
                if referenced_field_lid = @persistency.get_outward_reference(field_lid)
                    edges.add({field_lid, referenced_field_lid})
                end
            end
            # now we align with @graph
            node.out_edges.each do |e|
                edges.delete(@graph.field_lids[e])
            end
            edges.each do |edge|
                node2 = @graph.graph.add_node
                @graph.table_lids[node2] = @persistency.get_table_lid(edge[1])
                edge2 = @graph.graph.add_edge(node, node2)
                @graph.field_lids[edge2] = edge
            end
        end
        # TODO(vtable): factor out / simplify the edge-set construction above and below
        edges = Set({FieldLID,FieldLID}).new
        # if we have a reference in the graph, we have at least one edge now
        @graph.graph.edges.each.each do |edge| # #each.each on Set runs on an iterator, _incl._ new elements
            node = edge.target
            if !@tree2graph.bwd?(node) # an edge not part of Configurator?
                field_lid = @graph.field_lids[edge][1]
                if referenced_field_lid = @persistency.get_outward_reference(field_lid)
                    edge = {field_lid, referenced_field_lid}
                    if edges.add?(edge)
                        node2 = @graph.graph.add_node # be aware: these new nodes are processed in the outer loop as well!
                        @graph.table_lids[node2] = @persistency.get_table_lid(edge[1])
                        edge2 = @graph.graph.add_edge(node, node2)
                        @graph.field_lids[edge2] = edge
                    end
                end
            end
        end

        # second, we can populate data associated to @graph according to its edges
        @references = Hash(FieldLID, {BidirHash(RecordLID, Int32), Array(U)}?).new
        @referencing = Hash(FieldLID, FieldLID).new
        @graph.graph.edges.each do |edge|
            field_lids = @graph.field_lids[edge] # mark as reference
            @referencing[field_lids[0]] = field_lids[1]

            # first, we calculate @referencing and @references
            if @persistency.get_table_lid(field_lids[1]).nil?
                @references[field_lids[1]] = nil # mark as invalid (reference)
            else
                res = @persistency.get_field(field_lids[1], false) # %w(record_lid value), all reference tags
                record2rank = BidirHash(RecordLID,Int32).new
                rank2value = Array(U).new
                rank2value << Constant::NoReference # rank 0
                res.each do |row|
                    record_lid, value = row[0].as(Int64), row[1].as(U)
                    record2rank[record_lid] = rank2value.size
                    rank2value << value
                end
                @references[field_lids[1]] = {record2rank, rank2value}
            end

            # second, we calculate @graph.reference_rank_maps
            table_lids = field_lids.map {|f| @persistency.get_table_lid(f)}.to_a
            if !table_lids.includes?(nil)
                table_lids = table_lids.map(&.not_nil!)
                query = {table_lids: table_lids, field_lids: [[field_lids[0]], [] of FieldLID], table_joins: [{2,0}], where_not_nil_columns: [1,4]}
                res = @persistency.complex_query(query, true) # the full result (5 columns), but...
                res = res.transpose.select_with_index {|_,ci| (ci==1)||(ci==4)}.transpose # ... we only need rank pairs from source and target table
                res = res.map(&.map {|el| el.as(Int64).to_i32})
                @graph.reference_rank_maps[edge] = res.to_h
            end
        end
    end
    private def update_rework_table
        # we do this for faster querying by #[]?; updates on all columns
        @tree.indices.size.times do |col| # TODO(vtable): revisit — this was breaking tests
            tree, field_lid = @tree.indices.bwd(col)
            record_lid_col = @tree.indices[{tree, PseudoFields::RecordLID}]
            is_reference = !@referencing[field_lid]?.nil?
            # Hoisted out of the row loop: every term create_reference derives from `col` alone is
            # column-invariant, and recomputing it per row meant three WeakKeyMap probes (three GC
            # disappearing-link registrations) per reference cell of the entire table.
            ref_ctx = is_reference ? reference_column_context(col) : nil
            @table_raw.each_index do |row|
                record_lid = @table_raw[row][record_lid_col]
                if record_lid.nil? || record_lid==NilRecord # is the record_lid nil?
                    @table_raw[row][col] = NilRecord
                elsif is_reference # are we a reference?
                    record_lid_ref = @table_raw[row][col].as(FieldLID|Nil) # we replace the record_lid with...
                    if ctx = ref_ctx
                        @table_raw[row][col] = reference_from_context(ctx, record_lid_ref) # ... the proper ReferenceCell
                    else
                        @table_raw[row][col] = NilRecord # fully orphaned reference
                    end
                end
            end
        end
    end
    # Everything a ReferenceCell needs that depends on the COLUMN alone. Split out so it can be
    # resolved once per column instead of once per row. `showall` is why the split exists: each
    # is_expanded?/is_selected? is a WeakKeyMap probe, and EVERY probe allocates a Key wrapping a
    # WeakRef — i.e. registers a GC disappearing link, which the collector must then process on every
    # subsequent mark. #update_rework_table rebuilds every reference cell of the WHOLE table on every
    # VirtualTable#update, so doing this per ROW cost three such registrations per cell.
    # Returns nil for a fully orphaned reference; callers turn that into NilRecord.
    private def reference_column_context(col : Int32)
        node, field = @tree.indices.bwd(col)
        referenced_field_lid = @referencing[field.as(FieldLID)]
        entry = @references[referenced_field_lid]
        return nil if entry.nil?
        record2rank, rank2value = entry
        # showall is true if the referencing field points to a table that has ShowAll set (double meaning of ShowAll)
        showall = @tree.configurator.is_expanded?(node[field]) &&
            @tree.configurator.is_expanded?(node[field][referenced_field_lid]) &&
            (@tree.configurator.is_selected?(node[field][referenced_field_lid][PseudoFields::ShowAll]) != false)
        # Both hold only the table and the column and are never mutated, so the column's rows share one instance of each —
        # identical to constructing one per row, minus the construction.
        {record2rank, rank2value, showall,
         ReferenceModifier(T,U).new(self, referenced_field_lid.as(FieldLID)),
         ReferenceConstrainer(T,U).new(self, col)}
    end

    # The per-ROW remainder: only the rank depends on which record the cell holds.
    private def reference_from_context(ctx, record_lid_ref : FieldLID?) : ReferenceCell(U)
        record2rank, rank2value, showall, modifier, constrainer = ctx
        if record_lid_ref.nil?
            rank = nil
        else
            rank = record2rank[record_lid_ref]? # #[]? because we could have a (locally) orphaned reference
        end
        rank = 0 if rank.nil? # ReferenceCell's rank==0 stands for "(no reference)"
        ReferenceCell(U).new(rank, showall, rank2value, modifier, constrainer)
    end

    private def create_reference(col : Int32, record_lid_ref : FieldLID?) : ReferenceCell(U)|NilRecordStruct
        ctx = reference_column_context(col)
        return NilRecord if ctx.nil? # we return NilRecord in case of a fully orphaned reference!
        reference_from_context(ctx, record_lid_ref)
    end
    private def raw_assignment(index : Index, value : T, dryrun = false) : Nil
        row, col = index[0], @tree.user_columns[index[1]]
        table, field_lid = @tree.indices.bwd(col)
        cell = @table_raw[row][col]
        assert(!cell.is_a?(NilRecord)) # we can assign to cells iff they are not NilRecords
        table_lid = table.value.as(TableLID)
        if field_lid == PseudoFields::Rank
            raise ConditionsNotMet.new("ranks can only be assigned to integer values") if !value.is_a?(Int64)
            rank = cell.as(Int64).to_i32
            if !dryrun
                new_rank = @persistency.move_record_by_rank(table_lid, rank, value.to_i32!) # the proper (limited) new rank
                @table_raw[row][col] = new_rank.to_i64 # patching
            end
        else
            if !dryrun
                field_lid = field_lid.as(FieldLID)
                record_lid_column = @tree.indices[{table,PseudoFields::RecordLID}]
                record_lid = @table_raw[row][record_lid_column].as(RecordLID)
                stored = value
                if value.is_a?(ReferenceCell(U))
                    referenced_field_lid = @referencing[field_lid]
                    record2rank, _ = @references[referenced_field_lid].not_nil!
                    stored = record2rank.bwd?(value.rank) # rank 0 is not in -> ? and nil
                end
                @persistency.set_value(field_lid, record_lid, stored.as(Persistency::Cell))
                @table_raw[row][col] = value # patching - once stored: a write the store refuses leaves what is stored
            end
        end
    end
    private def fingerprint_patch_and_get(row_old : Array(T), row : Array(T) = row_old, patch_checker = Hash(Int32,T).new) : Array(RecordLID|NilRecordStruct|Nil) # also propagates any pending local changes (patching)
        # patches the argument `row` as a side-effect
        # result is record_lids of all root nodes plus _source_ reference cells (since _target_ cells might not be in @tree, only in @graph!)
        # function should also cope with several changes in `row`
        # observation: @graph.reference_rank_maps does not work in general, since unreferenced entries are not stored there!
        fingerprint_columns do |source_record_lid_col, source_reference_cell_col, target_record_lid_col|
            # patching follows in this block
            referencing_field_lid = @tree.indices.bwd(source_reference_cell_col)[1].as(FieldLID)
            if (row_old[source_record_lid_col] != row[source_record_lid_col])
                # source RecordLID cells differ -> the source ReferenceCell is outdated (also in `row`), we need to read the proper one
                record_lid = row[source_record_lid_col] # we can only trust this one
                if record_lid.nil? || (record_lid == NilRecord)
                    record_lid = nil
                elsif record_lid.is_a?(RecordLID)
                    record_lid = record_lid.as(RecordLID)
                else
                    assert(false)
                end
                value_new = nil
                if !record_lid.nil?
                    value_new = @persistency.get_value(referencing_field_lid, record_lid) # it's safe to call since record_lid is defined
                end
                value_new = create_reference(source_reference_cell_col, value_new.as(RecordLID?))
                if (patch_checker[source_reference_cell_col]? || value_new) != value_new
                    raise ConditionsNotMet.new("Cannot assign incompatible values")
                end
                patch_checker[source_reference_cell_col] = value_new
                row[source_reference_cell_col] = value_new # the actual patching of the source ReferenceCell
            end
            # now we can trust the source data in `row`
            if row_old[source_reference_cell_col] != row[source_reference_cell_col]
                # source ReferenceCells differ -> we have to update the target RecordLID cell
                referenced_field_lid = @referencing[referencing_field_lid]
                rank = row[source_reference_cell_col].as(ReferenceCell(U)?) # not a rank yet...
                if rank.is_a?(ReferenceCell(U))
                    rank = rank.rank
                    record_lid = @references[referenced_field_lid].not_nil![0].bwd?(rank) # the target table RecordLID to which the (new) source ReferenceCell refers to
                    rank = rank.to_i64
                else
                    record_lid = nil
                    rank = NilRecord
                end
                record_lid = NilRecord if !record_lid
                if (patch_checker[target_record_lid_col]? || record_lid) != record_lid
                    raise ConditionsNotMet.new("Cannot assign incompatible values")
                end
                patch_checker[target_record_lid_col] = record_lid
                row[target_record_lid_col] = record_lid # the actual patching for the target RecordLID # included in loop below; needed for fingerprint
                # the following is for patching for proper multi-assignment handling (not for fingerprinting)
                table, _ = @tree.indices.bwd(target_record_lid_col)
                target_rank_col = @tree.indices[{table, PseudoFields::Rank}]
                row[target_rank_col] = rank
                table.each do |field_lid|
                    if field_lid.is_a?(FieldLID) && (col = @tree.indices[{table, field_lid}]?) && (row[col] == NilRecord)
                        row[col] = nil
                    end
                end
            end
        end.map do |col_i|
            row[col_i].as(RecordLID|NilRecordStruct|Nil)
        end
    end
    private def fingerprint_match(fingerprint : Array(RecordLID|NilRecordStruct|Nil)) : Int32? # returns matching row id
        columns = fingerprint_columns {}
        res = nil
        assert(fingerprint.size == columns.size)
        @table_raw.each_with_index do |row, row_i|
            row_fingerprint = columns.map {|col_i| row[col_i].as(RecordLID|NilRecordStruct|Nil)}
            if row_fingerprint == fingerprint
                res = row_i
                break
            end
        end
        res
    end
    private def fingerprint_columns(&) : Array(Int32) # block can do patching, if needed
        columns = Array(Int32).new
        DiGraph::Algorithms::TopSort.new(@graph.graph).do.map do |el|
            node = el[:node]
            if @tree2graph.bwd?(node) # we ignore the extra graph nodes
                if edge = el[:edge] # internal node, patching might be needed
                    assert(node == edge.target) # TopSort works this way and we need it like this
                    field_lids = @graph.field_lids[edge]
                    source_reference_col = @tree.indices[{@tree2graph.bwd(edge.source), field_lids[0]}] # we need the column of the reference cell in the source table
                    source_record_lid_col = @tree.indices[{@tree2graph.bwd(edge.source), PseudoFields::RecordLID}] # we need the column of the RecordLID cell in the source table...
                    target_record_lid_col = @tree.indices[{@tree2graph.bwd(edge.target), PseudoFields::RecordLID}] # ... and also in the target table
                    yield(source_record_lid_col, source_reference_col, target_record_lid_col)
                end
                columns << @tree.indices[{@tree2graph.bwd(node), PseudoFields::RecordLID}] # we always take the record lid for the fingerprint
            end
        end
        columns
    end
    private def make_sibling(index : Index, constraints : Hash(Int32, T), candidates : Array(T)) : Int32 # returns row index
        # task is to _indirectly_ create a sibling on high level; the real new record(s) to achieve this should be as low level as possible
        # self[index].as(ReferenceCell).each_defined_fulfilling.to_a # be aware this doesn't work here, since constraining is visible only in Hierarchic
        row = @table_raw[index[0]].dup # for fingerprinting
        fingerprint0 = fingerprint_patch_and_get(row)
        candidates = candidates.map {|el| el.as(ReferenceCell).rank}.to_set # now: Set(Int32), possibly empty

        # first, translating constraints
        constraints.delete(index[1]) # could be in, needs to be taken out
        reference_constraints = constraints.select {|col,el| el.is_a?(ReferenceCell)}.map {|col,el| {col, el.as(ReferenceCell).rank}}.to_h
        value_constraints = constraints.select {|col,el| !el.is_a?(ReferenceCell)} # treated differently, see below
        constraints = constrain_translate_constraints(reference_constraints) # now: Node=>Array(Set(Int32))
        value_constraints.each do |col, el|
            int_col = @tree.user_columns[col]
            node, field_lid = @tree.indices.bwd(int_col) # rooted tree node
            node = @tree2graph[node] # graph node
            if field_lid.is_a?(FieldLID)
                recordlidvalues = (@field2recordlidvalues[field_lid] ||= @persistency.get_field(field_lid, false).map{|k,v| {k,v.as(T)}})
                set = recordlidvalues.map_with_index {|kv,i| {kv[1]==el,i} }.select {|match,i| match}.map {|el| el[1]+1}.to_set
            elsif field_lid == PseudoFields::Rank
                set = Set{el.as(Int64).to_i32}
            else
                assert(false)
            end
            constraints[node] ||= Array(Set(Int32)).new
            constraints[node] << set
        end
        # second, replacing current constraint with candidates
        int_col = @tree.user_columns[index[1]]
        node, field_lid = @tree.indices.bwd(int_col) # rooted tree node, referencing field_lid
        referenced_field_lid = @referencing[field_lid.as(FieldLID)]
        node = @tree2graph[node].out_edges.select {|e| @graph.field_lids[e] == {field_lid.as(FieldLID), referenced_field_lid}} [0].target # need to operate on @graph (more leaves)
        constraints[node] ||= Array(Set(Int32)).new
        constraints[node] << candidates

        # third, propagate constraints
        constraints = constrain_all(constraints)

        # fourth, all ancestor nodes wrt. "node" (incl. "node" itself), each after every node it references: a record to
        # reuse is found only through an in-edge's rank -> record map, so a node without an in-edge (the walk's last
        # ones), or whose constraint is empty (or missing: an orphaned reference), gets a NEW record; any other reuses
        # its constraint's first rank. The rank chosen is propagated back (constrain_backward): a node referencing this
        # one keeps only the records that reference it - so a reused record already references every record chosen, and
        # a new one is linked to them.
        chosen = Hash(DiGraph::Node, RecordLID).new
        DiGraph::Algorithms::DFS.new(@graph.graph, true, false, false).do(node).reverse_each do |el|
            here = el[:node]
            row_old = row.dup
            # no entry: an orphaned reference, nothing to find a record by
            rank = here.in_edges.empty? ? nil : constraints[here]?.try(&.first?)
            reused = !rank.nil?
            if rank
                record_lid = @references[@graph.field_lids[here.in_edges.first][1]].not_nil![0].bwd(rank)
            else
                table_lid = @graph.table_lids[here].not_nil!
                record_lid = @persistency.add_record(table_lid)
                treenode = @tree2graph.bwd?(here)
                treenode.try {|t| row[@tree.indices[{t, PseudoFields::RecordLID}]] = record_lid} # for fingerprinting
                # its rank as the maps know it: after every record of the table (they hold none there), propagated back;
                # a Rank cluster moves it, and the maps name it by where it lands
                rank = @persistency.get_record_lids(table_lid).size
                landed = rank
                value_constraints.each do |col, value| # ... fulfill value_constraints of its table
                    treenode2, field_lid = @tree.indices.bwd(@tree.user_columns[col])
                    next unless treenode == treenode2
                    if field_lid == PseudoFields::Rank
                        landed = @persistency.move_record_by_rank(table_lid, rank, value.as(Int64).to_i32!) # the proper (limited) new rank
                    elsif field_lid.is_a?(FieldLID)
                        @persistency.set_value(field_lid, record_lid, value.as(Persistency::Cell))
                    else
                        assert(false)
                    end
                    # we need not update "row", since this part is not used for fingerprinting
                end
                here.in_edges.each do |e| # ... and remember the record/rank pair; TODO(vtable): clumsy — no direct per-node data structure for this
                    references = @references[@graph.field_lids[e][1]].not_nil!
                    if !references[0][record_lid]?
                        references[0][record_lid] = landed
                        references[1] << nil # need to keep balance
                    end
                end
            end
            chosen[here] = record_lid
            here.in_edges.each do |e|
                constrain_backward(e, Set{rank}).try do |sources|
                    constraints[e.source] = constraints[e.source]?.try {|own| constrain_fusion([own, sources])} || sources
                end
            end
            # its references to the records chosen for the nodes it references. A reused record holds them already: it was
            # found by the constraint each one's backward step narrowed - an edge between two walked nodes has a rank map
            # (an orphaned edge has a deleted end; a walked node is a tree node or the clicked reference's target, and
            # both exist)
            here.out_edges.each do |e|
                target = chosen[e.target]? || next
                field_lids = @graph.field_lids[e]
                if reused
                    assert(@persistency.get_value(field_lids[0], record_lid) == target)
                else
                    @persistency.set_value(field_lids[0], record_lid, target.as(Persistency::Cell))
                end
                col = @tree.indices[{@tree2graph.bwd(here), field_lids[0]}]
                row[col] = create_reference(col, target) # ... the proper ReferenceCell
            end
            fingerprint_patch_and_get(row_old, row) # propagate, if necessary
        end

        # fifth, construct fingerprint
        fingerprint = fingerprint_patch_and_get(row)
        node, field_lid = @tree.indices.bwd(int_col) # rooted tree node, referencing field_lid
        switched = show_all_for_new_record(node)
        update
        reduce_show_all(node, fingerprint) if switched
        fingerprint_match(fingerprint).not_nil!
    end
    # Switches `node`'s table to "(Show all)" when it is off and more than one table shows, so that a new record
    # shows whatever its references; true when it did.
    private def show_all_for_new_record(node : Tree) : Bool
        return false if (@tree.tables.size <= 1) || @tree.configurator.is_selected?(node[PseudoFields::ShowAll])
        @tree.configurator.toggle_select(node[PseudoFields::ShowAll])
        true
    end
    # Switches "(Show all)" off again after show_all_for_new_record, if the record (by its fingerprint) still shows
    # without it: its row then. Else it goes back on, and nil.
    private def reduce_show_all(node : Tree, fingerprint : Array(RecordLID|NilRecordStruct|Nil)) : Int32?
        @tree.configurator.toggle_select(node[PseudoFields::ShowAll])
        update # need to call manually since we're operating lowlevel
        ri = fingerprint_match(fingerprint)
        unless ri
            @tree.configurator.toggle_select(node[PseudoFields::ShowAll])
            update
        end
        ri
    end
end

end # module
