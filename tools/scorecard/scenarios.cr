# embrace's scorecard scenarios (tools/scorecard.sh; crymble-ui's docs/perf/README.md). Each is one closed cycle on a
# fixed large input: forth / back, acted? (forth did what it claims), state (what is SHOWN - values only, never a
# version, a serial or an object id) and the counters it must produce. The GUI scenarios run on
# Fixtures.generated_app(rows: 2000, shapes: 3) - embrace_cell_edit_unrelated with 2 Shapes more on a second table U
# that no Shape on T reaches - at 1400 x 1000 (EmbraceUI's size): no splash (only a window's renderer draws one), the
# clock held - by the runner for the whole run, as a spec build's is - and advanced by HALF_STEP at the start of each
# half (change highlights expire alike in every block), no timer run. The spawn pair is model-only (no app, no frame): what constructing a Shape costs;
# spawn_diff_frame is the diff Shape spawned AND settled on screen. The cell_edit_model pair is model-only too (an app,
# never rebuilt or drawn): the model part of a cell edit at 1000 and at 4000 rows.

module EmbraceScenarios
  STEPS     = 10
  HALF_STEP = 4.seconds # past every change highlight (SimpleMatrixAdapter::HIGHLIGHT_STAGES: 3 s)
  PRODUCTS  = %w(widget gadget gizmo) # a Sales table's, by turns

  FACTORIES = {
    "embrace_cell_edit"     => ->(r : CrymbleUI::Testing::TestRenderer) { cell_edit(r, "embrace_cell_edit", generated) },
    "embrace_cell_edit_unrelated" => ->(r : CrymbleUI::Testing::TestRenderer) {
      cell_edit(r, "embrace_cell_edit_unrelated", Fixtures.generated_app(rows: 2000, shapes: 3, unrelated: 2))
    },
    "embrace_typing"        => ->(r : CrymbleUI::Testing::TestRenderer) { typing(r) },
    "embrace_hover"         => ->(r : CrymbleUI::Testing::TestRenderer) { hover(r) },
    "embrace_scroll"        => ->(r : CrymbleUI::Testing::TestRenderer) { scroll(r) },
    "branch_switch"         => ->(r : CrymbleUI::Testing::TestRenderer) { branch_switch(r) },
    "spawn_dup_model"       => ->(r : CrymbleUI::Testing::TestRenderer) { spawn_model("spawn_dup_model", 5, diff: false) },
    "spawn_diff_model"      => ->(r : CrymbleUI::Testing::TestRenderer) { spawn_model("spawn_diff_model", 5, diff: true) },
    "spawn_diff_model_500"  => ->(r : CrymbleUI::Testing::TestRenderer) { spawn_model("spawn_diff_model_500", 500, diff: true) },
    "spawn_diff_frame"      => ->(r : CrymbleUI::Testing::TestRenderer) { spawn_diff_frame(r) },
    "cell_edit_model_1000"  => ->(r : CrymbleUI::Testing::TestRenderer) { cell_edit_model("cell_edit_model_1000", 1000) },
    "cell_edit_model_4000"  => ->(r : CrymbleUI::Testing::TestRenderer) { cell_edit_model("cell_edit_model_4000", 4000) },
  } of String => CrymbleUI::Scorecard::CLI::Factory

  # === Setup ===

  private def self.generated : EmbraceApp
    Fixtures.generated_app(rows: 2000, shapes: 3)
  end

  # The app shown and settled: the one the frames draw
  private def self.shown_setup(app : EmbraceApp, renderer) : Nil
    CrymbleUI::Widget.app = app
    renderer.settle_rendering(app)
  end

  # The start of each half: the clock past every highlight (painting reads it), a frame. No timer runs: a timer's work
  # would land in whichever block it fires in (in a debug build the CPU monitor's shows this process's real CPU time -
  # the --release build has no CPU monitor).
  private def self.half(app : EmbraceApp, renderer) : Nil
    CrymbleUI::Clock.advance(HALF_STEP)
    renderer.render_frame(app)
  end

  # The top Shape (the last placed) and its grid - a rebuild gives it a new grid, so read it each time
  private def self.grid(shape : ShapeState) : CrymbleUI::VirtualMatrix
    shape.matrix_adapter.not_nil!.virtual_matrix.not_nil!
  end

  private def self.keys(app, renderer, events : Array(LibCSFML::Event)) : Nil
    renderer.deliver(app, events)
    renderer.render_frame(app)
  end

  # Record 4's B cell (grid row 3, column 2: Rank, A, B, C)
  CELL = {3, 2}

  # === The GUI scenarios ===

  # A cell typed over and committed with Enter, then typed back: both writes land in the OPEN commit (set_value
  # overwrites there - no history grows). Same width both ways (digits), so no column moves. In the last Shape on T
  # (the top Shape, unless Shapes on U were placed after it).
  def self.cell_edit(renderer, name : String, app : EmbraceApp) : CrymbleUI::Scorecard::Scenario
    shape = app.shapes.reverse.find! { |sh| sh.table_name == "T" }
    edit = ->(text : String) do
      half(app, renderer)
      vm = grid(shape)
      CrymbleUI::Widget.focus_manager.focus(vm)
      vm.set_cursor(*CELL)
      keys(app, renderer, CrymbleUI::Testing::Keys.typed(text)) # a typed character starts the editor
      keys(app, renderer, CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Enter))
      renderer.settle_rendering(app)
    end
    CrymbleUI::Scorecard::Scenario.new(name, steps: 2).tap do |s|
      s.setup { shown_setup(app, renderer) }
      s.forth { edit.call("b9") }
      s.acted? { shape.cell_value(*CELL) == "b9" }
      s.back { edit.call("b4") }
      s.state { "open commit #{shape.context.current_commit}, cell #{shape.cell_value(*CELL).inspect}, path #{shape.commit_path}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions", "cpu.gc_bytes"
    end
  end

  # The cell editor opened (Enter), STEPS characters typed (the cell grows with them), Escape. Setup runs one such
  # cycle: a typed cell widens its column and Escape does not shorten it, so the cycle starts from that width.
  def self.typing(renderer) : CrymbleUI::Scorecard::Scenario
    app = generated
    shape = app.shapes.last
    typed = "abcdefghij"
    editor = -> { grid(shape).proxy_focused_widget.as?(CrymbleUI::TextInput).try(&.value) }
    forth = -> do
      half(app, renderer)
      vm = grid(shape)
      CrymbleUI::Widget.focus_manager.focus(vm)
      vm.set_cursor(*CELL)
      keys(app, renderer, CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Enter))
      typed.each_char { |c| keys(app, renderer, CrymbleUI::Testing::Keys.typed(c.to_s)) }
    end
    back = -> { half(app, renderer); keys(app, renderer, CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Escape)) }
    CrymbleUI::Scorecard::Scenario.new("embrace_typing", steps: STEPS + 2).tap do |s|
      s.setup { shown_setup(app, renderer); forth.call; back.call }
      s.forth { forth.call }
      s.acted? { editor.call == "b4#{typed}" } # letters without an editor are shortcuts ('H' opens the history)
      s.back { back.call }
      s.state do
        vm = grid(shape)
        value = shape.cell_value(*CELL)
        "cell #{value.inspect}, pending #{(editor.call || value.to_s) != value.to_s}, " \
        "widths #{(0...shape.matrix_adapter.not_nil!.size[1]).map { |c| vm.get_col_width(c) }}"
      end
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # The pointer over STEPS cells along a row of the top Shape's grid, and back: the status bar names the column under
  # it (Rank, A, B, C) and repaints
  def self.hover(renderer) : CrymbleUI::Scorecard::Scenario
    app = generated
    shape = app.shapes.last
    at = ->(i : Int32) { b = grid(shape).absolute_bounds; {b.x + 60.0 + 25.0 * i, b.y + 60.0} }
    painted = 0_i64
    CrymbleUI::Scorecard::Scenario.new("embrace_hover", steps: 2 * STEPS).tap do |s|
      s.setup { shown_setup(app, renderer); x, y = at.call(0); renderer.mouse_move(x, y); renderer.render_frame(app) }
      s.forth do
        half(app, renderer)
        before = CrymbleUI::GpuWork.fill_px
        (1..STEPS).each { |i| x, y = at.call(i); renderer.mouse_move(x, y); renderer.render_frame(app) }
        painted = CrymbleUI::GpuWork.fill_px - before
      end
      s.acted? { painted > 0 } # something reacts to the hover - else this would measure dispatch only
      s.back do
        half(app, renderer)
        (0...STEPS).reverse_each { |i| x, y = at.call(i); renderer.mouse_move(x, y); renderer.render_frame(app) }
      end
      s.state { "status #{app.find("statusbar").as(CrymbleUI::StatusBar).text.inspect}, offset #{grid(shape).scroll_offset}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # The top Shape's grid wheeled STEPS notches down and STEPS back
  def self.scroll(renderer) : CrymbleUI::Scorecard::Scenario
    app = generated
    shape = app.shapes.last
    at = -> { b = grid(shape).absolute_bounds; CrymbleUI::Vec2.new(b.x + 200.0, b.y + 200.0) }
    wheel = ->(notches : Float64) do
      half(app, renderer)
      STEPS.times { app.handle_mouse_wheel(CrymbleUI::Vec2.new(0.0, notches), at.call); renderer.render_frame(app) }
    end
    start = 0.0
    CrymbleUI::Scorecard::Scenario.new("embrace_scroll", steps: 2 * STEPS).tap do |s|
      s.setup { shown_setup(app, renderer); start = grid(shape).scroll_offset.y }
      s.forth { wheel.call(-3.0) }
      s.acted? { grid(shape).scroll_offset.y > start }
      s.back { wheel.call(3.0) }
      s.state { "offset #{grid(shape).scroll_offset}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # The top Shape switched to the other branch and back. Setup makes the second leaf: the open commit closed, a write
  # in the next, a step back, a write there (a new branch).
  def self.branch_switch(renderer) : CrymbleUI::Scorecard::Scenario
    app = generated
    shape = app.shapes.last
    pick = ->(index : Int32) do
      half(app, renderer)
      shape.select_branch(index)
      app.request_rebuild
      renderer.settle_rendering(app)
    end
    CrymbleUI::Scorecard::Scenario.new("branch_switch", steps: 2).tap do |s|
      s.setup do
        shown_setup(app, renderer)
        shape.do_commit
        write = ->(text : String) do
          vm = grid(shape)
          CrymbleUI::Widget.focus_manager.focus(vm)
          vm.set_cursor(*CELL)
          keys(app, renderer, CrymbleUI::Testing::Keys.typed(text))
          keys(app, renderer, CrymbleUI::Testing::Keys.tap(SF::Keyboard::Key::Enter))
          renderer.settle_rendering(app)
        end
        write.call("b8")
        shape.navigate_history(-1)
        app.request_rebuild
        renderer.settle_rendering(app)
        write.call("b7")
        raise "branch_switch: setup made #{shape.commit_leaves.size} leaves, not 2" unless shape.commit_leaves.size == 2
        pick.call(0)
      end
      s.forth { pick.call(1) }
      s.acted? { shape.commit_leaf_rank == 1 && shape.cell_value(*CELL) == "b7" } # the other branch's value
      s.back { pick.call(0) }
      s.state { "branch #{shape.commit_leaf_rank}, cell #{shape.cell_value(*CELL).inspect}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions"
    end
  end

  # === Spawning a Shape ===

  # A Shape on a Sales table of `records` records, two of them edited in the open commit - what a diff Shape shows
  private def self.sales_text(records : Int32) : String
    rows = (0...records).map do |i|
      "#{i.even? ? "north" : "south"} | #{PRODUCTS[i % 3]} | #{10 + i}"
    end
    (["Sales", "Region | Product | Amount"] + rows).join("\n")
  end

  private def self.edited(persistency : ::Persistency::Default, lids : Fixtures::Lids) : Nil
    persistency.close_and_add_commit
    persistency.close_and_add_commit # an open commit for the edits
    amount = lids["Amount"].as(::Persistency::FieldLID)
    amounts = persistency.get_field(amount)
    persistency.set_value(amount, amounts.first[0], 9999i64)
    persistency.set_value(amount, amounts.to_a.last[0], 8888i64)
  end

  private def self.sales_parent(records : Int32) : ShapeState
    persistency = ::Persistency::Default.new
    lids = Fixtures.read_tables(persistency, sales_text(records))
    edited(persistency, lids)
    ShapeState.new("Sales", persistency, persistency.context.clone, lids["Sales"].as(::Persistency::TableLID))
  end

  # Model only: the Shape constructed (dup_shape: the clone constructor; spawn_diff_shape: a new Configurator, the
  # diff state) and closed - no app, no frame
  def self.spawn_model(name : String, records : Int32, diff : Bool) : CrymbleUI::Scorecard::Scenario
    parent = sales_parent(records)
    spawned : ShapeState? = nil
    CrymbleUI::Scorecard::Scenario.new(name, steps: 1).tap do |s|
      s.forth { spawned = diff ? parent.spawn_diff_shape : parent.dup_shape("copy") }
      s.acted? { (sp = spawned) ? sp.open && (!diff || !sp.diff_target_commit.nil?) : false }
      s.back { spawned.try(&.close); spawned = nil }
      s.state { "spawned #{!spawned.nil?}, parent at #{parent.commit_path}" }
      s.expects "cpu.instructions", "cpu.gc_bytes"
    end
  end

  # The demo's diff Shape spawned and its frames settled, then closed - by the model calls the app's "Show changes"
  # handler (embrace.cr) and close_shape (embrace_cell_cut.cr, less its cut and forget_shape, which find nothing here:
  # no cut, no deferred table, no filter search) make, not by clicks: keep them in step
  def self.spawn_diff_frame(renderer) : CrymbleUI::Scorecard::Scenario
    app = EmbraceApp.new
    lids = Fixtures.read_tables(app.persistency, sales_text(5))
    edited(app.persistency, lids)
    parent = ShapeState.new("Sales", app.persistency, app.persistency.context.clone, lids["Sales"].as(::Persistency::TableLID))
    app.shapes.clear
    app.shapes << parent
    app.request_rebuild
    diff : ShapeState? = nil
    CrymbleUI::Scorecard::Scenario.new("spawn_diff_frame", steps: 2).tap do |s|
      s.setup { shown_setup(app, renderer) }
      s.forth do
        half(app, renderer)
        diff = parent.spawn_diff_shape.not_nil!
        app.shapes << diff.not_nil!
        app.request_rebuild
        renderer.settle_rendering(app)
      end
      s.acted? { (d = diff) ? !app.find(d.id).nil? : false } # its panel is on screen
      s.back do
        half(app, renderer)
        diff.try(&.close)
        app.shapes.reject! { |sh| !sh.open }
        diff = nil
        app.request_rebuild
        renderer.settle_rendering(app)
      end
      s.state { "shapes #{app.shapes.map(&.display_title)}" }
      s.expects "ledger.draw_calls", "ledger.fill_px", "cpu.instructions", "cpu.gc_bytes"
    end
  end

  # === The model part of a cell edit ===

  # Record 4's B written through the first Shape's pivot, then a screenful of rows read in each of the three Shapes
  # (Fixtures.model_edit) - no app rebuild, no frame; written back the same way. The pair shows that this part of an
  # edit does not grow with the table (read at each rebase, never gated): one re-derive more would add ~3,000 rows x
  # ~52 K Ir at 4000 rows.
  def self.cell_edit_model(name : String, rows : Int32) : CrymbleUI::Scorecard::Scenario
    app = Fixtures.generated_app(rows: rows, shapes: 3)
    edited = app.shapes[0]
    cell = Fixtures.pivot_cell(edited, "b4")
    value = -> { app.persistency.with_context(edited.context) { edited.matrix_userdata_rc.not_nil![cell]? } }
    CrymbleUI::Scorecard::Scenario.new(name, steps: 2).tap do |s|
      s.forth { Fixtures.model_edit(app, edited, cell, "b9") }
      s.acted? { value.call == "b9" }
      s.back { Fixtures.model_edit(app, edited, cell, "b4") }
      s.state { "open commit #{edited.context.current_commit}, cell #{value.call.inspect}, path #{edited.commit_path}" }
      s.expects "cpu.instructions", "cpu.gc_bytes"
    end
  end
end
