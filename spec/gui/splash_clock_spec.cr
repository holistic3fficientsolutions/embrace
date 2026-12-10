require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"
require "crymble-ui/testing/perf_counters"

# THE SPLASH FOLLOWS THE LIBRARY'S CLOCK (CrymbleUI::Clock): its stages are what time has passed, and time is what
# the clock says - in a spec, and in the scorecard, the clock a test moves. Read from the wall clock instead, the
# splash outlives any held clock (a spec that advances time still sees it) and counts differently in each block of a
# scorecard cycle (its draws drift with how many wall-clock reads the process made).
#
# Every frame asks for the overlay (WindowRenderer, and the headless frame as production does), so once the splash is
# over the question costs nothing: no allocation - the splash timer's closure is made once, when it starts, never
# per call. The bytes are the GC's allocation counter on this thread, never a clock.
describe "the splash overlay" do
  it "shows while the library clock stands, and is gone once it has passed the last stage" do
    ui = EmbraceUI.new(Fixtures.generated_app(rows: 5, shapes: 1)) # its frames rendered: the splash has started
    # half a second on the library clock: the logo shows (read from the wall clock, the splash ends whenever the
    # machine took 1.6 s)
    CrymbleUI::Clock.advance(0.5.seconds)
    ui.app.overlay_primitives(800.0, 600.0).should_not be_nil
    CrymbleUI::Clock.advance(EmbraceApp::SPLASH_STAGES.last.seconds)
    ui.app.overlay_primitives(800.0, 600.0).should be_nil
  end

  it "costs a frame no allocation once it is over" do
    ui = EmbraceUI.new(Fixtures.generated_app(rows: 5, shapes: 1))
    CrymbleUI::Clock.advance(EmbraceApp::SPLASH_STAGES.last.seconds)
    ui.app.overlay_primitives(800.0, 600.0).should be_nil # over: the instrument's control
    bytes = 0_i64
    CrymbleUI.on_gui_thread do
      counters = CrymbleUI::Testing::PerfCounters.open
      bytes = counters.measure { 100.times { ui.app.overlay_primitives(800.0, 600.0) } }.gc_bytes
      counters.close
    end
    bytes.should eq(0)
  end

  # On the window a pixel centre lying exactly on an edge is decided by the GL implementation (OpenGL leaves that tie to
  # it, so two drivers - or the desktop and the web canvas - put it on different rows); crymbleui draws an overlay as
  # the app hands it. So the splash places its edges on whole pixels: centred in a window of odd size the logo's corner
  # would lie on .5. The flash covers the whole window: its edges are the window's.
  it "hands the window its logo and its flash on whole pixels, in a window of any size" do
    ui = EmbraceUI.new(Fixtures.generated_app(rows: 5, shapes: 1))
    whole = ->(r : CrymbleUI::Rect) { {r.x, r.y, r.x + r.width, r.y + r.height}.all? { |v| v == v.floor } }
    # 0.2 s: the logo fading in (stage 0); 0.5 s: the logo and the flash fading in (stage 1)
    {0.2, 0.3}.each_with_index do |step, i|
      CrymbleUI::Clock.advance(step.seconds)
      {800.0, 801.0, 799.0}.each do |width|
        {600.0, 601.0, 801.0}.each do |height|
          prims = ui.app.overlay_primitives(width, height).not_nil!
          images = prims.compact_map(&.as?(CrymbleUI::DrawImage))
          images.size.should eq 1 # instrument: the logo shows
          rects = images.map(&.bounds) + prims.compact_map(&.as?(CrymbleUI::FillRect)).map(&.bounds)
          rects.reject { |r| whole.call(r) }.should be_empty, "#{width} x #{height}: #{rects}"
        end
      end
      ui.app.overlay_primitives(800.0, 600.0).not_nil!.count(&.is_a?(CrymbleUI::FillRect)).should eq i # the flash at stage 1
    end
  end
end
