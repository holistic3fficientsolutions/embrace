require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "../../src/constants"
require "crymble-ui/testing/test_renderer"
require "./support/fixtures"

include Persistency

# The change highlight on an IDLE Shape: an edit in Shape A changes what Shape B (another panel, not topmost) shows,
# and B's cell lights up and fades out again (HIGHLIGHT_STAGES: in 0.5 s, held, out by 3 s). The highlight is decided
# in B's adapter start_frame + cell_read scan, which runs in B's grid flush - so it guards when an idle grid flushes:
# the edit's frame must scan B (it shows the changed value), and the fade's frames must repaint B's overlay, with no
# other activity in B. The deadlines read CrymbleUI::Clock: held in a spec build, every example starting at one instant
# (crymble-ui's src/core/clock.cr), each example moves it itself, so the fade's steps are deterministic (and one frame reads one
# moment, under -Dcache_validation too).

private def chi_panel(vm : CrymbleUI::Widget) : CrymbleUI::WindowPanel
    w = vm
    while w = w.parent
        return w if w.is_a?(CrymbleUI::WindowPanel)
    end
    raise "the grid is in no WindowPanel"
end

private def chi_frame(renderer, app) : Nil
    CrymbleUI::Widget.scheduler.run_expired_timers
    renderer.render_frame(app)
end

