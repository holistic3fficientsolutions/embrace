require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "../support/table_helpers"
require "../../src/constants"
require "crymble-ui/testing/test_renderer"
require "./support/fixtures"
require "./support/embrace_ui"

include Persistency

# Headless GUI specs for the History section's changes summary.

private def make_multi_table_app : {EmbraceApp, Hash(String, FieldLID | TableLID | RecordLID)}
    # Two tables so the tristate (≥2 change rows) is triggered.
    Fixtures.app(<<-EOT)
        Sales
        Region | Product | Amount
        north | widget | 10

        Persons
        Name
        Alice
    EOT
end

describe "History changes summary — tristate" do
    it "renders the tristate header when ≥2 tables have changes" do
        app, _hash = make_multi_table_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        tri = app.find("changes_check_all_#{shape.id}")
        tri.should_not be_nil
    end

    it "tristate 'commit all' reflects @commit_deferred state: Checked when empty" do
        app, hash = make_multi_table_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        tri = app.find("changes_check_all_#{shape.id}").not_nil!.as(CrymbleUI::Checkbox)
        tri.check_state.should eq(CrymbleUI::CheckState::Checked)
    end

    it "tristate click (Checked → Unchecked) defers ALL changed tables for this shape" do
        app, hash = make_multi_table_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        tri = app.find("changes_check_all_#{shape.id}").not_nil!.as(CrymbleUI::Checkbox)
        tri.check_state.should eq(CrymbleUI::CheckState::Checked)
        EmbraceUI.new(app, renderer: renderer).click(tri.id.not_nil!) # as a user does: the section opened first
        app.request_rebuild
        renderer.settle_rendering(app)

        # Now every changed table should be in @commit_deferred for this shape
        sales_lid = hash["Sales"].as(TableLID)
        persons_lid = hash["Persons"].as(TableLID)
        app.@commit_deferred.includes?({shape.id, sales_lid}).should be_true
        app.@commit_deferred.includes?({shape.id, persons_lid}).should be_true

        # Tristate should now render as Unchecked
        tri = app.find("changes_check_all_#{shape.id}").not_nil!.as(CrymbleUI::Checkbox)
        tri.check_state.should eq(CrymbleUI::CheckState::Unchecked)
    end

    it "tristate click (Unchecked → Checked) clears @commit_deferred for this shape" do
        app, hash = make_multi_table_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        # Defer all changed tables (including Unnamed from do_newfile_empty_impl)
        app.persistency.contexts.push(shape.context)
        all_changed = app.persistency.changes_in_open_commit.keys
        app.persistency.contexts.pop
        all_changed.each { |t| app.@commit_deferred.add({shape.id, t}) }
        app.request_rebuild
        renderer.settle_rendering(app)
        tri = app.find("changes_check_all_#{shape.id}").not_nil!.as(CrymbleUI::Checkbox)
        tri.check_state.should eq(CrymbleUI::CheckState::Unchecked)
        EmbraceUI.new(app, renderer: renderer).click(tri.id.not_nil!) # as a user does: the section opened first
        app.request_rebuild
        renderer.settle_rendering(app)

        app.@commit_deferred.any? { |sid, _| sid == shape.id }.should be_false
    end

    it "tristate click (Indeterminate → Checked) clears all for this shape" do
        app, hash = make_multi_table_app
        renderer = CrymbleUI::Testing::TestRenderer.new(1200, 800)
        renderer.settle_rendering(app)
        shape = app.shapes.first
        sales_lid = hash["Sales"].as(TableLID)
        # Only one deferred → Indeterminate
        app.@commit_deferred.add({shape.id, sales_lid})
        app.request_rebuild
        renderer.settle_rendering(app)
        tri = app.find("changes_check_all_#{shape.id}").not_nil!.as(CrymbleUI::Checkbox)
        tri.check_state.should eq(CrymbleUI::CheckState::Indeterminate)
        EmbraceUI.new(app, renderer: renderer).click(tri.id.not_nil!) # as a user does: the section opened first
        app.request_rebuild
        renderer.settle_rendering(app)

        # "Commit all" → every row checked → @commit_deferred clear for this shape
        app.@commit_deferred.any? { |sid, _| sid == shape.id }.should be_false
    end
end

# The commit selection is the Shape's: it ends with the Shape, as its cut does. A Shape's id is "shape_<object_id>",
# an address a later Shape can be given, which would open with the closed one's tables deferred.
describe "History changes summary — a closed Shape's selection" do
    {"its title bar", "the Shape menu"}.each do |how|
        it "is gone when the Shape closes through #{how}" do
            app, _hash = make_multi_table_app
            ui = EmbraceUI.new(app)
            shape = app.shapes.first
            ui.click("changes_check_all_#{shape.id}") # defer every changed table, as a user does
            app.@commit_deferred.any? { |sid, _| sid == shape.id }.should be_true
            if how == "its title bar"
                ui.find(shape.id).as(CrymbleUI::WindowPanel).close
                ui.renderer.settle_rendering(app)
            else
                ui.shape_menu(shape, :close)
            end
            app.shapes.should_not contain(shape)
            app.@commit_deferred.any? { |sid, _| sid == shape.id }.should be_false
        end
    end

    it "is gone when a new document replaces the Shapes" do
        app, _hash = make_multi_table_app
        ui = EmbraceUI.new(app)
        shape = app.shapes.first
        ui.click("changes_check_all_#{shape.id}")
        app.@commit_deferred.empty?.should be_false
        ui.menu(:file_new_empty)
        ui.questions.each { |q| ui.answer(q, :ok) } # the unsaved changes, if asked about
        app.shapes.should_not contain(shape)
        app.@commit_deferred.empty?.should be_true
    end
end
