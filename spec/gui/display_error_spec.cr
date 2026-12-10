require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"

# A Display error crymble-ui reports (doc/modules/07-app.md, inv. 27), seen as the user sees it: the status bar,
# Help > About, the clipboard. Each report goes through the app object the way crymble-ui's renderer sends it
# (report_display_error at a frame's tail) - the renderer's own x87 tripwire is crymble-ui's to test, and a
# real fault here would fail the run (spec_helper's x87 hooks).
#
# A DEFECT (kind Defect: the x87 FPU stack found dirty at a frame start - a miscompile) is the build's, not the
# frame's: the user is told where to report it and which Embrace it is, and the details (the fault, the
# compiler) wait in About, where a Windows -Dgui build - no console for crymble-ui's STDERR line - can copy them.

private REPORT_AT = "https://github.com/holistic3fficientsolutions/embrace/issues"
private DEFECT    = "Display error: #{CrymbleUI::LayerRenderer::X87_DEFECT_MESSAGE}"
# As crymble-ui writes them (x87_fault_details): the fault, then "; " and the build.
private DETAILS = "x87 stack not empty (status 0x3800, tag 0x3FFF) at a frame start; Crystal 1.22.0, LLVM 22.1.0, " \
                  "x86_64-unknown-linux-gnu, build not --release (debug or -O1..-O3)"
# A frame failure merged into the same report, after the defect (report_frame_failure: the cause first).
private FAILURE = "Index out of bounds"

private def report_defect(ui : EmbraceUI, message : String = DEFECT) : Nil
    ui.app.report_display_error(message, :defect, DETAILS)
    ui.ui.settle
end

private def about_lines(ui : EmbraceUI) : Array(String)
    ui.panel("about").find_all(&.is_a?(CrymbleUI::Text)).map(&.as(CrymbleUI::Text).text)
end

private def warning?(ui : EmbraceUI) : Bool
    ui.find("statusbar").as(CrymbleUI::StatusBar).text_color == CrymbleUI::Theme.current["statusbar.warning"]
end

describe "a defect crymble-ui reports" do
    it "tells in the status bar where to report it, and which Embrace this is" do
        ui = EmbraceUI.start
        report_defect(ui)
        ui.status.should contain(CrymbleUI::LayerRenderer::X87_DEFECT_MESSAGE)
        ui.status.should contain(REPORT_AT)
        ui.status.should contain(Constant::Version)
        warning?(ui).should be_true
    end

    # Merged with a frame failure, the defect's clause comes first: where to report it must still read as the
    # defect's - not glued after the last clause, as if the frame failure were what to report.
    it "keeps where to report it with the defect when another clause follows" do
        ui = EmbraceUI.start
        report_defect(ui, "#{DEFECT}; #{FAILURE}")
        ui.status.should contain(FAILURE)
        ui.status.should contain(REPORT_AT)
        ui.status.should contain(Constant::Version)
        ui.status.should_not contain("#{FAILURE} at")
    end

    it "shows its details in Help > About, without repeating the build lines About shows" do
        ui = EmbraceUI.start
        report_defect(ui)
        ui.menu(:help_about)
        lines = about_lines(ui)
        DETAILS.split("; ").each { |part| lines.any?(&.includes?(part)).should be_true } # as one line or several
        ui.present?("about_copy_defect").should be_true
        own = lines[0, lines.index!("Using:")] # About's own lines; the components it uses come after
        own.count(&.includes?(Constant::Version)).should eq 1
        own.count(&.includes?(Constant::BuildVersion)).should eq 1
    end

    it "copies the whole report - the version, the build, then the details - with Copy defect details" do
        CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new
        ui = EmbraceUI.start
        report_defect(ui)
        ui.menu(:help_about)
        ui.click("about_copy_defect")
        copied = CrymbleUI::Widget.clipboard.text.not_nil!
        version, build, details = copied.index!(Constant::Version), copied.index!(Constant::BuildVersion), copied.index!(DETAILS)
        version.should be < build
        build.should be < details
    end

    it "shows its details in an About panel that is already open" do
        ui = EmbraceUI.start
        ui.menu(:help_about)
        report_defect(ui)
        lines = about_lines(ui)
        DETAILS.split("; ").each { |part| lines.any?(&.includes?(part)).should be_true }
        ui.present?("about_copy_defect").should be_true
    end

    # Control: About has a defect section only once a defect was reported.
    it "leaves About without a defect section while none was reported" do
        ui = EmbraceUI.start
        ui.app.report_display_error("Display error: #{FAILURE}", :frame)
        ui.ui.settle
        ui.menu(:help_about)
        ui.present?("about_copy_defect").should be_false
        about_lines(ui).none?(&.includes?(CrymbleUI::LayerRenderer::X87_DEFECT_MESSAGE)).should be_true
    end
end

# Controls: a Display error that is not a defect stays today's plain warning - no report address.
describe "a Display error that is not a defect" do
    {CrymbleUI::DisplayErrorKind::Frame       => "Display error: #{FAILURE}",
     CrymbleUI::DisplayErrorKind::Unpaintable => "Display error: 2 widgets with bad geometry skipped"}.each do |kind, message|
        it "shows a #{kind} report as a plain warning in the status bar" do
            ui = EmbraceUI.start
            ui.app.report_display_error(message, kind)
            ui.ui.settle
            ui.status.should end_with(message)
            ui.status.should_not contain(REPORT_AT)
            warning?(ui).should be_true
        end
    end
end