describe "the change highlight on an idle Shape" do
    it "an edit in Shape A lights the changed cell of idle Shape B, which then fades out" do
        app = Fixtures.app(<<-EOT, title: "S", shapes: 2)[0]
            Plain
            Person | Town | Note
            Alan | Boston | x
            Melanie | Boston | y
        EOT
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        a = app.shapes[0].matrix_adapter.not_nil!
        b = app.shapes[1].matrix_adapter.not_nil!
        va = a.virtual_matrix.not_nil!
        vb = b.virtual_matrix.not_nil!
        chi_panel(va).bring_to_front # A is the panel being edited; B stays behind it, idle
        renderer.settle_rendering(app)
        chi_panel(va).topmost?.should be_true # instrument
        chi_panel(vb).topmost?.should be_false
        rc_b = Fixtures.cell_showing(b, "x")
        b.cell_highlight_alpha(*rc_b).should eq 0 # instrument: nothing lit before the edit

        va.set_cursor_from_cell(Fixtures.cell_showing(a, "x")) # the edit, typed and committed in A
        "zz".each_char { |ch| va.on_text_input(ch) }
        va.on_key_down(SF::Keyboard::Key::Enter, false, false)
        start = CrymbleUI::Clock.now
        lit = 0_u8
        faded = false
        # What this proves: B's flush scanned with highlighting on (the cell lights to full) and the deadline is not
        # renewed (it fades out); that B's overlay repaints on the fade's frames is the examples below's
        while CrymbleUI::Clock.now - start < 4.seconds
            chi_frame(renderer, app)
            rc = Fixtures.cell_showing(b, "zz")
            alpha = b.cell_highlight_alpha(*rc)
            lit = Math.max(lit, alpha)
            if lit == 255_u8 && alpha == 0_u8
                faded = true
                break
            end
            CrymbleUI::Clock.advance(50.milliseconds)
        end
        b.cell_read(*Fixtures.cell_showing(b, "zz")).should eq "zz" # instrument: B shows the edit
        lit.should eq(255_u8), "the changed cell of idle Shape B never lit fully (max alpha #{lit})"
        faded.should be_true, "the highlight of idle Shape B did not fade out within 4 s"
    end

    # On a held clock (CrymbleUI::Clock, which the scheduler and the highlight read) with nothing else in the app
    # waking a frame: the highlight's own timer must wake the loop on the tick the fade-in reaches full - the drawn
    # highlight changes there (the adapter contract: signal whenever it does) - and B's overlay through the hold must
    # be the full wash: its buffer equals a node-dropping clear-and-rerender of every layer. Without that signal the
    # hold shows the fade-in's last frame until the fade-out begins.
    it "wakes idle Shape B on the tick its fade-in reaches full, and holds the full wash" do
        app = Fixtures.app(<<-EOT, title: "S", shapes: 2)[0]
            Plain
            Person | Town | Note
            Alan | Boston | x
            Melanie | Boston | y
        EOT
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        a = app.shapes[0].matrix_adapter.not_nil!
        b = app.shapes[1].matrix_adapter.not_nil!
        va = a.virtual_matrix.not_nil!
        vb = b.virtual_matrix.not_nil!
        chi_panel(va).bring_to_front
        renderer.settle_rendering(app)
        va.set_cursor_from_cell(Fixtures.cell_showing(a, "x"))
        "zz".each_char { |ch| va.on_text_input(ch) }
        va.on_key_down(SF::Keyboard::Key::Enter, false, false)
        CrymbleUI::Widget.focus_manager.clear_focus # no caret, no cursor flash: nothing else wakes a frame
        renderer.settle_rendering(app)
        overlay = vb.cursor_overlay_layer.not_nil!
        rc = Fixtures.cell_showing(b, "zz")
        woke = [] of {Float64, Bool, UInt8}
        hold_diff = -1
        30.times do |i|
            CrymbleUI::Clock.advance(100.milliseconds)
            CrymbleUI::Widget.scheduler.run_expired_timers
            woke << {((i + 1) * 0.1).round(1), renderer.render_frame_if_needed(app), b.cell_highlight_alpha(*rc)}
            next unless i + 1 == 15 # 1.5 s: the hold
            backend = overlay.backend.as(CrymbleUI::Testing::TestRenderBackend)
            before = backend.capture_region_pixels(0, 0, backend.width, backend.height)
            overlay.widgets.each(&.dispose_pull_nodes)
            CrymbleUI::Layer.active_layers(app.root.not_nil!).each(&.mark_needs_clear_and_render)
            renderer.render_frame(app)
            after = backend.capture_region_pixels(0, 0, backend.width, backend.height)
            hold_diff = before.zip(after).count { |(x, y)| x != y }
        end
        full = woke.find { |(_, _, alpha)| alpha == 255_u8 }
        full.should_not be_nil, "the highlight never reached full: #{woke}" # instrument
        full.not_nil![1].should be_true, "no frame on the tick the fade-in reached full (#{full}): #{woke}"
        hold_diff.should eq(0), "through the hold, B's overlay differs from a node-dropping rerender by #{hold_diff} px: #{woke}"
    end

    # Once the highlight has ended, an idle Shape's grid pays nothing for it: 5 s after the edit, B's frames compute
    # no highlight digest (the grid computes one per frame only while its adapter says highlights are active - the
    # adapter contract: false once nothing is drawn). Counted with VirtualMatrix.highlight_digests.
    it "computes no highlight digest per frame on an idle Shape once its highlight ended" do
        app = Fixtures.app(<<-EOT, title: "S", shapes: 2)[0]
            Plain
            Person | Town | Note
            Alan | Boston | x
            Melanie | Boston | y
        EOT
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        a = app.shapes[0].matrix_adapter.not_nil!
        b = app.shapes[1].matrix_adapter.not_nil!
        va = a.virtual_matrix.not_nil!
        chi_panel(va).bring_to_front
        renderer.settle_rendering(app)
        va.set_cursor_from_cell(Fixtures.cell_showing(a, "x"))
        "zz".each_char { |ch| va.on_text_input(ch) }
        va.on_key_down(SF::Keyboard::Key::Enter, false, false)
        renderer.settle_rendering(app)
        b.has_active_highlights?.should be_true # instrument: B lit
        50.times do
            CrymbleUI::Clock.advance(100.milliseconds)
            CrymbleUI::Widget.scheduler.run_expired_timers
            renderer.render_frame_if_needed(app)
        end
        before = CrymbleUI::VirtualMatrix.highlight_digests
        10.times do
            CrymbleUI::Clock.advance(100.milliseconds)
            CrymbleUI::Widget.scheduler.run_expired_timers
            renderer.render_frame(app) # a frame each: the poll runs on every one
        end
        (CrymbleUI::VirtualMatrix.highlight_digests - before).should eq(0),
            "10 frames 5 s after the edit computed #{CrymbleUI::VirtualMatrix.highlight_digests - before} highlight digests (has_active_highlights? #{b.has_active_highlights?})"
    end

    # The fade timer's FIRST tick may come after the fade-in already ended (a long frame, a held clock jumped past
    # it): that tick must still signal - the drawn highlight changed - and B's overlay show the full wash: its buffer
    # equals a node-dropping clear-and-rerender, and the loop drew it.
    it "shows the full wash when the fade timer's first tick comes after the fade-in ended" do
        app = Fixtures.app(<<-EOT, title: "S", shapes: 2)[0]
            Plain
            Person | Town | Note
            Alan | Boston | x
            Melanie | Boston | y
        EOT
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        a = app.shapes[0].matrix_adapter.not_nil!
        b = app.shapes[1].matrix_adapter.not_nil!
        va = a.virtual_matrix.not_nil!
        vb = b.virtual_matrix.not_nil!
        chi_panel(va).bring_to_front
        renderer.settle_rendering(app)
        va.set_cursor_from_cell(Fixtures.cell_showing(a, "x"))
        "zz".each_char { |ch| va.on_text_input(ch) }
        va.on_key_down(SF::Keyboard::Key::Enter, false, false)
        CrymbleUI::Widget.focus_manager.clear_focus # nothing else wakes a frame
        renderer.settle_rendering(app)
        rc = Fixtures.cell_showing(b, "zz")
        CrymbleUI::Clock.advance(700.milliseconds) # past the fade-in, before the timer's first tick ran
        CrymbleUI::Widget.scheduler.run_expired_timers
        b.cell_highlight_alpha(*rc).should eq(255_u8) # instrument: full now
        woke = renderer.render_frame_if_needed(app)
        overlay = vb.cursor_overlay_layer.not_nil!
        backend = overlay.backend.as(CrymbleUI::Testing::TestRenderBackend)
        before = backend.capture_region_pixels(0, 0, backend.width, backend.height)
        overlay.widgets.each(&.dispose_pull_nodes)
        CrymbleUI::Layer.active_layers(app.root.not_nil!).each(&.mark_needs_clear_and_render)
        renderer.render_frame(app)
        after = backend.capture_region_pixels(0, 0, backend.width, backend.height)
        diff = before.zip(after).count { |(x, y)| x != y }
        {woke, diff}.should eq({true, 0}), "the first tick past the fade-in: frame #{woke}, B's overlay #{diff} px off a node-dropping rerender"
    end
end
