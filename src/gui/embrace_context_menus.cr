# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

# Context menu and VHTree drag-drop handlers for EmbraceApp
# Extracted from embrace.cr for maintainability

class EmbraceApp < CrymbleUI::App
    def handle_escape : Bool
        if @context_menu
            dismiss_context_menu
            return true
        end
        return true if super
        # A pending cell cut goes LAST, and passively (the Escape is not consumed): this runs before the
        # focused widget, so an Escape that widget will use - aborting an edit, closing a list - leaves the
        # cut alone; a further Escape then ends it.
        cancel_cut unless CrymbleUI::Widget.focus_manager?.try(&.focused_widget).try(&.consumes_escape?)
        false
    end

    private def dismiss_context_menu
        @context_menu = nil
        if popup = @context_menu_popup
            find_window.try &.remove_overlay(popup)
            @context_menu_popup = nil
        end
        request_rebuild
    end

    private def find_window : CrymbleUI::Window?
        root = @root
        root.is_a?(CrymbleUI::Window) ? root : nil
    end

    private def make_vhtree_right_click_handler(shape : ShapeState, node : Interface::GUI::VHTreeAdapter) : Proc(CrymbleUI::Vec2, Nil)
        captured_shape = shape
        captured_node = node
        ->(pos : CrymbleUI::Vec2) {
            if captured_node.is_a?(SimpleVHTreeAdapter)
                adapter = captured_node.as(SimpleVHTreeAdapter)
                display = adapter.get_display_texts[1]? || "?"
                if adapter.is_table? && (tlid = adapter.table_lid)
                    show_table_context_menu(captured_shape, adapter, tlid, display, pos)
                elsif !adapter.is_pseudo_field? && (flid = adapter.field_lid)
                    show_field_context_menu(captured_shape, adapter, flid, display, pos)
                end
            end
            nil
        }
    end

    # === Context Menu Helpers ===

    private def show_table_context_menu(shape : ShapeState, node : Interface::GUI::VHTreeAdapter, table_lid : TableLID, table_name : String, pos : CrymbleUI::Vec2 = CrymbleUI::Vec2.new(300.0, 300.0)) : Nil
        items = [
            CtxItem.new("rename_table", "Rename table '#{table_name}'...", nil, true, ->() {
                # Prefill = the RAW stored name (an un-named table prefills an EMPTY box, not the
                # "(unnamed)" placeholder the menu label shows).
                raw = shape.persistency.with_context(shape.context) { shape.persistency.get_value(MetaFieldLIDs::Names, table_lid) }
                dialog = Dialogs::Creator.new("Rename table", prefill: raw.is_a?(String) ? raw : "") do |name|
                    shape.persistency.with_context(shape.context) do
                        shape.persistency.set_value(MetaFieldLIDs::Names, table_lid, name)
                    end
                    shape.update(true)
                    request_rebuild
                end
                add_dialog(dialog)
            }),
            CtxItem.new("delete_table", "Delete table '#{table_name}'", nil, true, ->() {
                ask("Delete table '#{table_name}'?") do
                    next unless still_there?(shape, "Table '#{table_name}'", "nothing was deleted") {
                        shape.persistency.get_record_lids(MetaFieldLIDs::TableLastTable).includes?(table_lid)
                    }
                    shape.persistency.with_context(shape.context) do
                        shape.persistency.remove_table(table_lid)
                    end
                    shape.update(true)
                    request_rebuild
                end
            }),
            # The configurator is where a field is acted on, so it can be added there too - the same dialog as the
            # Perspective's "...". The dialog is not modal: its table is looked up again (its row's key, and the same
            # table there) on Ok, and a Shape that no longer shows it - closed, or switched to another table - adds nothing.
            CtxItem.new("add_field", "Add field to '#{table_name}'...", nil, true, ->() {
                key = node.key
                dialog = Dialogs::AddField.new("Add new field to '#{table_name}'", shape.persistency, shape.context) do |name, ref_field_lid|
                    # The key is the row's path from the Shape's table - empty for that table itself, whichever it is.
                    if @shapes.includes?(shape) && (table_node = shape.configurator_node(key)) && table_node.table_lid == table_lid
                        table_node.add_field(name, ref_field_lid)
                        shape.update(true)
                    else
                        set_statusbar_warning("'#{table_name}' is no longer in that Shape - no field was added")
                    end
                    request_rebuild
                end
                add_dialog(dialog)
            }),
            CtxItem.new("associate_fields", "Associate / dissociate fields...", nil, true, ->() {
                if configurator = shape.configurator_ref
                    dialog = Dialogs::DisAssociateFields.new("Associate / Dissociate fields", configurator, shape.context, table_lid)
                    add_dialog(dialog)
                end
            }),
        ]
        @context_menu = {pos.x, pos.y, "Table context menu", items}
        request_rebuild
    end

    private def show_field_context_menu(shape : ShapeState, node : Interface::GUI::VHTreeAdapter, field_lid : FieldLID, field_name : String, pos : CrymbleUI::Vec2 = CrymbleUI::Vec2.new(300.0, 300.0)) : Nil
        is_reference = !shape.persistency.get_outward_reference(field_lid).nil?
        # The field's own table: a field row's value is the field, and its table_lid cannot tell (TableLID and FieldLID are
        # both Int64) - it would hand back the field.
        table_lid = shape.persistency.with_context(shape.context) { shape.persistency.get_table_lid(field_lid).not_nil! }
        table_name = shape.persistency.with_context(shape.context) { shape.persistency.display_name(table_lid) }
        items = [
            CtxItem.new("rename_field", "Rename field '#{field_name}'...", nil, true, ->() {
                # Prefill = the RAW stored name (see the table's rename above).
                raw = shape.persistency.with_context(shape.context) { shape.persistency.get_value(MetaFieldLIDs::Names, field_lid) }
                dialog = Dialogs::Creator.new("Rename field", prefill: raw.is_a?(String) ? raw : "") do |name|
                    shape.persistency.with_context(shape.context) do
                        shape.persistency.set_value(MetaFieldLIDs::Names, field_lid, name)
                    end
                    shape.update(true)
                    request_rebuild
                end
                add_dialog(dialog)
            }),
            CtxItem.new("delete_field", "Delete field '#{field_name}'", nil, true, ->() {
                ask("Delete field '#{field_name}' of '#{table_name}'?") do
                    what = "Field '#{field_name}' of '#{table_name}'"
                    next unless still_there?(shape, what, "nothing was deleted") { !shape.persistency.get_table_lid(field_lid).nil? }
                    shape.persistency.with_context(shape.context) do
                        shape.persistency.remove_field(shape.persistency.get_table_lid(field_lid).not_nil!, field_lid) # just checked
                    end
                    shape.update(true)
                    request_rebuild
                end
            }),
            CtxItem.new("factor_out", "Factor out reference / link...", nil, !is_reference, ->() {
                dialog = Dialogs::FactorOut.new("Factoring out / linking '#{field_name}'", shape.persistency, shape.context, field_lid) do |target_table_lid, target_field_lid|
                    # The dialog waits, so its field may have gone or been factored out since. Its target cannot: one deleted
                    # or made a reference meanwhile leaves the pickers, so Ok is greyed and accept does nothing.
                    what = "Field '#{field_name}' of '#{table_name}'"
                    next unless still_there?(shape, what, "nothing was factored out") { shape.persistency.get_table_lid(field_lid) == table_lid }
                    next unless still_there?(shape, what, "nothing was factored out", gone: "is a reference now") {
                        shape.persistency.get_outward_reference(field_lid).nil?
                    }
                    ambiguous = shape.persistency.factor_out_reference(table_lid, field_lid, target_table_lid, target_field_lid)
                    if ambiguous
                        set_statusbar_info("Attention: referenced cells not always unique")
                    end
                    shape.update(true)
                    request_rebuild
                end
                add_dialog(dialog)
            }),
            CtxItem.new("factor_in", "Factor in reference / unlink", nil, is_reference, ->() {
                shape.persistency.with_context(shape.context) do
                    tlid = shape.persistency.get_table_lid(field_lid).not_nil!
                    shape.persistency.factor_in_reference(tlid, field_lid)
                end
                shape.update(true)
                request_rebuild
            }),
        ]
        @context_menu = {pos.x, pos.y, "Field context menu", items}
        request_rebuild
    end

    private def show_cell_context_menu(shape : ShapeState, pos : CrymbleUI::Vec2) : Nil
        adapter = shape.matrix_adapter
        return unless adapter
        vm = adapter.virtual_matrix
        return unless vm
        rc = vm.point_to_cell(pos) || vm.cursor_rc
        has_content = adapter.cell_has_content?(rc[0], rc[1])
        items = Array(CtxItem).new

        items << CtxItem.new("set_undefined", "Set to undefined/empty", "Ctrl+U", true, ->() {
            adapter.cell_set_undefined({rc[0], rc[1]})
            shape.update(true)
            request_rebuild
        })
        items << CtxItem.new("set_true", "Set to true", "Ctrl+T", true, ->() {
            adapter.cell_assign({rc[0], rc[1]}, true)
            shape.update(true)
            request_rebuild
        })
        items << CtxItem.new("cut_cell", "Cut cell", "Ctrl+X", has_content, ->() {
            arm_cut(shape, rc)
        })
        items << CtxItem.new("paste_cell", "Paste cell", "Ctrl+V", !live_cut!(shape).nil?, ->() {
            paste_cut(shape, rc)
        })
        items << CtxItem.new("insert_records", "Insert record(s)", "Ins", true, ->() {
            adapter.cell_insert({rc[0], rc[1]})
            shape.update(true)
            request_rebuild
        })
        items << CtxItem.new("delete_records", "Delete record(s)", "Del", true, ->() {
            adapter.cell_delete({rc[0], rc[1]})
            shape.update(true)
            request_rebuild
        })
        items << CtxItem.new("field_names_from_record", "Take field names from record", nil, true, ->() {
            adapter.cell_transform_to_name({rc[0], rc[1]})
            shape.update(true)
            request_rebuild
        })

        @context_menu = {pos.x, pos.y, "Cell context menu", items}
        request_rebuild
    end

    # === VHTree Drag-and-Drop ===

    private def handle_vhtree_drop(shape : ShapeState, data : CrymbleUI::DragData, to_node : Interface::GUI::VHTreeAdapter, pos : CrymbleUI::Vec2 = CrymbleUI::Vec2.new(300.0, 300.0)) : Nil
        return unless data.is_a?(VHTreeDragData)
        from_adapter = data.adapter
        to_adapter = to_node.as(SimpleVHTreeAdapter)
        move = to_adapter.calc_move_info(from_adapter)
        return unless move

        if move[0] == :internal
            items = [
                CtxItem.new("move_field", "Move field", nil, true, ->() {
                    execute_vhtree_move(shape, from_adapter, {:internal_move} + move[1..])
                }),
                CtxItem.new("merge_fields", "Merge fields", nil, true, ->() {
                    execute_vhtree_move(shape, from_adapter, {:internal_merge} + move[1..])
                }),
            ]
            @context_menu = {pos.x, pos.y, "Move or Merge", items}
            @context_menu_fresh = true
            request_rebuild
        else
            execute_vhtree_move(shape, from_adapter, move)
        end
    end

    private def execute_vhtree_move(shape : ShapeState, from_adapter : SimpleVHTreeAdapter, move : {Symbol, TableLID, FieldLID, TableLID, FieldLID, Table::VirtualTable::Tree}) : Nil
        persistency = shape.persistency
        # v1 parity (dropped in the CrymbleUI port 70be1d0): keep a moved field
        # VISIBLE in the target Shape when the source field was visible AND the
        # target table is expanded — mirrors v1's check_move. (Without this the
        # newly-created field defaults hidden.)
        reveal = from_adapter.is_selected? && !!shape.configurator_ref.try(&.is_expanded?(move[5]))
        persistency.with_context(shape.context) do
            case move[0]
            when :internal_move
                persistency.move_field(move[1], move[2], move[4])
            when :internal_merge
                persistency.merge_fields(move[1], move[2], move[4])
            when :inwards
                field_lid = persistency.move_field_inwards(move[1], move[2], move[3], move[4])
                if persistency.get_field(move[4]).empty?
                    persistency.remove_field(move[3], move[4])
                else
                    move_field_name = persistency.display_name(move[4]) # blank -> "(unnamed)"
                    set_statusbar_info("Original field '#{move_field_name}' has unused values - not deleting it")
                end
                shape.configurator_ref.try(&.toggle_select(move[5][field_lid])) if reveal
            when :outwards
                field_lid = persistency.move_field_outwards(move[1], move[2], move[3], move[4])
                shape.configurator_ref.try(&.toggle_select(move[5][field_lid])) if reveal
            end
        end
        shape.update(true)
        request_rebuild
    end
end
