# Configurator and VirtualTable — Compositing Data

The Configurator and VirtualTable work together to compose data from multiple related
tables into a single virtual view. Both are defined in `src/virtualtable.cr`.

## The Configurator Tree

`Configurator(T,U)` maintains a rooted tree that represents the schema of related tables
and fields. The tree structure alternates between TableLID and FieldLID nodes at each level:

```
 Level 0: TableLID      "Allocations"
 Level 1: FieldLID        Person, City, Time, Project, Alloc, [ShowAll], [Rank]
 Level 2: TableLID          "Persons" (via Person ref)    "Cities" (via City ref)
 Level 3: FieldLID            Name, Age, ...                City, Country, ...
 Level 4: TableLID              ...                           "Countries" (via Country ref)
```

The tree type is `RootedTree(FieldLID|PseudoFields, FieldLID|PseudoFields)` — both
node values and edge labels are either FieldLIDs or pseudo-fields.

### Pseudo-Fields

Two special pseudo-fields appear at every expanded table level:

```crystal
enum PseudoFields
    RecordLID   # only used by VirtualTable
    ShowAll     # controls whether to show all reference tags
    Rank        # the auto-generated line-number field
end
```

### Node States

Each tree node has three boolean states, stored externally in `WeakKeyMap`s
(not in the tree nodes themselves, to avoid issues with mutable records):

| State | Stored in | Meaning |
|-------|-----------|---------|
| `is_expanded` | `@is_expanded` | Whether the node's children are visible |
| `is_selected` | `@is_selected` | Whether the field is active in the view (`Bool\|SomeStruct` for tristate) |
| `is_used` | `@is_used` | Whether the node or any descendant is selected (computed cache) |

### Display Names

Each node gets a `{prefix, main, postfix}` triple stored in `@display_name`:

- **prefix**: `◄` (outgoing reference), `►` (incoming reference), or space
- **main**: field/table name from the `Names` meta-field
- **postfix**: `◄in,►out +/-` showing reference counts and expand/collapse state

### Tree Updates

