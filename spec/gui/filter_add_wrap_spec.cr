require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "crymble-ui/testing/test_renderer"
require "./support/fixtures"

# Every control row of the Shape panel wraps: a flow, its label first, so it never widens the panel past its widest
# unbreakable item (a control, or a glued group such as History's "< 1/5 >"). The Filter section's "Add filter:" row
# holds one button per column: however many columns a Shape has, every one of them must be on screen and take a real
# click (hit test included) - in the one-page layout, in the Config tab, and after the user narrows the panel. In a
# window narrower than the panel's old floor, every control of every row lies inside the panel. TestFont, so a
# button is as wide as its name: 40 of them are far wider than the window, the case the row has to survive.

private COLUMNS = 40

private def wide_text(columns : Int32) : String
    names = (1..columns).map { |i| "Column%02d" % i }
    records = (1..3).map { |r| (1..columns).map { |i| "v#{r}_#{i}" }.join(" | ") }
    (["Wide", names.join(" | ")] + records).join("\n")
end

private def wide_app(columns : Int32 = COLUMNS, width : Int32 = 1200) : {EmbraceApp, CrymbleUI::Testing::TestRenderer, ShapeState}
    app = Fixtures.app(wide_text(columns))[0]
    renderer = Fixtures.renderer(app, width, 800)
    {app, renderer, app.shapes.first}
end

# A section of the one page opened by a real click on its header (each starts collapsed but Table selection)
private def open_section(app : EmbraceApp, renderer, id : String) : Nil
    Fixtures.click(app, id)
    renderer.settle_rendering(app)
    app.find(id).not_nil!.as(CrymbleUI::TreeNode).expanded.should be_true
end

private def open_filter(app : EmbraceApp, renderer, shape : ShapeState) : Nil
    open_section(app, renderer, "filter_#{shape.id}")
end

private def to_config_tab(app : EmbraceApp, renderer, shape : ShapeState) : Nil
    app.find("mi_view_one_page").not_nil!.as(CrymbleUI::MenuItem).trigger_click
    renderer.settle_rendering(app)
    app.find("shape_tabs_#{shape.id}_tab_1").not_nil!.as(CrymbleUI::TabHeader).trigger_click
    renderer.settle_rendering(app)
end

# The Config tab's scroll view while its tab is the one shown (an inactive page is laid out empty)
private def config_scroll(app : EmbraceApp, shape : ShapeState) : CrymbleUI::ScrollView?
    app.find("shape_config_scroll_#{shape.id}").as?(CrymbleUI::ScrollView).try { |s| s unless s.viewport_bounds.width == 0.0 }
end

# The columns the row offers a button for, by index.
private def offered(app : EmbraceApp, shape : ShapeState) : Array(Int32)
    shape.column_names.each_index.select { |i| app.find("filter_add_#{shape.column_id(i)}_#{shape.id}") }.to_a
end

private def add_button(app : EmbraceApp, shape : ShapeState, column : Int32) : CrymbleUI::Widget
    app.find("filter_add_#{shape.column_id(column)}_#{shape.id}") || raise "no Add filter button for column #{column}"
end

private def panel_bounds(app : EmbraceApp, shape : ShapeState) : CrymbleUI::Rect
    (app.find(shape.id) || raise "no panel").viewport_bounds
end

private def intersect(a : CrymbleUI::Rect, b : CrymbleUI::Rect) : CrymbleUI::Rect
    x = {a.x, b.x}.max
    y = {a.y, b.y}.max
    CrymbleUI::Rect.new(x, y, {a.right, b.right}.min - x, {a.bottom, b.bottom}.min - y)
end

# What the user sees of the panel: the panel within the window, and within the Config tab's scroll viewport there
private def visible(app : EmbraceApp, renderer, shape : ShapeState) : CrymbleUI::Rect
    seen = intersect(panel_bounds(app, shape), app.root.not_nil!.viewport_bounds) # the window
    (scroll = config_scroll(app, shape)) ? intersect(seen, scroll.viewport_bounds) : seen
end

private def inside?(r : CrymbleUI::Rect, b : CrymbleUI::Rect) : Bool
    b.x >= r.x && b.right <= r.right && b.y >= r.y && b.bottom <= r.bottom
end

private def across_inside?(r : CrymbleUI::Rect, b : CrymbleUI::Rect) : Bool
    b.x >= r.x && b.right <= r.right
end

# The first widget up from the hit one that takes a wheel (App#handle_mouse_wheel's walk)
private def wheel_taker(app : EmbraceApp, point : CrymbleUI::Vec2) : CrymbleUI::Widget?
    current = app.widget_at(point)
    while current
        return current if current.responds_to?(:on_mouse_wheel)
        current = current.parent
    end
    nil
end

private WHEEL_STEPS = 400

