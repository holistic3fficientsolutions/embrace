require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"

# What each dialog shows, as built: its title, size and warning colours, its widgets in tree order - each one's kind,
# id, text and whether it acts, each stack's spacing and padding -, where the keyboard is when it opens, and that
# Escape and its X close it. One outline per dialog a user can open, and the information panel (nothing opens one
# today; it is put in the dialog list directly). A change to how a dialog is put together that a user could see
# changes its outline. No text width is asserted: headless text measures 0.

private PEOPLE = <<-EOT
    People
    Name | City
    Anna | Graz
    EOT

# One line per widget, indented by depth; the dialog's own id reads "D".
private def outline(widget : CrymbleUI::Widget, dialog_id : String, depth : Int32, lines : Array(String)) : Nil
    line = "#{"  " * depth}#{widget.class.name.split("::").last}"
    line += " #{widget.id.not_nil!.sub(dialog_id, "D")}" if widget.id
    case widget
    when CrymbleUI::Stack     then line += " spacing=#{widget.spacing} padding=#{widget.padding}"
    when CrymbleUI::Text      then line += " #{widget.text.inspect}"
    when CrymbleUI::Button    then line += " #{widget.text.inspect}"
    when CrymbleUI::Checkbox  then line += " #{widget.text.inspect}"
    when CrymbleUI::TextInput then line += " #{widget.value.inspect}"
    when CrymbleUI::ComboBox  then line += " #{widget.items.inspect}@#{widget.selected_index}"
    end
    line += " (inert)" unless widget.acts?
    lines << line
    return if widget.is_a?(CrymbleUI::Button | CrymbleUI::Checkbox | CrymbleUI::TextInput | CrymbleUI::ComboBox)
    widget.children.each { |child| outline(child, dialog_id, depth + 1, lines) }
end

private def panel_outline(ui : EmbraceUI, id : String) : String
    panel = ui.panel(id)
    theme = CrymbleUI::Theme.current
    warning = panel.title_bar_color == theme["panel.title_bar_warning"] && panel.background_color == theme["panel.background_warning"]
    lines = ["#{panel.title.inspect} #{panel.width}x#{panel.height}#{warning ? " warning" : ""}"]
    panel.children.each { |child| outline(child, id, 1, lines) }
    lines.join("\n")
end

private def kind(ui : EmbraceUI, kind : Symbol) : String
    id = ""
    ui.dialog(kind) { |d| id = d.id }
    id
end

# Each dialog, opened as a user opens it (the information panel excepted); its panel id.
private OPENERS = {
    "Add table" => ->(ui : EmbraceUI) {
        ui.click("addtable_#{ui.shape("People").id}")
        kind(ui, :create)
    },
    "Rename field" => ->(ui : EmbraceUI) {
        ui.right_click ui.configurator_field(ui.shape("People"), "People", "City")
        ui.context_menu :rename_field
        kind(ui, :rename)
    },
    "Rename table" => ->(ui : EmbraceUI) {
        ui.right_click ui.configurator_table(ui.shape("People"), "People")
        ui.context_menu :rename_table
        kind(ui, :rename)
    },
    "Add field" => ->(ui : EmbraceUI) {
        ui.click("mx_addf_dlg_#{ui.shape("People").id}")
        kind(ui, :add_field)
    },
    "Import" => ->(ui : EmbraceUI) {
        ui.shape_menu(ui.shape("People"), :import_xlsx)
        kind(ui, :import)
    },
    "Factor out" => ->(ui : EmbraceUI) {
        ui.right_click ui.configurator_field(ui.shape("People"), "People", "City")
        ui.context_menu :factor_out
        kind(ui, :factor_out)
    },
    "Delete question" => ->(ui : EmbraceUI) {
        ui.ask_delete_field(ui.shape("People"), "People", "City")
        ui.question("field 'City'").id.not_nil!
    },
    "Associate" => ->(ui : EmbraceUI) {
        ui.right_click ui.configurator_table(ui.shape("People"), "People")
        ui.context_menu :associate_fields
        ui.ui.only("disassociate_").id.not_nil!
    },
}

