require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"

# A reference cell by keyboard, on the demo document: Enter opens its list of the referenced records, Down and
# Enter pick the next one. (The web build once crashed right here - a wrong layout number truncated the cell's copy
# the list is built from; that is crymble-ui's tools/wasm check and web/smoke.mjs's to catch, natively this flow
# has no such number to get wrong.)
describe "a reference cell by keyboard" do
  it "opens its list on Enter, and Down + Enter picks the next record" do
    ui = EmbraceUI.start
    ui.menu :file_new_demo
    grid = ui.grid(ui.shape("Allocations"))
    ui.ui.cell_text(grid, 0, 1).should eq "Alan"

    ui.ui.focus_cell(grid, 0, 1)
    ui.press "Enter"
    ui.press "Down"
    ui.press "Enter"

    ui.ui.cell_text(grid, 0, 1).should eq "Amanita" # the record after Alan in the list
  end
end