The Configurator is pinned to a context (its Shape's) and reads it whatever context is on top of
the stack; so does its VirtualTable, for every read and write. It rebuilds its tree lazily when
`meta_version_in(context)` changes - metadata, or that context moving - or after `context=`.
(The VirtualTable built on it re-derives only when something it read as structure moved -
a reference field of its graph, a field its references show, a metadata write, its context or
its Configurator; a value write to a field it only lays out is patched into its rows, from the
store's write log, and one to a field it does not read, or on a commit its context does not see,
changes nothing.)
`update` calls `update_table` and `update_field` recursively, using a stash of
previous tree nodes (keyed by `{parent, edge}`) to preserve `is_expanded` and
`is_selected` states across rebuilds.

The `update_caches` method computes `is_used` bottom-up via `dfs_up`: a node is
"used" if it or any descendant is selected.

### Selection Logic

`toggle_select(node)` handles cascading selection:
- Selecting a table node selects all its field children
- Deselecting a table deselects all children
- If some (but not all) children are selected, the table shows `Some` (tristate)
- `dependable_select` propagates changes upward to parent tables

### Expanding and Collapsing

`toggle_expand(node)` shows or hides children:
- Expanding a table reveals its fields and pseudo-fields (ShowAll, Rank)
- Expanding a field reveals its referenced tables (both outgoing and incoming)
- Collapsing a table clears all selection states of its children

## VirtualTable

`VirtualTable(T,U)` is a lazy table (`Table::Lazy::Raw::Base(U)`) that composites data
from the persistency layer based on the Configurator's selections.

### Row Semantics

A VirtualTable row may span records from multiple physical tables. For example, if
Persons references Cities, a single VT row contains both the Persons record and the
corresponding Cities record.

When a reference has no value (rank 0), the Cities portion shows `NilRecord` —
indicating "there is no record here" (distinct from `nil` which means "cell is undefined").

### Column Semantics

Each VT column corresponds to a field in a specific table. The column ordering is
determined by a depth-first traversal of the Configurator tree, collecting only
selected fields. Column IDs are managed by `IDContainer` (`@user_id_mgr`).

### Multi-Assignment

When editing a cell in a VT row that spans multiple tables, assignments must be
executed in the correct order. For example, if Persons.City references Cities and
Cities.Country references Countries, changing the city in a row must update the
city reference before the country can be resolved.

The protocol:

```crystal
vt.multiassign_begin
  vt[index1] = value1   # queued, not applied yet
  vt[index2] = value2   # queued
vt.multiassign_end       # applies in topological order
```

`multiassign_end` uses topological sorting (via `graphalgos.cr`) to determine the
correct execution order based on the table reference chain. Assignments are applied
only until the chain is broken (i.e., consecutive referenced tables).

### ShowAll

The `ShowAll` pseudo-field controls how reference fields behave:

- **ShowAll = true**: All reference tags appear in the VT, including those not
  currently referenced by any record. This is useful for floor plans or Kanban boards
  where you want to see empty slots.
- **ShowAll = false** (default): Only actually referenced values appear.

**A record added is shown.** `VirtualTable#hyperplane_add` switches ShowAll on for the record's table when it is off,
then narrows back: off again if the record is still found without it (its fingerprint), else it stays on; on a raise
it is switched back. A Shape's filter is one more such layer (`Filter::Filtered`, doc/08 "Filters"): it ticks the new
record's own value in each filter that would hide it - the narrowest widening; a filter the record passes is not
touched.

**A record below a header (`make_sibling`).** A header Insert on a reference hands the VT the candidates of a new
group; the VT makes the lowest record that shows one. The constraints (the candidates, the outer groups' values) are
propagated backward along every reference (`constrain_all`: each node after every node it references, fused over all
its out-edges - a table referenced from two places constrains both). The walk then visits the nodes from the
candidate's table back, each after every node it references: a record is found again only through an in-edge's rank ->
record map, so a node with no in-edge, or with an empty constraint (or none: an orphaned reference), gets a NEW record
(its rank: after every record of its table, moved to a Rank cluster's rank if it has one); any other reuses its
constraint's first rank. The rank chosen is propagated back the same way (`constrain_backward`): a node referencing it
keeps only the records that reference it - so a reused record already references every record chosen, and a new one is
linked to them. A hidden record is never re-pointed to another candidate.

### Map Cell and Map Hyperplane

As a `Table::Lazy::Raw::Base(U)`, VirtualTable implements the core lazy table interface:

- `map_cell(index)` — resolves a VT cell index to the underlying `(field_lid, record_lid)`
  pair in the persistency layer, returning a `{parent_table, mapped_index}` pair
- `map_hyperplane(dimension, index)` — maps row/column hyperplane operations back to
  the persistency layer (add/remove record, add/remove field)

### Column Identity

Columns carry the Configurator's **stable user column id** (`Int32`, path-keyed, stable
across VT tree rebuilds) as their identity currency through the whole generic table
stack — the same ids `hyperplane_get_ids` returns in bulk and the fieldlist persists in
its Column values. (The *internal flat column* is positional and generation-scoped; it
never leaves the VT.)

- `hyperplane_get_id(dimension, index)` — the stable column id behind any cell, routed
  through every lazy layer (Filter, Pivot, …) down to the VT root; `nil` for a pivot's
  dead cells. The structural counterpart of `hyperplane_get_name`: names are labels,
  ids are identity (names need not be unique — see [01](01-tables-fields-records.md)).
- `VirtualTable#column_identity(col_id)` — resolves a stable column id to the
  `FieldLID | PseudoFields` it renders. This lives at the VT boundary on purpose: the
  generic table classes stay decoupled from persistency types and only ever move the
  `Int32`. Note the resolver returns the *field* part of the identity; in a multi-table
  VT the same FieldLID can occur via different reference paths (distinct tree nodes),
  so path-sensitive consumers need the `{node, field}` pair instead.

Consumers that need to know *which field* a rendered column shows (e.g. the diff-Shape's
change attribution) resolve `hyperplane_get_id` → `column_identity` — never by comparing
display names.

**Asking about the path instead of the field.** The stable id is *keyed by* the path that
reached the column: `Configurator#user_id_mgr` is an `IDContainer` whose keys are those paths,
so a column's path is recoverable without any resolver. A base column's path is `[field]`;
every reference hop appends `[field1, field2]` - the reference field and the target table's end
of that reference, both FieldLIDs - giving lengths 1, 3, 5, … (the root table is omitted, and no
TableLID appears). Each hop extends only its parent's path, so no sibling's segments enter it:
a column's id does not change when a sibling reference is switched on or off.
`Configurator#columns_are_unreferenced?` answers the one question that needs this —
did *every* displayed column arrive without crossing a reference — and it is the right tool
precisely where `column_identity` is the wrong one: a column can reference its way back to the
base table and report a base-table FieldLID while still aliasing. `IDContainer#each_entry`
exists for that read, because `get_id`, the container's only other lookup, inserts on a miss.

Two cautions for anyone reusing this. `user_ids` is populated by **`VirtualTable#update`**, not
by `Configurator#update` — so the VT must be current before the set is read, or the answer
describes the previous build. And `Configurator#run` allocates a whole new VirtualTable: it
costs O(rows) and is not a way to "just refresh" this.

### ReferenceCell Construction

When `VirtualTable#[]?` encounters a reference field, it constructs a `ReferenceCell(U)`
with:
- All available target values
- A `ReferenceModifier` that writes back to the persistency layer
- A `ReferenceConstrainer` that computes valid ranks given constraints (nil when no constraint reaches the column)

The cell builds nothing per target record: its dropdown order is asked of the constrainer only when the dropdown is
listed, and the unconstrained order (ranks 1..n-1, then 0) is derived - building a VT stays linear in its rows.

The VT itself does **not** store constraints — constraints are applied externally
(by `Pivot::Hierarchic` or the GUI layer).

## See Also

- [01-tables-fields-records](01-tables-fields-records.md) — the underlying data model
- [02-references](02-references.md) — reference fields that create the tree structure
- [04-table-classes](04-table-classes.md) — the Table abstraction VirtualTable inherits from
- [05-fieldlist](05-fieldlist.md) — next: how VT columns become row/column/aggregate headers
- `src/virtualtable.cr` — full implementation (~1000 lines)
- `src/tree.cr` — `RootedTree` data structure
- `src/weakkeymap.cr` — `WeakKeyMap` for node states
- `src/graphalgos.cr` — topological sort for multi-assignment
