# Shapes — Multiple Perspectives

A Shape is a complete, standalone perspective on the data. Each Shape combines a
data context, a schema configuration, a fieldlist, and a pivot table into an editable
perspective (except a Shape showing a commit's changes, which is read-only - see below and
[09-history](09-history.md#show-changes)). Multiple Shapes can exist simultaneously, each showing the same underlying data
from a different angle.

## ShapeState

`ShapeState` in `src/gui/shape.cr` holds all the state for one perspective:

| Field | Type | Purpose |
|-------|------|---------|
| `@persistency` | `Persistency::Default` | The shared data backend |
| `@context` | `Persistency::Context` | Which commit version to view |
| `@configurator` | `Configurator(Cell, BaseCell)` | Schema tree (which tables/fields) |
| `@fieldlist` | `Fieldlist(FieldlistCell, Cell)` | Row/Col/Agg assignment |
| `@vt` | `VirtualTable(Cell, BaseCell)` | Composite data view |
| `@matrix_userdata_rc` | `Pivot::Hierarchic(...)` | The rendered 2D pivot |

All Shapes share the same `@persistency` instance — editing data in one Shape
changes the underlying database visible to all Shapes. However, each Shape has
its own `@context`, `@configurator`, and `@fieldlist`, so perspectives are independent.

**Key principle**: changing perspective does NOT change data. Only cell edits,
record/field additions, and structural operations (factor-out, etc.) modify data.

## The Three Adapters

Shapes bridge the data model to CrymbleUI widgets through three adapter interfaces:

### SimpleMatrixAdapter

`src/gui/shape.cr` — wraps `Pivot::Hierarchic` for the VirtualMatrix grid widget.

| Method | Purpose |
|--------|---------|
| `cell_read(index)` | Returns cell value for display. **Not a pure accessor** — it records every cell it touches in `@current_values` and arms the change-highlight deadlines, so a bulk walk must not use it (`to_tsv` reads `@matrix_rc` directly). Its `String` bridge overload's return is consumed only for change detection, which is why it keeps `to_s` rather than the display mapper: the comparison key carries a reference cell's `rank`, and dropping that would silently stop rank-only changes from highlighting. |
| `display_string(value)` | The text the user sees, as a pure mapper over an already-read value (a Bool renders as the `'true` literal so it survives a clipboard round trip) |
| `to_tsv` | The whole rendered rectangle as TSV — see [10-file-format](10-file-format.md) |
| `cell_natural_size(index)` | The width, height and line count the cell's content wants, for auto-sizing. Reads `@matrix_rc` **directly** — going through `cell_read` would mark the whole grid "seen" and swallow the next edit's highlight, the same trap that row documents |
| `cell_assign(index, value)` | Writes cell value back to persistency. **Not a pure write**: it also records which assignability branch it took and whether it mutated anything, which the write bridge reads afterwards to decide how to announce |
| `cell_insert(index)` | `hyperplane_add(0, index)` — inserts record |
| `cell_delete(index)` | `hyperplane_remove(0, index)` — removes record |
| `cell_move(from, to)` | `hyperplane_move(0, from, to)` — drag-and-drop |
| `cell_get_header_info(index)` | Returns `{is_row?, level}` or nil |
| `cell_get_bounding_box(index)` | Merged cell boundaries for rendering |
| `get_scrollorder` | Priorities for sticky header scrolling |
| `cell_paint(index)` | Builds the widget: ComboBox for references, TextInput for data |

The adapter also handles assignability checks — it queries
`Hierarchic.get_assignability(index)` to determine whether a cell is editable (and, since
multi-line values, whether its editor may author a line break — the writable cases, which is
why an empty cell can be given one),
insertable, or read-only. A cell with no record - a dead pivot intersection, or an
empty one typing would make a record in - is rendered with a dimmed `cell.empty`
background, so an area where no value stands stays visually distinct from a live cell. A live cell
reads in `cell.live`, a neutral grey a step lighter (no hue: the field list's colours tint
the header cells, Rows / Columns, not the values).

### SimpleVHTreeAdapter

`src/gui/shape.cr` — wraps Configurator nodes for the VHTree layout widget.

| Method | Purpose |
|--------|---------|
| `get_display_texts` | `{prefix, main, postfix}` for node labels |
| `is_selected?` / `toggle_select` | Field selection state |
| `is_expandable?` / `toggle_expand` | Node expansion |
| `get_reference` | Cross-reference arrows between nodes |
| `drag` / `move` | Field drag-and-drop between tables |
| `is_table?` / `is_pseudo_field?` | Node type queries |

Drag-and-drop on the VHTree supports three move types (computed by `calc_move`):
- **Internal**: reorder fields within the same table
- **Inwards**: promote a field from parent to child table
- **Outwards**: demote a field from child to parent table

### FieldlistAdapter

`src/gui/shape.cr` — wraps the Fieldlist table for the fieldlist grid widget.

| Method | Purpose |
|--------|---------|
| `cell_read(index)` | Read fieldlist cell (Class, Level, Sort, Name) |
| `cell_assign(index, value)` | Change field classification |
| `version` | Change tracking for GUI invalidation |
| `size` | Fieldlist dimensions |

## Shape Lifecycle

1. **Create**: User selects a table via menu or TablePicker
2. **Initialize**: `ShapeState` creates Configurator, VirtualTable, Fieldlist, Hierarchic
3. **Configure**: User expands/selects fields in VHTree, assigns Row/Col/Agg in Fieldlist
4. **View/Edit**: Matrix renders the pivot; user edits cells, adds records, drags rows
5. **Update**: Changes propagate: Persistency → VT → Fieldlist → Hierarchic → Matrix
   (all lazy, driven by `version` checks)

`ShapeState#update`'s change gate sums **persistency + context + the fieldlist's raw
memory version**. The fieldlist term is essential: a Field-list drop writes only the
fieldlist's own memory table (class/level/rank), not persistency, yet it changes the
pivot's structure. The gate is what fires `matrix_adapter.invalidate_all!` — the push
signal that makes the VirtualMatrix clear its cached content buffer — for every change
*except* a single-cell write, which announces for itself (see below). This is crymbleui's
MatrixAdapter contract: a structural change is announced when it is made. embrace holds
one adapter across rebuilds, so the matrix's adapter-swap clear never fires. The one check
for a missed announce is crymbleui's reconcile check, and it is narrow: a reconciled
matrix, the same adapter instance, no other announce pending, and a change of the row or
column COUNT - a change that keeps both counts passes it. It raises only under
`-Dverify_bounds` (a normal build heals it as a late announce), inside a frame the
TestRenderer swallows; `spec/spec_helper.cr` fails a run whose frames swallowed one.
`tools/verify-bounds-gui.sh` runs under the flag the GUI specs that go red when this gate
misses the fieldlist's version - in CI, and before a push. Without the fieldlist term, a
change that keeps both counts (merged cells splitting after a field move) once left stale
pixels in the vacated separator bands (fixed July 2026). Today a layer re-rendered after a
layout change is also cleared in full, so the pixels stay clean unless both clears are
gone (measured September 2026); and the row headers that split paint in a sticky layer,
which is rebuilt on every build. `spec/gui/fieldlist_move_unmerge_spec.cr` drives the
sequence that showed it. It is deliberately the raw memory version, not
`Fieldlist#version`, which would pull the VirtualTable's update at gate time — before the
gate body has repaired the context mid-history-navigation.

**A single-cell write announces for itself.** Editing one cell says so precisely —
`invalidate_cell!` instead of the whole-grid push — so the matrix repaints that cell rather
than clearing all five of its layers. The write suppresses only *its own* gate announcement;
every other Shape showing the same table still gets the full push, which is how they learn of
the edit. Five things send a write back to the whole-grid push: it created a record; it landed
on a header (which can re-group rows); it happened in a Shape that pulls fields in **across a
reference**; the write landed somewhere other than where it was aimed; or the row/column order
moved — which is how a plain data edit still gets a full push when, say, renaming a value
re-sorts the pivot around it. That last one is the interesting case: when a referenced table's field is shown,
one stored record paints into several rows at once — Alan and Melanie both showing Boston's
country — so repainting a single cell would leave its twins showing the old value. Such a Shape
therefore keeps the whole-grid push on every edit. Nothing about this is visible in the
interface; it costs a little more work per edit in those Shapes and nothing anywhere else.
Guarded by `spec/gui/announce_precision_spec.cr`.

## Shape Operations

Available from the GUI (`src/gui/embrace.cr`):

| Operation | Effect |
|-----------|--------|
| **Duplicate Shape** | Clones ShapeState with same config (new Configurator + Fieldlist copies) |
| **Close Shape** | Removes the Shape from the GUI |
| **Maximize** | Toggles full-window mode for one Shape |
| **Auto-size perspective cells** | View menu, per Shape. Sizes columns and rows to their content; while it is on they cannot be dragged. Off by default, and not saved with the document. |
| **Transpose** | Swaps row and column headers (diagonal mirror on fieldlist) |
| **Shape config on one page** | Main window's View menu, global (all Shapes). On by default; see below. Not saved with the document. |

## Shape config on one page

A Shape panel can lay its parts out two ways, and the main window's **View → Shape config on
one page** switches between them for every Shape at once.

**On (the default)** is the layout embrace has always had: the table picker, the configurator,
the field list and the filter sit stacked directly above the perspective. Everything is in one
view, so changing a field and seeing the grid answer happens in the same glance — which is what
makes the panel teach itself, and what makes a screenshot or a video of it worth anything.

**Off** moves them — history included — onto a **Config** tab, and gives the perspective its
own, so the grid gets the whole panel. Useful once you know the tool and want room to work
rather than a running explanation of it. History can go along because the panel's title already
carries the branch and commit summary, so you can see where you are without the navigation being
on screen.

The Config tab opens every section: it has the whole panel to itself, so a section that needs a
click before it says anything is just a click. They stay collapsible, and one you fold away
stays folded. The perspective tab drops its "Perspective" heading for the same reason — the tab
is already labelled, and repeating the word would cost a line of the grid's height to say
nothing.

**The Shape's keyboard shortcuts keep working from either tab.** They belong to the Shape panel,
not to a page: Alt+Left / Alt+Right step the history, the menubar's chords (^O commit, ^R add
record, ...) and the cell operations (Ctrl+X, Ctrl+V, Insert, Delete, ...) work while the
perspective is forward. The Config tab's own buttons and boxes act only while it is in front -
what you cannot see does not act.

## Data vs. Perspective Changes

| Changes data (visible to all Shapes) | Changes perspective (this Shape only) |
|---------------------------------------|--------------------------------------|
| Editing a cell value | Expanding/collapsing VHTree nodes |
| Adding/removing records or fields | Changing fieldlist Row/Col/Agg/Unused |
| Drag-and-drop (reassigns clusters) | Changing fieldlist levels |
| Factor-out / factor-in | Changing sort direction |
| Paste clipboard / import xlsx sheet as new table (lands on this Shape's branch) | Duplicating or closing Shapes |
| | Ticking a filter's values - the tick an add makes included |

A Shape showing a commit's changes ("Show changes") refuses everything in the left column, and the status bar says
why; everything in the right column works there. Duplicate Shape (Ctrl+D) gives an editable Shape on the same commit.

## Filters

The Filter section narrows the rows a Shape shows by column values: "Add filter: <field>" starts a filter with every
value ticked (nothing hidden until you untick); values within a filter are OR'ed, filters are AND'ed. Each box names a
value and how many records hold it, sorted by that name; the search box narrows the boxes listed by that name, case
ignored. The "Add filter:" buttons, one per column, wrap to the panel's width, Clear all right after the
label. Three names stand for an absence, so a value no record shows is still a box you can tick:
- **(empty)** - the field has no value (the grid cell is blank);
- **(no reference)** - a reference field that points nowhere (what its cell's list shows);
- **(no <path>)** - there is no record at all where the column's value would live, named by the path to that record's
  table as the column names it: "(no Home ► Cities)" for "Home ► Cities:Country" (a person with no Home), "(no Home ►
  Cities:Region ► Regions)" two hops on, "(no Name ◄ Teams)" through an incoming reference, "(no People)" for the
  Shape's own table (a row ShowAll brings in that no person stands on).

A text value that reads literally "(empty)" is labelled like the empty value.

**A filter stays on its field.** Whatever moves the Shape's columns - a field before it unticked, ticked again (it
comes back last), deleted or moved across a reference, a referenced table collapsed or unticked, a step in History -
the filter keeps filtering the field it was added on, with its ticks and its search text. When its own field leaves
the Shape - unticked, deleted, moved across a reference, taken out by a History step or a branch switch, its table
collapsed or unticked - the filter ends with it: the rows it hid show again and the Filter section no longer lists it
("(no filters — all rows visible)" when it was the last). Ticking the field again brings no filter back; a filter
added then starts with an empty search. A Shape switched to another table starts without filters. A diff Shape shows
only the changed records by their Rank: with Rank unticked it hides none.

**A record added is shown.** A record you add - Add record, Insert on a header, a value typed into an empty
intersection - would often be hidden by the filters: a new record has no values yet. So each filter that would hide
it ticks exactly the record's own value, and the status bar says so: "Filter Age now also shows (empty), so the new
record is visible" (several filters: "Filter Age now also shows (empty), filter Home now also shows (no reference), so
the new record is visible"). The tick comes from the add; nothing is copied from the filter into the record (a
record added under a filter showing Age 9 alone is blank, not a 9), and a filter the record passes is not touched.
Other records holding the ticked value show too - the tick is a perspective, not an exception for one record:
untick the box and the record is hidden again. Save never writes a tick, and it is no History entry. A refused add
ticks nothing; a value of the wrong kind typed into an empty intersection's reference cell takes its record back,
and the tick with it.