# The keyboard on opening, and the outline.
private EXPECTED = {
    "Add table" => {"D_name", <<-EOT},
        "Add table" 400.0x150.0
          Chrome D_chrome
          Content D_content
            VStack spacing=10.0 padding=10.0
              HStack spacing=5.0 padding=0.0
                Text "Name:"
                TextInput D_name ""
              HStack spacing=10.0 padding=0.0
                Button D_ok "Ok"
                Button D_cancel "Cancel"
        EOT
    "Rename field" => {"D_name", <<-EOT},
        "Rename field" 400.0x150.0
          Chrome D_chrome
          Content D_content
            VStack spacing=10.0 padding=10.0
              HStack spacing=5.0 padding=0.0
                Text "Old name: City"
              HStack spacing=5.0 padding=0.0
                Text "New name:"
                TextInput D_name "City"
              HStack spacing=10.0 padding=0.0
                Button D_ok "Ok"
                Button D_cancel "Cancel"
        EOT
    "Rename table" => {"D_name", <<-EOT},
        "Rename table" 400.0x150.0
          Chrome D_chrome
          Content D_content
            VStack spacing=10.0 padding=10.0
              HStack spacing=5.0 padding=0.0
                Text "Old name: People"
              HStack spacing=5.0 padding=0.0
                Text "New name:"
                TextInput D_name "People"
              HStack spacing=10.0 padding=0.0
                Button D_ok "Ok"
                Button D_cancel "Cancel"
        EOT
    "Add field" => {"D_name", <<-EOT},
        "Add new field" 450.0x250.0
          Chrome D_chrome
          Content D_content
            VStack spacing=10.0 padding=10.0
              HStack spacing=5.0 padding=0.0
                Text "Field name:"
                TextInput D_name ""
              HStack spacing=5.0 padding=0.0
                Text "References table:"
                ComboBox D_reftable ["(no reference)", "(unnamed)", "People"]@0
              HStack spacing=10.0 padding=0.0
                Button D_ok "Ok"
                Button D_cancel "Cancel"
        EOT
    "Import" => {"D_file", <<-EOT},
        "Import xlsx sheet as new table..." 450.0x200.0
          Chrome D_chrome
          Content D_content
            VStack spacing=10.0 padding=10.0
              HStack spacing=5.0 padding=0.0
                Text "Filename:"
                TextInput D_file ""
              HStack spacing=5.0 padding=0.0
                Text "Table name:"
                TextInput D_table "(new table)"
              HStack spacing=10.0 padding=0.0
                Button D_browse "Browse..."
                Button D_ok "Ok"
                Button D_cancel "Cancel"
        EOT
    "Factor out" => {"D_table", <<-EOT},
        "Factoring out / linking 'City'" 450.0x250.0
          Chrome D_chrome
          Content D_content
            VStack spacing=10.0 padding=10.0
              HStack spacing=5.0 padding=0.0
                Text "Target table:"
                ComboBox D_table ["(no table)", "(unnamed)", "People"]@0
                Button D_addtable "Add table..."
              HStack spacing=5.0 padding=0.0
                Text "Target field:"
                ComboBox D_field ["(no field)"]@0
              HStack spacing=10.0 padding=0.0
                Button D_ok "Ok" (inert)
                Button D_cancel "Cancel"
        EOT
    "Delete question" => {"D_ok", <<-EOT},
        "Delete field 'City' of 'People'?" 500.0x120.0 warning
          Chrome D_chrome
          Content D_content
            HStack spacing=10.0 padding=10.0
              Button D_ok "Ok"
              Button D_cancel "Cancel"
        EOT
    "Associate" => {"D_mux", <<-EOT},
        "Associate / Dissociate fields" 580.0x400.0
          Chrome D_chrome
          Content D_content
            VStack spacing=10.0 padding=10.0
              RecursiveGrid
                Text "Classification field:"
                ComboBox D_mux ["(no field)", "Name", "City"]@0
                Button D_add_mux "Add field..."
                Text "Value field:"
                ComboBox D_value ["(no field)", "Name", "City"]@0
                Button D_add_value "Add field..."
              Text "Select fields to be transformed:"
              VStack spacing=2.0 padding=0.0
                Checkbox D_cb_6 "Name"
                Checkbox D_cb_7 "City"
              HStack spacing=10.0 padding=0.0
                Button D_associate "Associate fields!" (inert)
                Button D_dissociate "Dissociate fields!" (inert)
                Button D_done "Done"
        EOT
}

describe "what a dialog shows" do
    OPENERS.each do |name, open|
        it "#{name}: its outline, and the keyboard where it was when it opened" do
            ui = EmbraceUI.tables(PEOPLE)
            id = open.call(ui)
            focus, expected = EXPECTED[name]
            ui.ui.focused_id.try(&.sub(id, "D")).should eq(focus)
            panel_outline(ui, id).should eq(expected)
        end

        it "#{name}: Escape closes it, and so does its X" do
            ui = EmbraceUI.tables(PEOPLE)
            id = open.call(ui)
            ui.ui.press("Escape")
            ui.ui.present?(id).should be_false
            id = open.call(ui)
            ui.ui.close_panel(id)
            ui.ui.present?(id).should be_false
            ui.renderer.exceptions_caught.should eq 0
        end
    end
end