# The user scrolls the Config tab by wheel until the widget lies fully inside what is seen: aimed at a point of the
# viewport whose wheel goes to the tab's scroll view (no other scroller under it), one notch at a time, each notch
# moving the page. The one-page layout has no scroll: nothing to do.
private def wheel_into_view(app : EmbraceApp, renderer, shape : ShapeState, widget : CrymbleUI::Widget) : Nil
    return unless scroll = config_scroll(app, shape)
    WHEEL_STEPS.times do
        seen = visible(app, renderer, shape)
        target = widget.viewport_bounds
        return if inside?(seen, target)
        aim = (0..((seen.height - 4.0) / 4.0).to_i).map { |k| CrymbleUI::Vec2.new(seen.x + 3.0, seen.y + 2.0 + 4.0 * k) }
            .find { |p| wheel_taker(app, p).same?(scroll) } || raise "no point of the viewport wheels the Config tab"
        before = scroll.scroll_offset
        app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, target.y < seen.y ? 1.0 : -1.0), aim)
        renderer.settle_rendering(app)
        raise "the wheel did not move the Config tab (#{widget.id} at #{target}, seen #{seen})" if scroll.scroll_offset == before
    end
    raise "#{widget.id} not in view after #{WHEEL_STEPS} wheel notches"
end

# A column whose button lies inside what the user sees and whose real click starts its filter; Clear all, clicked
# the same way, takes it off again. What failed, per column ("Column05: outside the panel").
private def unreachable(app : EmbraceApp, renderer, shape : ShapeState) : Array(String)
    offered(app, shape).compact_map do |column|
        name = "#{shape.column_names[column]}"
        id = "filter_add_#{shape.column_id(column)}_#{shape.id}"
        button = add_button(app, shape, column)
        wheel_into_view(app, renderer, shape, button) if across_inside?(visible(app, renderer, shape), button.viewport_bounds)
        next "#{name}: outside the panel" unless inside?(visible(app, renderer, shape), button.viewport_bounds)
        Fixtures.click(app, id)
        renderer.settle_rendering(app)
        next "#{name}: the click started no filter" unless app.find("filter_row_#{shape.column_id(column)}_#{shape.id}")
        clear = app.find("filter_clear_#{shape.id}").not_nil!
        wheel_into_view(app, renderer, shape, clear) if across_inside?(visible(app, renderer, shape), clear.viewport_bounds)
        unless inside?(visible(app, renderer, shape), clear.viewport_bounds)
            shape.filter_clear! # the next column starts from no filter
            app.request_rebuild
            renderer.settle_rendering(app)
            next "#{name}: Clear all outside the panel"
        end
        Fixtures.click(app, "filter_clear_#{shape.id}")
        renderer.settle_rendering(app)
        next "#{name}: Clear all's click cleared nothing" unless shape.filter_state.empty?
    end
end

# The fixture holds the case: the buttons side by side are wider than the panel.
private def assert_wider_than_panel(app : EmbraceApp, shape : ShapeState) : Nil
    columns = offered(app, shape)
    columns.size.should eq(COLUMNS + 1) # Rank and the 40 columns
    columns.sum { |c| add_button(app, shape, c).bounds.width }.should be > panel_bounds(app, shape).width
end

# ...and the row wrapped to hold them (asserted where they are reachable: the coverage, not the claim).
private def rows_of_buttons(app : EmbraceApp, shape : ShapeState) : Int32
    offered(app, shape).map { |c| add_button(app, shape, c).viewport_bounds.y }.uniq.size
end

# The user drags the panel's right edge `by` to the left
private def drag_narrower(app : EmbraceApp, renderer, shape : ShapeState, by : Float64) : Nil
    before = panel_bounds(app, shape)
    press = CrymbleUI::Vec2.new(before.right - 4.0, before.y + 300.0)
    (app.find(shape.id) || raise "no panel").as(CrymbleUI::WindowPanel).get_resize_edge(press)
        .should eq(CrymbleUI::ResizeEdge::Right) # the press is on the resize edge
    app.handle_mouse_down(press)
    renderer.settle_rendering(app)
    app.handle_mouse_move(CrymbleUI::Vec2.new(press.x - by, press.y))
    renderer.settle_rendering(app)
    app.handle_mouse_up(CrymbleUI::Vec2.new(press.x - by, press.y))
    renderer.settle_rendering(app)
end

GRID_TOOLBAR = %w(mx_addf_ mx_addf_dlg_ mx_addr_)

