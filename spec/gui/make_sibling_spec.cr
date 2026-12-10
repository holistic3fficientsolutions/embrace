require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"

# A HEADER INSERT REUSES ONLY A RECORD THAT ALREADY REFERENCES THE CANDIDATE IT PICKED. Grouped by a reference, Insert
# on a group header makes a new group: a city no person shown lives in. When the People Shape shows a field reached
# through an incoming relation (Teams.Member -> People), a person without a team is hidden by the join - and the
# Insert may reuse that hidden person only when they already live in the city picked; another hidden person keeps
# their Home, and a new person is made instead.

private def doc(cities : Array(String)) : String
    <<-EOT
    Cities
    City
    #{cities.join("\n")}

    People
    Name | Home_City
    Al | Linz
    Bo | Graz

    Teams
    Team | Member_Name
    t1 | Al
    EOT
end

# The People Shape showing each person's team, grouped by Home: Bo (no team) hidden by the join.
private def grouped(cities : Array(String)) : {EmbraceUI, ShapeState}
    CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new
    ui = EmbraceUI.tables(doc(cities), open: "People")
    s = ui.shape("People")
    ui.expand(s, "People", "Name")
    ui.expand(s, "People", "Name", inward("Teams", via: "Member"))
    ui.select_field(s, "People", "Name", inward("Teams", via: "Member"), "Team")
    ui.arrange(s, ["Home"], aggregates: ["Name", "Name ◄ Teams:Team"])
    ui.copied(s).should eq("Linz\tAl\tt1") # the precondition: Bo is hidden
    {ui, s}
end

# Every person, grouped by Home: the team field deselected, so the join hides no one.
private def everyone(ui : EmbraceUI, s : ShapeState) : Array(String)
    ui.select_field(s, "People", "Name", inward("Teams", via: "Member"), "Team")
    ui.arrange(s, ["Home"], aggregates: ["Name"])
    ui.copied(s).lines
end

describe "a header Insert under an incoming relation" do
    it "makes a new person in the city it picked, the hidden one keeping their Home" do
        ui, s = grouped(["Wien", "Graz", "Linz"])
        ui.focus_header_part(s, "Linz", 0)
        ui.press_in_grid(s, "Insert")
        ui.copied(s).lines.should eq(["Wien\t\t", "Linz\tAl\tt1"])
        everyone(ui, s).should eq(["Wien\t", "Graz\tBo", "Linz\tAl"])
    end

    # Guard (green before): the city picked is the hidden person's own, so they are reused and get a team
    it "reuses the hidden person who already lives in the city it picked" do
        ui, s = grouped(["Graz", "Linz", "Wien"])
        ui.focus_header_part(s, "Linz", 0)
        ui.press_in_grid(s, "Insert")
        ui.copied(s).lines.should eq(["Graz\tBo\t", "Linz\tAl\tt1"])
        everyone(ui, s).should eq(["Graz\tBo", "Linz\tAl"])
    end
end
