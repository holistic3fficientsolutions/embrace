require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "../../src/constants"
require "crymble-ui/testing/test_renderer"
require "./support/fixtures"

include Persistency

# Integration guard for the tester bug: load demo, collapse the Perspective section, expand it again
# → only the Rank column shows, the rest of the body is blank. Root cause + unit guard live in
# crymbleui (spec/rendering/matrix_viewport_stale_after_reexpand_spec.cr): a TreeNode collapse zeros
# the matrix cells' bounds directly, and update_visible_cells' early-exit left them at 0×0 on re-expand
# → the zero-size collect guard dropped the whole body. On the texture path asserted via the
# render-DISPOSITION oracle (a dropped cell has a nil disposition), not pixels — the headless backend
# RETAINS a texture-path layer's pixels where a real SFML RenderTexture goes blank, so a pixel assertion is a
# false green there. A VirtualMatrix's content layer repaints damage: it records no dispositions, and a dropped
# cell's pixels are repainted as background (it left the record), so its pixels against a fresh render are the oracle.

private def make_demo_app : EmbraceApp
  Fixtures.app(<<-EOT, open: "Allocations", title: "Shape")[0]
      Cities
      City | Country
      Arizona | USA
      Boston | USA
      Mordor | Middle-earth
      Shire | Middle-earth

      Persons
      Person | City_City
      Alan | Boston
      Melanie | Arizona
      Sauron | Mordor
      Samwise | Shire

      Times
      Time
      Former
      Present
      Future

      Projects
      Project
      Law
      Peace
      Survival

      Allocations
      Person_Person | Time_Time | Project_Project | Allocation
      Alan | Present | Law | 100
      Sauron | Former | Peace | 100
      Samwise | Former | Peace | 100
      Melanie | Future | Survival | 100
  EOT
end

describe "Perspective survives collapse + re-expand of its section" do
  it "re-paints the body cells after collapsing and re-expanding the Perspective" do
    app = make_demo_app
    renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
    renderer.settle_rendering(app)
    shape = app.shapes.first
    m_id = "matrix_#{shape.id}"
    vm = shape.matrix_adapter.not_nil!.virtual_matrix.not_nil!

    # Collapse + re-expand is layout-only (toggle → mark_needs_layout); render_frame (NOT
    # request_rebuild, which recreates the matrix and masks the bug) applies it via the real pipeline.
    app.find(m_id).not_nil!.as(CrymbleUI::TreeNode).toggle # collapse (zeros the cells)
    renderer.render_frame(app)
    app.find(m_id).not_nil!.as(CrymbleUI::TreeNode).toggle # re-expand
    renderer.render_frame(app)

    # The visible body cells (non-Rank) must be PAINTED in the re-expand frame: the matrix shows what a fresh build
    # of the same app shows. Before the fix they were dropped (a blank body, only Rank surviving).
    body = vm.active_cells.select { |k, _| k[1] >= 1 }.values
    body.should_not be_empty
    fresh = make_demo_app
    fresh_renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
    fresh_renderer.settle_rendering(fresh)
    at = vm.absolute_bounds # the matrix's own rect (a caret blinking elsewhere is not this spec's)
    x, y, w, h = at.x.to_i, at.y.to_i, at.width.to_i, at.height.to_i
    shown = renderer.backend.capture_region_pixels(x, y, w, h)
    shown.uniq.size.should be > 2 # instrument: the rect shows a painted grid (cells, lines, text), not one fill
    shown.zip(fresh_renderer.backend.capture_region_pixels(x, y, w, h)).count { |(a, b)| a != b }.should eq 0
  end
end