# Every control of every control row of the configuration, by id (the History row's diff toggle only on a diff
# Shape: none here); the grid's toolbar apart (`GRID_TOOLBAR`: in the tab layout it is on the grid's own tab)
private def control_ids(app : EmbraceApp, shape : ShapeState) : Array(String)
    s = shape.id
    ids = %w(branch_ hist_back_ hist_pos_ hist_fwd_ commit_ show_diff_ tablepick_ addtable_ fl_empty_ fl_norm_
             fl_mirh_ fl_mirv_ fl_mird_ fl_miragg_ filter_clear_).map { |p| "#{p}#{s}" }
    ids += offered(app, shape).map { |c| "filter_add_#{shape.column_id(c)}_#{s}" }
    ids += shape.filter_state.flat_map { |cf| ["filter_remove_#{cf.column_id}_#{s}", "filter_search_#{cf.column_id}_#{s}"] }
    ids
end

# A wrapped row's children centre in their row: each child's vertical centre that of the tallest child of its row
private def rows_level(flow : CrymbleUI::Widget) : Nil
    # the flow's rows by its own wrap points: a child not right of the one before starts a new row
    rows = [] of Array(CrymbleUI::Widget)
    flow.children.each do |c|
        if rows.empty? || c.viewport_bounds.x <= rows.last.last.viewport_bounds.x
            rows << [c]
        else
            rows.last << c
        end
    end
    centre = ->(c : CrymbleUI::Widget) { b = c.viewport_bounds; b.y + b.height / 2 }
    rows.each do |row|
        # each child's centre that of its row's tallest child, on the grid
        tallest = centre.call(row.max_by(&.viewport_bounds.height))
        row.each { |c| (centre.call(c) - tallest).abs.should be <= 1.0 / 512 }
    end
end

# A glued group is ONE child of its row's flow (an hstack), so the row never breaks inside it; and it lies on one
# row. (History's group would break at 300 px unglued; Add field + "..." fit a 300 px row either way: for them the
# structure is what is pinned.) Their centres agree: one row, level.
private def glued(app : EmbraceApp, ids : Array(String)) : Nil
    members = ids.map { |id| app.find(id) || raise "no control #{id}" }
    group = members.first.parent.not_nil!
    members.all?(&.parent.same?(group)).should be_true
    group.should be_a(CrymbleUI::HStack)
    group.parent.should be_a(CrymbleUI::FlowLayout)
    centres = members.map { |m| b = m.viewport_bounds; b.y + b.height / 2 }
    (centres.max - centres.min).should be <= 1.0 / 512
end

# The row a control sits in: its nearest FlowLayout
private def flow_of(widget : CrymbleUI::Widget) : CrymbleUI::FlowLayout
    current = widget.parent
    while current
        return current if current.is_a?(CrymbleUI::FlowLayout)
        current = current.parent
    end
    raise "#{widget.id} is in no flow"
end

private def mirror_case(app : EmbraceApp, renderer, shape : ShapeState) : Nil
    box = app.find("fl_miragg_#{shape.id}").not_nil!
    wheel_into_view(app, renderer, shape, box) if across_inside?(visible(app, renderer, shape), box.viewport_bounds)
    inside?(visible(app, renderer, shape), box.viewport_bounds).should be_true
    before = shape.mirror_aggregates
    Fixtures.click(app, "fl_miragg_#{shape.id}")
    renderer.settle_rendering(app)
    shape.mirror_aggregates.should eq(!before)
end

private def add_table_case(app : EmbraceApp, renderer, shape : ShapeState) : Nil
    button = app.find("addtable_#{shape.id}").not_nil!
    wheel_into_view(app, renderer, shape, button) if across_inside?(visible(app, renderer, shape), button.viewport_bounds)
    inside?(visible(app, renderer, shape), button.viewport_bounds).should be_true
    Fixtures.click(app, "addtable_#{shape.id}")
    renderer.settle_rendering(app)
    panels = [] of CrymbleUI::WindowPanel
    walk = uninitialized CrymbleUI::Widget -> Nil
    walk = ->(w : CrymbleUI::Widget) { w.as?(CrymbleUI::WindowPanel).try { |p| panels << p }; w.children.each { |c| walk.call(c) }; nil }
    walk.call(app.root.not_nil!)
    panels.count(&.title.starts_with?("Add table")).should eq(1)
end

# Every control of every row inside the panel across (its place along the rows is not checked: the one page has no
# scroll), each row's children level. Two rows (Empty / Normalize, the grid's toolbar) fit at 300 px either way:
# for them this pins that the row is a flow (`flow_of`), not a wrap
private def all_controls_inside(app : EmbraceApp, renderer, shape : ShapeState, ids : Array(String)) : Nil
    ids.size.should be > 0
    outside = ids.reject do |id|
        w = app.find(id) || raise "no control #{id}"
        across_inside?(visible(app, renderer, shape), w.viewport_bounds)
    end
    outside.should be_empty
    ids.map { |id| flow_of(app.find(id).not_nil!) }.uniq.each { |f| rows_level(f) }
end

