require "spec"
require "../../spec/spec_helper"
require "../../src/gui/embrace"
require "crymble-ui/testing/test_renderer"

# Every example starts with the library's clock held at the one instant CrymbleUI::Clock::SPEC_EPOCH, whatever the
# example before it did to the clock (crymble-ui's CrymbleUI::Clock itself, in every spec build): a fade, a
# change highlight and a double-click check read the spec's time, never the machine's. The two examples below must stay
# in this ONE file, in this order, and never run with --order random: the second reads what the first left behind.
describe "the library's clock after an example that moved it" do
    it "may be moved by an example" do
        CrymbleUI::Clock.now.should eq(CrymbleUI::Clock::SPEC_EPOCH) # instrument: the example starts at the epoch
        CrymbleUI::Clock.advance(10.seconds)
        CrymbleUI::Clock.now.should eq(CrymbleUI::Clock::SPEC_EPOCH + 10.seconds)
    end

    it "starts the next example at the epoch again, held" do
        CrymbleUI::Clock.now.should eq(CrymbleUI::Clock::SPEC_EPOCH)
    end
end