In a drilled Shape the drill's filters behave the same: Add record adds a blank record and ticks each drill filter's
empty value; Insert on a data cell clones that record into the drilled cell (it passes every drill filter).

**What a cell drag does.** The dragged record takes the values of the cell it is dropped on:
- **Onto an empty cell of another group:** the record moves into that group.
- **Onto an occupied cell:** the record also takes that cell's column values. Al dropped on Cy's cell
  becomes a second Cy, and the cell then shows both records' aggregate.
- **Onto a group's header:** the record takes that header's value and keeps its others.
- **In the detail layout** (one record per row): each row is one record, so the only value a move can
  give it is the target's Rank - the move **reorders** the records.

The cursor follows the moved record. The move is data, written to the open commit: another Shape on
the same commit shows it, and stepping back to the commit before shows the grid without it
([09-history](09-history.md)).

A cell moves only within its own Shape: dropped on another Shape - even one of the same table - it moves
nothing, and no cell there lights up while it hovers.

**Where a Shape opens.** A new Shape opens a little right of and below the newest one, so the title bar of each
Shape behind it still shows and a press there brings it back. That goes on as far as the window has room - in
a window 1200 wide and 900 high, five Shapes; in a lower window the Shapes step only sideways, each one behind
showing just the left end of its title bar. Past that the next Shape starts over where the first one opened: it
hides that one completely, and of the next one or two only the close X at the right end of the title bar still
shows - a click there closes that Shape. Ctrl+Tab reaches every Shape. The room is counted when a Shape opens:
making the window smaller later keeps each Shape inside it, but does not spread them out again.

