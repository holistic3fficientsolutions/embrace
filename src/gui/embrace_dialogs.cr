# SPDX-FileCopyrightText: 2026 Wolfgang Mayerle <wolfgang.mayerle@h3o.de>
# SPDX-License-Identifier: AGPL-3.0-only

# Dialog builder methods for EmbraceApp
# Extracted from embrace.cr for maintainability

class EmbraceApp < CrymbleUI::App
    # A dialog's window, at its place (dialog_origin), its content the block's: its X and Escape close it. Escape is
    # the window's shortcut - its panel holds the keyboard whenever one of its widgets does (crymbleui: the panel in
    # front holds the keyboard), so it closes the dialog from any of them and never reaches a field.
    private def dialog_panel(dialog : Dialogs::Base, width : Float64, height : Float64, &) : CrymbleUI::WindowPanel
        window_panel(dialog.title, **dialog_origin(dialog), width: width, height: height, id: dialog.id) do
            on_closed { dialog.close; request_rebuild }
            register_shortcut("Escape") { dialog.close; request_rebuild }
            yield
        end
    end

    # A dialog's row: its label, then what the block builds - a field, a list.
    private def labelled(label : String, &content : -> Nil) : Nil
        hstack(spacing: 5.0) do
            text(label)
            content.call
        end
    end

    # A dialog's text field, in a row after its label; the dialog's first one takes the keyboard when it opens
    # (focus_once). Enter in it presses the dialog's Ok. These dialogs answer Enter by the field, not by a panel
    # shortcut: a panel's Enter would come before Add field's reference lists, which open on Enter (crymbleui
    # KeyboardDispatch: panel shortcuts before the widget).
    private def labelled_input(dialog : Dialogs::Creator | Dialogs::AddField | Dialogs::ImportTable, label : String,
                               value : CrymbleUI::Source(String), part : String, width : Float64 = 250.0) : Nil
        labelled(label) do
            dialog.focus_once(text_input(bind: value, id: "#{dialog.id}_#{part}", width: width,
                on_event: ->(_value : String, ev : CrymbleUI::TextInputEvent) { press_ok(dialog) if ev.submit?; nil }))
        end
    end

    private def ok_id(dialog : Dialogs::WithOk) : String
        "#{dialog.id}_ok"
    end

    # Every dialog's Ok, built here only: press_ok finds it by this id.
    private def ok_button(dialog : Dialogs::WithOk) : CrymbleUI::Button
        button("Ok", id: ok_id(dialog)) { dialog.accept; request_rebuild }
    end

    # Ok and Cancel, in the row the caller opened; the Ok, for a caller that greys it.
    private def ok_cancel(dialog : Dialogs::WithOk) : CrymbleUI::Button
        ok = ok_button(dialog)
        button("Cancel", id: "#{dialog.id}_cancel") { dialog.close; request_rebuild }
        ok
    end

    # Enter answering a dialog is a press of its Ok - so it does what Ok does, and nothing while Ok is greyed. The Ok
    # of the live tree, found at the press: a rebuild replaces the button.
    private def press_ok(dialog : Dialogs::WithOk) : Nil
        (find(ok_id(dialog)) || raise "#{dialog.id} has no Ok").as(CrymbleUI::Button).trigger_click
    end

    # Put a question to the user: Ok runs `action`, as things stand when it is pressed (see Dialogs::Decider).
    private def ask(message : String, &action : -> Nil) : Nil
        add_dialog(Dialogs::Decider.new(message, &action))
    end

    # Add dialog, or bring the one with its id to the front if that is open. A new one is placed one step past the
    # open dialogs (the first place when none is open), so it lies off their title bars (Dialogs::Hosted).
    private def add_dialog(dialog : Dialogs::Hosted) : Nil
        open_dialogs = @dialogs.select(&.open?)
        if existing = open_dialogs.find { |d| d.id == dialog.id }
            find(existing.id).try(&.as?(CrymbleUI::WindowPanel)).try(&.bring_to_front)
        else
            dialog.place(open_dialogs.max_of?(&.slot).try(&.succ) || 0)
            @dialogs << dialog
        end
        request_rebuild
    end

    # Where a dialog opens: one step right and down per place (add_dialog), so the top of the title bar of each dialog
    # behind it shows. Eight steps, then the first place again.
    private def dialog_origin(dialog : Dialogs::Hosted) : {x: Float64, y: Float64}
        step = 24.0 * (dialog.slot % 8)
        {x: 250.0 + step, y: 200.0 + step}
    end

    # The check of an Ok that waited - nothing is modal, so its target can be gone by now: true when `present` holds,
    # read in the Shape's context, in the open document; else the status bar says "<what> <gone> - <nothing_done>"
    # ("is no longer there", unless the target changed rather than vanished), and nothing is done.
    private def still_there?(shape : ShapeState, what : String, nothing_done : String,
                             gone : String = "is no longer there", &present : -> Bool) : Bool
        if !shape.persistency.same?(@persistency)
            set_statusbar_warning("#{what} was in a document no longer open - #{nothing_done}")
            false
        elsif !shape.persistency.with_context(shape.context) { yield }
            set_statusbar_warning("#{what} #{gone} - #{nothing_done}")
            false
        else
            true
        end
    end

    private def build_dialog(dialog : Dialogs::Hosted) : Nil
        case dialog
        when Dialogs::Decider
            build_decider_dialog(dialog)
        when Dialogs::Creator
            build_creator_dialog(dialog)
        when Dialogs::AddField
            build_addfield_dialog(dialog)
        when Dialogs::ImportTable
            build_import_table_dialog(dialog)
        when Dialogs::FactorOut
            build_factor_out_dialog(dialog)
        when Dialogs::FileBrowser
            file_dialog(dialog, **dialog_origin(dialog))
        when Dialogs::DisAssociateFields
            build_disassociate_dialog(dialog)
        end
    end

    private def build_decider_dialog(dialog : Dialogs::Decider) : Nil
        wp = dialog_panel(dialog, width: 500.0, height: 120.0) do
            register_shortcut("Enter") { press_ok(dialog) }
            hstack(spacing: 10.0, padding: 10.0) { ok_cancel(dialog) }
        end
        wp.title_bar_color = CrymbleUI::Theme.current["panel.title_bar_warning"]
        wp.background_color = CrymbleUI::Theme.current["panel.background_warning"]
    end

    private def build_creator_dialog(dialog : Dialogs::Creator) : Nil
        dialog_panel(dialog, width: 400.0, height: 150.0) do
            vstack(spacing: 10.0, padding: 10.0) do
                if old = dialog.prefill
                    hstack(spacing: 5.0) { text("Old name: #{old}") }
                end
                labelled_input(dialog, dialog.prefill ? "New name:" : "Name:", dialog.name, "name")
                hstack(spacing: 10.0) { ok_cancel(dialog) }
            end
        end
    end

    private def build_addfield_dialog(dialog : Dialogs::AddField) : Nil
        dialog_panel(dialog, width: 450.0, height: 250.0) do
            vstack(spacing: 10.0, padding: 10.0) do
                labelled_input(dialog, "Field name:", dialog.name, "name")

                if !dialog.suppress_reference
                    # Reference table selection
                    dialog.persistency.with_context(dialog.context) do
                        table = dialog.persistency.get_table(MetaFieldLIDs::TableLastTable)
                        table.sort! { |x, y| x[2].as(String) <=> y[2].as(String) }
                        table_names = ["(no reference)"] + table.map { |row| dialog.persistency.display_name(row[0].as(Persistency::TableLID)) } # blank -> "(unnamed)"
                        table_lids = [nil.as(Persistency::TableLID?)] + table.map(&.[0].as(Persistency::TableLID?))
                        ref_table_idx = table_lids.index(dialog.ref_table_lid) || 0

                        labelled("References table:") do
                            combo_box(items: table_names, selected: ref_table_idx, width: 200.0, id: "#{dialog.id}_reftable") do |idx|
                                dialog.ref_table_lid = table_lids[idx]
                                if rtl = dialog.ref_table_lid
                                    field_lids = dialog.persistency.get_field_lids(rtl)
                                    dialog.ref_field_lid = field_lids.first? ? field_lids.first : nil
                                else
                                    dialog.ref_field_lid = nil
                                end
                                request_rebuild
                            end
                        end

                        if rtl = dialog.ref_table_lid
                            field_lids = dialog.persistency.get_field_lids(rtl)
                            field_names = field_lids.map { |fl| dialog.persistency.display_name(fl) } # blank -> "(unnamed)"
                            field_idx = dialog.ref_field_lid ? (field_lids.index(dialog.ref_field_lid) || 0) : 0

                            labelled("References field:") do
                                combo_box(items: field_names, selected: field_idx, width: 200.0, id: "#{dialog.id}_reffield") do |idx|
                                    dialog.ref_field_lid = field_lids[idx]
                                    request_rebuild
                                end
                            end
                        end
                    end
                end

                hstack(spacing: 10.0) { ok_cancel(dialog) }
            end
        end
    end

    private def build_import_table_dialog(dialog : Dialogs::ImportTable) : Nil
        dialog_panel(dialog, width: 450.0, height: 200.0) do
            vstack(spacing: 10.0, padding: 10.0) do
                labelled_input(dialog, "Filename:", dialog.filename, "file", width: 300.0)
                labelled_input(dialog, "Table name:", dialog.tablename, "table")
                hstack(spacing: 10.0) do
                    button("Browse...", id: "#{dialog.id}_browse") do
                        browser = file_browser("Select file", dialog.wildcard) do |path|
                            dialog.filename.set(path)
                            request_rebuild
                        end
                        add_dialog(browser)
                    end
                    ok_cancel(dialog)
                end
            end
        end
    end

    private def build_factor_out_dialog(dialog : Dialogs::FactorOut) : Nil
        dialog_panel(dialog, width: 450.0, height: 250.0) do
            register_shortcut("Enter") { press_ok(dialog) }
            vstack(spacing: 10.0, padding: 10.0) do
                # Re-target the field picker if the table selection changed.
                dialog.sync_field_picker!
                table_picker = dialog.table_picker
                field_picker = dialog.field_picker

                labelled("Target table:") do
                    combo_box(items: table_picker.names, selected: table_picker.lid_index, width: 200.0, id: "#{dialog.id}_table") do |idx|
                        table_picker.select_index(idx)
                        request_rebuild
                    end
                    if table_picker.allow_create?
                        button("Add table...", padding: 3.0, id: "#{dialog.id}_addtable") do
                            creator = Dialogs::Creator.new("Add table") do |name|
                                table_picker.add_table(name)
                                request_rebuild
                            end
                            add_dialog(creator)
                        end
                    end
                end

                labelled("Target field:") do
                    combo_box(items: field_picker.names, selected: field_picker.lid_index, width: 200.0, id: "#{dialog.id}_field") do |idx|
                        field_picker.select_index(idx)
                        request_rebuild
                    end
                    if field_picker.allow_create?
                        button("Add field...", padding: 3.0, id: "#{dialog.id}_addfield") do
                            creator = Dialogs::Creator.new("Add field") do |name|
                                field_picker.add_field(name)
                                request_rebuild
                            end
                            add_dialog(creator)
                        end
                    end
                end

                hstack(spacing: 10.0) { ok_cancel(dialog).enabled = dialog.ready? }
            end
        end
    end

    private def build_disassociate_dialog(dialog : Dialogs::DisAssociateFields) : Nil
        dialog_panel(dialog, width: 580.0, height: 400.0) do
            vstack(spacing: 10.0, padding: 10.0) do
                add_field_proc = ->(target : Symbol) {
                    table_name = dialog.configurator.persistency.display_name(dialog.table_lid) # blank -> "(unnamed)"
                    add_dlg = Dialogs::AddField.new("Add new field to '#{table_name}'",
                        dialog.configurator.persistency, dialog.context, suppress_reference: true) do |name, ref_field_lid|
                        new_lid = dialog.configurator.persistency.add_field(dialog.table_lid, name, ref_field_lid)
                        dialog.configurator.toggle_select(dialog.configurator.tree[new_lid])
                        if target == :mux
                            dialog.mux_field_lid = new_lid
                        else
                            dialog.value_field_lid = new_lid
                        end
                        dialog.refresh_fields
                    end
                    add_dialog(add_dlg)
                    nil
                }

                rows = Array(Array(CrymbleUI::Widget)).new
                lbl1 = CrymbleUI::Text.new("Classification field:")
                cb1 = CrymbleUI::ComboBox.new(items: dialog.picker_names, selected: dialog.mux_index,
                    width: 200.0, id: "#{dialog.id}_mux") do |idx, _|
                    dialog.select_mux(idx)
                    request_rebuild
                end
                btn1 = CrymbleUI::Button.new("Add field...", id: "#{dialog.id}_add_mux") { add_field_proc.call(:mux) }
                rows << [lbl1.as(CrymbleUI::Widget), cb1.as(CrymbleUI::Widget), btn1.as(CrymbleUI::Widget)]
                lbl2 = CrymbleUI::Text.new("Value field:")
                cb2 = CrymbleUI::ComboBox.new(items: dialog.picker_names, selected: dialog.value_index,
                    width: 200.0, id: "#{dialog.id}_value") do |idx, _|
                    dialog.select_value(idx)
                    request_rebuild
                end
                btn2 = CrymbleUI::Button.new("Add field...", id: "#{dialog.id}_add_value") { add_field_proc.call(:value) }
                rows << [lbl2.as(CrymbleUI::Widget), cb2.as(CrymbleUI::Widget), btn2.as(CrymbleUI::Widget)]

                widget(CrymbleUI::RecursiveGrid.new(content: rows, spacing: 5.0))

                text("Select fields to be transformed:")
                vstack(spacing: 2.0) do
                    dialog.field_lids.each_with_index do |lid, i|
                        disabled = (dialog.mux_field_lid == lid) || (dialog.value_field_lid == lid)
                        state = dialog.field_selected[i] ? CrymbleUI::CheckState::Checked : CrymbleUI::CheckState::Unchecked
                        cb = checkbox(dialog.field_names[i], state: state, id: "#{dialog.id}_cb_#{lid}") {
                            dialog.field_selected[i] = !dialog.field_selected[i]
                            request_rebuild
                        }
                        cb.enabled = !disabled
                    end
                end

                hstack(spacing: 10.0) do
                    b_ass = button("Associate fields!", id: "#{dialog.id}_associate") {
                        dialog.associate!
                        request_rebuild
                    }
                    b_ass.enabled = dialog.can_associate?

                    b_diss = button("Dissociate fields!", id: "#{dialog.id}_dissociate") {
                        dialog.dissociate!
                        request_rebuild
                    }
                    b_diss.enabled = dialog.can_dissociate?

                    button("Done", id: "#{dialog.id}_done") { dialog.close; request_rebuild }
                end
            end
        end
    end
end