describe "Add filter: one button per column, every one reachable" do
    original_font = CrymbleUI::Widget.font
    before_each { CrymbleUI::Widget.font = CrymbleUI::Testing::TestFont.new }
    after_each { CrymbleUI::Widget.font = original_font }

    it "puts every column's button inside the panel and takes a real click on each (one page)" do
        app, renderer, shape = wide_app
        open_filter(app, renderer, shape)
        assert_wider_than_panel(app, shape)

        unreachable(app, renderer, shape).should be_empty
        rows_of_buttons(app, shape).should be > 1
    end

    it "does the same in the Config tab, scrolled by wheel" do
        app, renderer, shape = wide_app
        to_config_tab(app, renderer, shape) # every section is open there
        assert_wider_than_panel(app, shape)

        unreachable(app, renderer, shape).should be_empty
        rows_of_buttons(app, shape).should be > 1
    end

    it "does not widen the panel: a Shape of 40 columns opens as wide as one of 3" do
        narrow_app, narrow_renderer, narrow_shape = wide_app(3)
        open_filter(narrow_app, narrow_renderer, narrow_shape)
        app, renderer, shape = wide_app
        open_filter(app, renderer, shape)

        panel_bounds(app, shape).width.should eq(panel_bounds(narrow_app, narrow_shape).width)
    end

    it "keeps every button reachable after the user narrows the panel by its edge" do
        app, renderer, shape = wide_app
        open_filter(app, renderer, shape)
        before = panel_bounds(app, shape)
        drag_narrower(app, renderer, shape, 700.0)

        unreachable(app, renderer, shape).should be_empty
        panel_bounds(app, shape).width.should be < before.width # the drag narrowed it (coverage)
        rows_of_buttons(app, shape).should be > 1
    end

    it "puts Clear all right after the Add filter: label" do
        app, renderer, shape = wide_app(3)
        open_filter(app, renderer, shape)
        Fixtures.click(app, "filter_add_#{shape.column_id(1)}_#{shape.id}")
        renderer.settle_rendering(app)
        clear = app.find("filter_clear_#{shape.id}").not_nil!
        row = flow_of(clear)
        row.children[0].as(CrymbleUI::Text).text.should eq("Add filter:")
        row.children[1].should be(clear)
    end
end

describe "the Shape panel's control rows in a narrow window" do
    original_font = CrymbleUI::Widget.font
    before_each { CrymbleUI::Widget.font = CrymbleUI::Testing::TestFont.new }
    after_each { CrymbleUI::Widget.font = original_font }

    it "takes a real click on the Mirror row's checkbox in a 450 px window (one page and Config tab)" do
        {false, true}.each do |tab|
            app, renderer, shape = wide_app(3, width: 450)
            tab ? to_config_tab(app, renderer, shape) : open_section(app, renderer, "fieldlist_#{shape.id}")
            mirror_case(app, renderer, shape)
        end
    end

    it "takes a real click on Add table... in a 300 px window (one page and Config tab)" do
        {false, true}.each do |tab|
            app, renderer, shape = wide_app(3, width: 300)
            to_config_tab(app, renderer, shape) if tab
            add_table_case(app, renderer, shape)
        end
    end

    it "puts every control of every row inside the panel in a 300 px window, each row level (one page and Config tab)" do
        {false, true}.each do |tab|
            app, renderer, shape = wide_app(3, width: 300)
            if tab
                to_config_tab(app, renderer, shape)
            else
                %w(history_ fieldlist_ filter_).each { |s| open_section(app, renderer, "#{s}#{shape.id}") }
            end
            # a filter, so its remove + search row and Clear all exist - pressed without a hit test: the one page has no
            # scroll and its Filter section lies below a short window (only the controls' place across is under test)
            app.find("filter_add_#{shape.column_id(1)}_#{shape.id}").not_nil!.as(CrymbleUI::Button).trigger_click
            renderer.settle_rendering(app)
            app.find("filter_row_#{shape.column_id(1)}_#{shape.id}").should_not be_nil
            grid = GRID_TOOLBAR.map { |p| "#{p}#{shape.id}" }
            history = %w(hist_back_ hist_pos_ hist_fwd_).map { |p| "#{p}#{shape.id}" }
            add_field = %w(mx_addf_ mx_addf_dlg_).map { |p| "#{p}#{shape.id}" }
            if tab
                all_controls_inside(app, renderer, shape, control_ids(app, shape))
                glued(app, history)
                app.find("shape_tabs_#{shape.id}_tab_0").not_nil!.as(CrymbleUI::TabHeader).trigger_click # the grid's tab
                renderer.settle_rendering(app)
                all_controls_inside(app, renderer, shape, grid)
                glued(app, add_field)
            else
                all_controls_inside(app, renderer, shape, control_ids(app, shape) + grid)
                glued(app, history)
                glued(app, add_field)
            end
        end
    end
end