**The keyboard in a Shape.** A Shape that opens - at launch, by New Shape, a drill-down - holds the keyboard in its
grid (its table picker while it has no table). Brought back to the front (a press on it, Ctrl+Tab) it gets the
keyboard where it was left. In the tabbed layout, a page that does not show that widget falls back to the
Shape's first Tab stop. Inside the Shape the grid keeps Tab for its cursor; F6 / Shift+F6 move to the Shape's other
parts (its table picker, filters, buttons) and back; Ctrl+Tab moves to the next panel.

**Today's date with Ctrl+.** In a Shape's grid, Ctrl+. types today's date as `YYYYMMDD ` (with a space after
it), exactly as if typed: at the caret while a cell is being edited, starting an edit on the cell the cursor is
on. A cell holding only the date reads as a number, as if the digits were typed. On a drill-down cell it drills,
once. Other fields - and a reference cell's open list - take no date.

**Moving a cell with Ctrl+X / Ctrl+V.** Ctrl+X (or the cell's context menu, *Cut cell*) marks a cell
with a moving outline; Ctrl+V (or *Paste cell*) on another cell of the same Shape moves it there - the
same move as a drag, so everything above applies, an occupied target included. The mark is kept while
you move around (arrow keys, clicks) and ends:
- with the paste;
- with Escape - once nothing else is open: an Escape that backs out of a cell editor or closes a menu
  or a list keeps the mark, the next one ends it; while a text field outside the grid has the focus
  (a filter's search, say), Escape belongs to that field and the mark stays;
- with the first thing typed or pasted into another cell - into its editor, or into a reference cell's
  list (opening either alone keeps the mark); editing the marked cell itself keeps it until its new value
  is saved, and the save ends it;
- with a change to anything its Shape reads - a value it shows, groups on, filters or sorts by, or
  reaches through a reference - made in any Shape, by any kind of write: typed, Ctrl+T / Ctrl+U, a
  checkbox, a drag, a reference picked from its list;
- with anything that changes every Shape: a record, field or table added, deleted or renamed, a
  record or field moved to another rank, a commit (including the one the first change after an
  earlier commit opens, wherever that change is made), a history step in this Shape;
- with a change of its perspective - a filter, a sort, a regroup, a level change, a switch of the
  Shape's table: the mark names a place in the grid, and such a change can move what is there;
- in a Shape that shows a commit's changes, with any change at all (a paste or drop there is refused and says why -
  that Shape writes nothing; the paste ends the mark all the same, as above);
- when the Shape closes.

It survives a change, in an open commit, to something its Shape does not read: a field of a table it
does not reach, a field left out of its field tree, a field its field list holds as Unused, or a change
on another branch - Ctrl+V then moves the cell, as nothing at that place moved.

A paste in another Shape moves nothing; the status bar names the Shape the cut cell is in. With nothing
marked, it says so and why a mark ends.

## When a Cell Cannot Show Its Whole Value

Unless **Auto-size perspective cells** is on (see below), a column is rarely as wide as its
widest value, so cells cut their text — and even with it on, the row-header column keeps its own
width. Two things now make
that visible rather than silent.

**A cut cell is marked.** Where the text runs past the space it has, a small vertical band is
drawn along that edge, behind the glyphs. It is passive — nothing to click, nothing that
blinks — and it appears in text cells, reference cells and list rows. Its purpose is narrow
but important: without it, `Ashcroft` and `Ashcroft-Winterbourne` look identical in a narrow
column, and nothing tells you which one you are reading.

The band **adapts its lightness to the cell it sits on**: dark on a light cell, light on a dark
one. So on a diff-highlighted cell it flips polarity and appears light, while the cell beside
it shows a dark band. That is deliberate — a fixed colour cannot stay legible across the
backgrounds cells actually carry (diff highlighting, empty cells, constraint colours, the
header shades per pivot level), and a marker you cannot see is worse than none.

**Where bands exist, and where their absence proves nothing.** Bands appear in text cells,
collapsed reference cells and dropdown rows. They do NOT appear on the field list, the
shape/branch tree, or the `c1`/`c2` ruler strip — text there can still be cut with no band to
say so. A multi-select summary signals the same fact with an ellipsis (`…`) instead. So read a
band as "there is more here", never read its absence as "this is the whole value".

Bands mark cuts on both axes, and always as a full bar along the cut edge: down the side when
a line runs past the cell's width, and across the bottom or top when a multi-line value has
lines the row is too short to show. A vertical bar stays lit until the line it is about is
*completely* visible — it does not go out the moment that line starts to appear — and every
hidden line counts, upwards and downwards alike, empty ones included: a break you typed is part
of the value, so a value cut off after its first lines is marked even when what follows is
blank. A value of one single line is never marked downwards, whatever the row height. A referenced (dropdown) cell holding a multi-line
value shows its first line with no *downward* band — reference cells clip to their own
height — though it is still marked sideways if that line is too wide.

**Reading a marked cell.** Press `Enter` on it: the cell opens for editing and the view scrolls
to the end of the value, so the tail becomes readable. Note that this *is* an edit session —
`Escape` leaves it unchanged. Clicking a cell does not reveal it, and on a drill-down cell
`Enter` opens a new Shape instead. Widening the column always works — unless **Auto-size perspective cells** is on, which takes the
drag away from the columns it sizes; there, read a cut value with `Enter` (as just described), or
switch the toggle off, which gives those handles back so you can widen the column past what the
mode fits. The row-header column keeps its handle throughout, because the mode never sizes it.

## Multi-line cell values

A cell value can hold hard line breaks. Press **`Alt`+`Enter`** (as in Excel) or
**`Ctrl`+`Enter`** (as in Calc) while a cell is selected: the cell opens for editing and a
break is inserted at the cursor. Plain `Enter` still accepts the value and leaves the cell, so
neither chord collides with committing. Nothing in the interface announces these keys — this
paragraph is where they are documented.

Breaks also arrive without being typed: pasting a table from a spreadsheet keeps them, and an
`.xlsx` cell wrapped with `Alt`+`Enter` keeps them through import. A single cell copied from a
spreadsheet and pasted *into an open editor* gives its value: a spreadsheet puts a cell holding a
break, a tab or a quote on the clipboard in quotes (`"a` / `b"`, an inner quote doubled), and a payload
that is exactly one cell encoded that way - a trailing line break allowed - is decoded. Anything
else pastes as the text it is: several cells (their tabs become spaces), or text merely wrapped in
quotes that a spreadsheet would not have added (`"hello"`). One ambiguity is accepted: text you
typed that happens to be in that form (`"a""b"`) pastes decoded (`a"b`). To bring in several
cells as cells, use **Paste clipboard as new table**. Ctrl+V pastes text only once the editor is
editing; on a cell that is merely selected, it is the cell move described above.

**Reading one back.** A row shows as many lines as it has height for, and marks the rest —
see the band rules above. Drag the row taller on the row ruler to read the whole value — or switch on **Auto-size
perspective cells**, which grows the row for you to fit the whole value. While that is on the
row ruler cannot be dragged. Note
that row heights are **not saved**: they last for the session (and survive duplicating a
Shape), but reopening the document restores the default height. Unless **Auto-size perspective cells** is on, rows do not grow to fit a
value on their own, so while you are typing past the first visible line the view scrolls with
the cursor rather than the row expanding.

## Auto-size perspective cells

**Shape → View → Auto-size perspective cells** hands the sizing over to the content. Every
column becomes as wide as the widest value in it, and a row grows when its value has line breaks.
Row headers and header rows follow one extra rule — see below. It is per Shape and off by default; duplicating a Shape keeps it, and it is not saved
with the document, so reopening starts with it off again.

While it is on, **columns and rows cannot be dragged** — a drag would only be overwritten the
next time anything is measured, so the handles are withdrawn rather than left to lie. Switch the
toggle off and the sizes it measured stay: nothing on screen moves, the handles come back, and you
drag on from the fitted layout. Switching off means "I will take it from here", so the widths you
had dragged before turning it on are not kept — the fitted ones replace them.

**A tall row makes the perspective scroll, not the Shape grow.** A value that needs more room than
the panel has gets its room, and the panel scrolls to the rest — the Shape does not stretch itself
to fit one cell. With the drag handles withdrawn from the sized lines, resizing the Shape's panel
(or **Maximize**) is how you see more of the grid at once.

**A cell you are typing into is sized as you type.** That is the point of the mode: the value
stays readable while you write it, instead of scrolling away past the right edge. It follows the
value in both directions — shorten what you are typing and the line narrows again as you go, down
to whatever the rest of the column still needs.

**Cancel the edit and the size goes back with the value.** `Escape` restores what the cell held
when you started, and the line is re-fitted to that — so an edit you threw away leaves nothing
behind in the layout, neither a column still wide for text that is gone nor a column still narrow
for the value that came back. Committing, of course, keeps the size the committed value needs.

**Limits, and what they look like.** There is no ceiling on how wide a column or how tall a row
the mode will make: a value gets the room it needs and you scroll to the rest of the sheet. It
does not shrink a column past its own `c1`/`c2` ruler label, though — a cut label carries no
marker of its own, so that would be a silent loss. The one upper stop is technical: a cell
cannot be drawn beyond about 16000 pixels, so a value longer than that gets a cell that wide and
the ordinary "content is cut" marker for the remainder. The mode fits what it can, and says so
where it cannot.

**Empty lines count as lines.** A row grows for every break in the value, trailing ones
included — you typed them, so they are part of what the mode fits.

**Three things it deliberately does not size.** A cell that *spans* several columns or rows — a
grouped header — does not vote on any one of them; otherwise a header covering eight columns
would dump its whole width into the first, so a wide group header may still show its own cut
marker. A referenced (dropdown) cell contributes its width but not its line count: a multi-line
referenced value keeps showing its first line, exactly as it does without the mode. And a Bool cell
is a checkbox, which has no text to measure, so it votes no width at all.

**Row headers and header rows shrink but never grow.** They stay put while you scroll, so
anything the mode pushed past the panel's edge could never be reached: not by scrolling, because
they do not scroll, and not by the cut marker, which asks whether the *cell* fits its text and would
see nothing wrong. Narrowing one hides nothing, so the mode compacts them like any other line — it
simply never widens one. A long record name is therefore cut there, and is read the way any cut
value is: the band lights and `Enter` opens the value and scrolls to the rest of it. The mode does
widen a row-header column that sits too narrow to show its own `c1`/`c2` label, because that label
is drawn in the ruler strip, which paints no cut marker of its own.

A field *name* is shown on one line wherever it is displayed, even if the stored name
contains a break — which
can happen when an `.xlsx` header cell was wrapped. The stored name is left as it is, and the
rename box deliberately shows it raw so that renaming round-trips what is actually there.

**What changed for existing sheets.** Cell text now stops at its own box instead of running a
few pixels into the cell's padding and border. At the default column width that is about 5px
of ~92 — roughly one character in thirteen — but the loss is a fixed 5px against a shrinking
box, so it is ~16% at a two-frame column and ~42% at the narrowest. Values that just fitted
before may therefore show a band now. That is the marker telling the truth about a cut that
was already happening; it was simply drawn over the cell's own border before.

## See Also

- [03-configurator-and-virtual-table](03-configurator-and-virtual-table.md) — the Configurator tree
- [05-fieldlist](05-fieldlist.md) — the Fieldlist configuration
- [07-pivot-hierarchic](07-pivot-hierarchic.md) — the Hierarchic pivot
- [09-history](09-history.md) — how each Shape can view different commits
- `src/gui/shape.cr` — ShapeState and all three adapters
- `src/gui/embrace.cr` — EmbraceApp integrating Shapes
