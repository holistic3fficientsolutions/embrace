require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "../../src/gui/cell"
require "../support/table_helpers"
require "../../src/constants"
require "crymble-ui/testing/test_renderer"
require "./support/fixtures"

include Persistency

# View > "(De-)Maximize" (^M) toggles the panel in front - through that panel's act, as the library's Ctrl+M does:
# a panel that does not act (disabled) does not maximize, whichever Shape's item asked.
describe "The Shape's (De-)Maximize item" do
    original_font = CrymbleUI::Widget.font
    before_each { CrymbleUI::Widget.font = CrymbleUI::Testing::TestFont.new }
    after_each { CrymbleUI::Widget.font = original_font }

    [true, false].each do |front_enabled|
        it "maximizes the front panel #{front_enabled ? "while it acts" : "never while it is disabled"}" do
            app = Fixtures.app(<<-EOT, shapes: 2)[0]
                Notes
                Name | Body
                Al | alpha
            EOT
            renderer = Fixtures.renderer(app)
            front = app.root.not_nil!.find_topmost_panel.not_nil!
            other = app.shapes.map { |s| app.find(s.id).not_nil!.as(CrymbleUI::WindowPanel) }.find! { |p| !p.same?(front) }
            other_shape = app.shapes.find! { |s| s.id == other.id }
            front.enabled = front_enabled
            renderer.settle_rendering(app)
            front.maximized.should be_false

            item = app.find("mi_maximize_#{other_shape.id}").not_nil!.as(CrymbleUI::MenuItem)
            item.acts?.should be_true # the asking item's own panel acts
            item.trigger_click
            renderer.settle_rendering(app)

            app.root.not_nil!.find_topmost_panel.should be(front)
            front.maximized.should eq(front_enabled)
        end
    end
end
