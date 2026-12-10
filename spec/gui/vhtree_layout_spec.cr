require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "crymble-ui/testing/test_renderer"
require "./support/fixtures"

# The Configuration tree lays its rows out in columns, one per half-level: every row as wide as the widest row's
# NATURAL width, the next column a fixed gap to the right. A linked table's column therefore starts right beside
# the first column, inside the panel, and its rows take real clicks - at the panel's opened width and after the
# user narrows the panel to its floor by its edge. TestFont, so text has width.

private DOC = <<-EOT
    Cities
    City | Country
    Rome | Italy
    Oslo | Norway

    People
    Name | Home_City
    Al | Rome
    Bo | Oslo
    EOT

# `tab`: the Config tab (View > one page off), where the tree sits in the tab's scroll view; else the one page
private def configured(tab : Bool = false) : {EmbraceApp, CrymbleUI::Testing::TestRenderer, ShapeState}
    app = Fixtures.app(DOC, open: "People")[0]
    renderer = Fixtures.renderer(app)
    shape = app.shapes.first
    if tab
        app.find("mi_view_one_page").not_nil!.as(CrymbleUI::MenuItem).trigger_click # View > one page off: every section open in the tab
        renderer.settle_rendering(app)
        Fixtures.click(app, "shape_tabs_#{shape.id}_tab_1")
    else
        Fixtures.click(app, "config_#{shape.id}") # the section starts collapsed (a click on its header)
    end
    renderer.settle_rendering(app)
    # The setup opens the linked column by its buttons without a hit test: where that column lies is what the
    # examples check, so the setup must not depend on it (only the examples' clicks are hit-tested).
    home = Fixtures.tree_rows(shape).find { |n, l| l == 1 && n.get_display_texts.join.includes?("Home") && n.is_expandable? }
    press(app, renderer, "cfg_links_#{shape.id}_#{home.not_nil![0].key}") # the reference opens the linked table's column
    Fixtures.tree_rows(shape).select { |n, l| l >= 2 && n.is_table? && n.is_expandable? }.each do |n, _|
        press(app, renderer, "cfg_links_#{shape.id}_#{n.key}") # ...and that table its fields (its links postfix)
    end
    # coverage: the linked column holds a field a click can select
    Fixtures.tree_rows(shape).any? { |n, l| l // 2 == 1 && !n.is_table? && n.is_selectable? }.should be_true
    {app, renderer, shape}
end

private def press(app : EmbraceApp, renderer : CrymbleUI::Testing::TestRenderer, id : String) : Nil
    (app.find(id) || raise "no widget #{id}").as(CrymbleUI::Button).trigger_click
    renderer.settle_rendering(app)
end

private def panel_bounds(app : EmbraceApp, shape : ShapeState) : CrymbleUI::Rect
    (app.find(shape.id) || raise "no panel").viewport_bounds
end

# The user drags the panel's right edge far to the left: the panel stops at its floor.
private def narrow_to_floor(app : EmbraceApp, renderer : CrymbleUI::Testing::TestRenderer, shape : ShapeState) : Nil
    before = panel_bounds(app, shape)
    y = before.y + 40.0
    press = CrymbleUI::Vec2.new(before.right - 4.0, y)
    panel = (app.find(shape.id) || raise "no panel").as(CrymbleUI::WindowPanel)
    panel.get_resize_edge(press).should eq(CrymbleUI::ResizeEdge::Right) # the press is on the resize edge
    app.handle_mouse_down(CrymbleUI::Vec2.new(before.right - 4.0, y))
    renderer.settle_rendering(app)
    app.handle_mouse_move(CrymbleUI::Vec2.new(before.x + 20.0, y))
    renderer.settle_rendering(app)
    app.handle_mouse_up(CrymbleUI::Vec2.new(before.x + 20.0, y))
    renderer.settle_rendering(app)
    after = panel_bounds(app, shape)
    after.width.should be < before.width # coverage: the drag narrowed the panel...
    after.right.should be > before.x + 20.0 + CrymbleUI::WindowPanel::RESIZE_HANDLE_SIZE # ...and its floor stopped it short of the cursor
end

private def row(app : EmbraceApp, shape : ShapeState, node : Interface::GUI::VHTreeAdapter) : CrymbleUI::Widget
    app.find("cfg_dz_#{shape.id}_#{node.key}") || raise "no row for #{node.get_display_texts.join}"
end

private def name_button(app : EmbraceApp, shape : ShapeState, node : Interface::GUI::VHTreeAdapter) : CrymbleUI::Button
    (app.find("cfg_name_#{shape.id}_#{node.key}") || raise "no name for #{node.get_display_texts.join}").as(CrymbleUI::Button)
end

# The width a row's name button gets beyond its text and padding: the name is the row's one Expanded child, so it
# takes all of the row's extra width. Geometry and the font only - no widget measure.
private def slack(button : CrymbleUI::Button) : Float64
    text = CrymbleUI::Widget.measure_text(button.display_text, button.font_size).width
    CrymbleUI::Layout.on_grid(button.viewport_bounds.width) - CrymbleUI::Layout.on_grid(text + 2 * button.padding)
end

private def columns_fit(app : EmbraceApp, shape : ShapeState) : Nil
    nodes = Fixtures.tree_rows(shape)
    rows = nodes.map { |n, l| {row(app, shape, n), l // 2} }
    rows.map(&.[1]).uniq.size.should eq(2) # coverage: the linked table has its own column

    widths = rows.map { |r, _| r.viewport_bounds.width }.uniq
    widths.size.should eq(1) # uniform rows
    width = widths.first

    # As wide as the widest row needs, no wider: every name fits (slack >= 0) and the widest row's name has no
    # more than the row width's rounding up to a whole pixel to spare.
    slacks = nodes.map { |n, _| slack(name_button(app, shape, n)) }
    slacks.min.should be >= 0.0
    slacks.min.should be < 1.0

    height = rows.first[0].viewport_bounds.height
    x0 = rows.select { |_, c| c == 0 }.map { |r, _| r.viewport_bounds.x }.uniq
    x1 = rows.select { |_, c| c == 1 }.map { |r, _| r.viewport_bounds.x }.uniq
    x0.size.should eq(1)
    x1.size.should eq(1)
    (x1.first - x0.first).should eq(width + VHTreeLayout::SPACE_H * height)

    panel = panel_bounds(app, shape)
    rows.each do |r, _|
        b = r.viewport_bounds
        (b.x >= panel.x && b.right <= panel.right).should be_true
    end
end

private def linked_column_takes_click(app : EmbraceApp, renderer : CrymbleUI::Testing::TestRenderer,
                                      shape : ShapeState) : Nil
    linked = Fixtures.tree_rows(shape).find { |n, l| l // 2 == 1 && !n.is_table? && n.is_selectable? }
    node = (linked || raise "no selectable field in the linked column")[0]
    before = node.is_selected?
    Fixtures.click(app, "cfg_name_#{shape.id}_#{node.key}")
    renderer.settle_rendering(app)

    after = Fixtures.tree_rows(shape).find { |n, _| n.key == node.key }.not_nil![0].is_selected?
    after.should_not eq(before)
end

# Every row's name sits level with its checkbox: a row centres each child in its tallest one, the Expanded name too
private def names_level(app : EmbraceApp, shape : ShapeState) : Nil
    centre = ->(w : CrymbleUI::Widget) { b = w.viewport_bounds; b.y + b.height / 2 }
    nodes = Fixtures.tree_rows(shape)
    nodes.size.should be > 1
    nodes.each do |n, _|
        name = name_button(app, shape, n)
        box = app.find(name.id.not_nil!.sub("cfg_name_", "cfg_sel_")) || raise "no checkbox for #{n.get_display_texts.join}"
        (name.viewport_bounds.height < box.viewport_bounds.height).should be_true # coverage: the name is the shorter
        (centre.call(name) - centre.call(box)).abs.should be <= 1.0 / 512
    end
end

describe "the Configuration tree's columns" do
    original_font = CrymbleUI::Widget.font
    before_each { CrymbleUI::Widget.font = CrymbleUI::Testing::TestFont.new }
    after_each { CrymbleUI::Widget.font = original_font }

    it "puts every column beside the previous one, its rows as wide as the widest row, inside the panel" do
        app, _, shape = configured
        columns_fit(app, shape)
    end

    it "takes a real click on a row of the linked table's column" do
        app, renderer, shape = configured
        linked_column_takes_click(app, renderer, shape)
    end

    it "keeps both at the panel's floor width, after the user narrows the panel by its edge" do
        app, renderer, shape = configured
        narrow_to_floor(app, renderer, shape)
        columns_fit(app, shape)
        linked_column_takes_click(app, renderer, shape)
    end

    it "does the same in the Config tab" do
        app, renderer, shape = configured(tab: true)
        columns_fit(app, shape)
        linked_column_takes_click(app, renderer, shape)
    end

    it "sets every row's name level with its checkbox, one page and Config tab" do
        {false, true}.each do |tab|
            app, _, shape = configured(tab: tab)
            names_level(app, shape)
        end
    end
end
