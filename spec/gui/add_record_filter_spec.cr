require "spec"
require "../../spec/spec_helper"
require "./support/embrace_ui"

# A RECORD ADDED IN A FILTERED SHAPE IS SHOWN. The filter widens its own perspective, as the VirtualTable's ShowAll
# does: in each filter that would hide the new record it ticks exactly the record's own value, says so in the status
# bar, and invents no value. The tick is a perspective change - its box can be unticked, Save never writes it, it is
# no History entry - and a filter the record passes is not touched.
#
# Every widening case asserts every box of every filter before and after (a box ticked that should not be shows), the
# status line BEFORE any Save (Save writes "Saved ..."), and first its precondition: which records the filter hides,
# so a fixture that stops hiding fails instead of going quietly green. A case already green before this behaviour
# landed says "Guard (green before)".

private DOC = <<-EOT
    Cities
    City | Country
    Graz | AT
    Linz | AT
    Wien | DE

    People
    Name | Age | Home_City | Group
    Al | 3 | Linz | g
    Bo | 10 | Graz | h
    Cy | 9 | Linz | g
    Di | 2 | Graz | h
    EOT

# The labels' fixture: a two-hop reference (Home -> Cities, Region -> Regions; Linz has no Region), an incoming one
# (Teams.Member -> People), a field for Bools.
private DOC_LABELS = <<-EOT
    Regions
    Region | Land
    North | N1

    Cities
    City | Country | Region_Region
    Graz | AT | North
    Linz | AT |
    Wien | DE | North

    People
    Name | Age | Home_City | Group | Ok
    Al | 3 | Linz | g |
    Bo | 10 | Graz | h |
    Cy | 9 | Linz | g |
    Di | 2 | Graz | h |

    Teams
    Team | Member_Name
    t1 | Al
    EOT

# DOC and Ed, who has a Home but no Age and no Group.
private DOC_ED = DOC + "\n    Ed | | Wien |"

private ADDS = {
    "the Add record button" => ->(ui : EmbraceUI, s : ShapeState) { ui.click("mx_addr_#{s.id}") },
    "Edit > Add record"     => ->(ui : EmbraceUI, s : ShapeState) { ui.shape_menu(s, :add_record) },
}

private def people(doc = DOC) : {EmbraceUI, ShapeState}
    CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new
    ui = EmbraceUI.tables(doc, open: "People")
    {ui, ui.shape("People")}
end

# The grid's records, one TSV line each, as Copy puts them on the clipboard.
private def grid(ui : EmbraceUI, s : ShapeState) : Array(String)
    ui.copied(s).lines
end

# Every value box but those listed, unticked (the filter just added ticks them all).
private def keep(ui : EmbraceUI, s : ShapeState, field : String, shown : Array(String)) : Nil
    ui.filter_boxes(s, field).each do |label, _|
        value = label.sub(/ \(\d+\)\z/, "")
        ui.toggle_filter_value(s, field, value) unless shown.includes?(value)
    end
end

private def widened(*filters : {String, String}) : String
    "F" + filters.map { |field, value| "filter #{field} now also shows #{value}" }.join(", ")[1..] + ", so the new record is visible"
end

private def regroup(ui : EmbraceUI, s : ShapeState, rows : Array(String), columns = [] of String, aggregates = ["Name"]) : Nil
    ui.arrange(s, rows, columns, aggregates)
end

# What the same gesture writes in an app whose Shape has no filter: the document oracle (a perspective change writes
# nothing, so the filtered gesture must write exactly this).
private def unfiltered(doc = DOC, & : EmbraceUI, ShapeState ->) : Hash(String, JSON::Any)
    ui, s = people(doc)
    yield ui, s
    ui.saved_data
end

describe "a record added in a filtered Shape" do
    it "is judged by an instrument that tells documents apart and calls two untouched apps equal" do
        unfiltered { }.should eq(unfiltered { })
        unfiltered { |ui, s| ui.click("mx_addr_#{s.id}") }.should_not eq(unfiltered { })
    end

    ADDS.each do |site, add|
        it "shows the new record through #{site} when every value is ticked, ticking the empty value" do
            ui, s = people
            ui.add_filter(s, "Age")
            grid(ui, s).first.should eq("1\tAl\t3\tLinz\tg")
            before = ui.filter_boxes(s, "Age")
            before.should eq([{"10 (1)", true}, {"2 (1)", true}, {"3 (1)", true}, {"9 (1)", true}])
            add.call(ui, s)
            ui.status.should end_with(widened({"Age", "(empty)"}))
            grid(ui, s).last.should eq("5\t\t\t(no reference)\t")
            ui.filter_boxes(s, "Age").should eq([{"(empty) (1)", true}] + before)
            ui.saved_data.should eq(unfiltered { |u, t| add.call(u, t) })
        end

        it "shows the new record through #{site} when two of four values are ticked" do
            ui, s = people
            ui.add_filter(s, "Age")
            keep(ui, s, "Age", ["2", "9"])
            grid(ui, s).should eq(["3\tCy\t9\tLinz\tg", "4\tDi\t2\tGraz\th"])
            add.call(ui, s)
            ui.status.should end_with(widened({"Age", "(empty)"}))
            grid(ui, s).should eq(["3\tCy\t9\tLinz\tg", "4\tDi\t2\tGraz\th", "5\t\t\t(no reference)\t"])
            ui.filter_boxes(s, "Age").should eq([{"(empty) (1)", true}, {"10 (1)", false}, {"2 (1)", true}, {"3 (1)", false}, {"9 (1)", true}])
        end

        it "adds a blank record through #{site} under a single ticked value - no value copied from the filter" do
            ui, s = people
            ui.add_filter(s, "Age")
            keep(ui, s, "Age", ["9"])
            grid(ui, s).should eq(["3\tCy\t9\tLinz\tg"])
            add.call(ui, s)
            ui.status.should end_with(widened({"Age", "(empty)"}))
            grid(ui, s).should eq(["3\tCy\t9\tLinz\tg", "5\t\t\t(no reference)\t"])
            ui.filter_boxes(s, "Age").should eq([{"(empty) (1)", true}, {"10 (1)", false}, {"2 (1)", false}, {"3 (1)", false}, {"9 (1)", true}])
            ui.saved_data.should eq(unfiltered { |u, t| add.call(u, t) })
        end

        it "shows the new record through #{site} when no value is ticked" do
            ui, s = people
            ui.add_filter(s, "Age")
            ui.toggle_filter_all(s, "Age")
            grid(ui, s).should eq([] of String)
            add.call(ui, s)
            ui.status.should end_with(widened({"Age", "(empty)"}))
            grid(ui, s).should eq(["5\t\t\t(no reference)\t"])
            ui.filter_boxes(s, "Age").should eq([{"(empty) (1)", true}, {"10 (1)", false}, {"2 (1)", false}, {"3 (1)", false}, {"9 (1)", false}])
        end

        it "touches no filter the new record passes, through #{site}" do
            ui, s = people(DOC_ED)
            ui.add_filter(s, "Group")
            keep(ui, s, "Group", ["(empty)", "h"])
            grid(ui, s).should eq(["2\tBo\t10\tGraz\th", "4\tDi\t2\tGraz\th", "5\tEd\t\tWien\t"])
            before = ui.filter_boxes(s, "Group")
            before.should eq([{"(empty) (1)", true}, {"g (2)", false}, {"h (2)", true}])
            add.call(ui, s)
            ui.status.should_not contain("now also shows")
            grid(ui, s).last.should eq("6\t\t\t(no reference)\t")
            ui.filter_boxes(s, "Group").should eq([{"(empty) (2)", true}, {"g (2)", false}, {"h (2)", true}])
        end

        it "ticks only the filters that would hide the new record, through #{site}, and names them all" do
            ui, s = people(DOC_ED)
            {"Age", "Home", "Group"}.each { |field| ui.add_filter(s, field) }
            keep(ui, s, "Age", ["3", "10"])
            keep(ui, s, "Group", ["(empty)", "g"])
            grid(ui, s).should eq(["1\tAl\t3\tLinz\tg"])
            age, home, group = {"Age", "Home", "Group"}.map { |field| ui.filter_boxes(s, field) }
            home.should eq([{"Graz (2)", true}, {"Linz (2)", true}, {"Wien (1)", true}])
            add.call(ui, s)
            ui.status.should end_with(widened({"Age", "(empty)"}, {"Home", "(no reference)"}))
            grid(ui, s).should eq(["1\tAl\t3\tLinz\tg", "5\tEd\t\tWien\t", "6\t\t\t(no reference)\t"]) # Ed: no Age, no Group
            ui.filter_boxes(s, "Age").should eq([{"(empty) (2)", true}] + age[1..]) # Ed's empty Age, now ticked
            ui.filter_boxes(s, "Home").should eq([{"(no reference) (1)", true}] + home)
            ui.filter_boxes(s, "Group").should eq([{"(empty) (2)", true}] + group[1..])
        end

        it "ticks a value other records hold too, through #{site}: they show with the new record" do
            ui, s = people(DOC_ED)
            ui.add_filter(s, "Age")
            keep(ui, s, "Age", ["3"])
            grid(ui, s).should eq(["1\tAl\t3\tLinz\tg"])
            add.call(ui, s)
            ui.status.should end_with(widened({"Age", "(empty)"}))
            grid(ui, s).should eq(["1\tAl\t3\tLinz\tg", "5\tEd\t\tWien\t", "6\t\t\t(no reference)\t"])
        end
    end

    it "is a perspective: unticking the empty value hides the record again, and Save writes no tick" do
        ui, s = people
        ui.add_filter(s, "Age")
        title, at = ui.window_title, ui.history_position(s)
        ui.click("mx_addr_#{s.id}")
        ui.status.should end_with(widened({"Age", "(empty)"}))
        ui.window_title.should eq(title.starts_with?("*") ? title : "*#{title}")
        ui.history_position(s).should eq(at)
        ui.saved_data.should eq(unfiltered { |u, t| u.click("mx_addr_#{t.id}") })
        saved = ui.saved_document
        ui.toggle_filter_value(s, "Age", "(empty)")
        grid(ui, s).should eq(["1\tAl\t3\tLinz\tg", "2\tBo\t10\tGraz\th", "3\tCy\t9\tLinz\tg", "4\tDi\t2\tGraz\th"])
        ui.saved_document.should eq(saved)
    end

    it "ticks the filter of the Shape it was added in only" do
        CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new
        ui = EmbraceUI.new(Fixtures.app(DOC, open: "People", shapes: 2)[0])
        s, other = ui.app.shapes
        {s, other}.each { |shape| ui.add_filter(shape, "Age"); keep(ui, shape, "Age", ["9"]) }
        before = ui.filter_boxes(other, "Age")
        ui.click("mx_addr_#{s.id}")
        ui.status.should end_with(widened({"Age", "(empty)"}))
        grid(ui, s).should eq(["3\tCy\t9\tLinz\tg", "5\t\t\t(no reference)\t"])
        grid(ui, other).should eq(["3\tCy\t9\tLinz\tg"])
        ui.filter_boxes(other, "Age").should eq([{"(empty) (1)", false}] + before) # listed there, not ticked
    end

    it "ticks a duplicate's filter apart from its original's, each saying so" do
        ui, s = people
        ui.add_filter(s, "Age")
        keep(ui, s, "Age", ["9"])
        ui.shape_menu(s, :duplicate)
        copy = ui.app.shapes.last
        copy.should_not be(s)
        before = ui.filter_boxes(s, "Age")
        ui.click("mx_addr_#{copy.id}")
        ui.status.should end_with(widened({"Age", "(empty)"}))
        grid(ui, copy).should eq(["3\tCy\t9\tLinz\tg", "5\t\t\t(no reference)\t"])
        ui.filter_boxes(s, "Age").should eq([{"(empty) (1)", false}] + before)
        grid(ui, s).should eq(["3\tCy\t9\tLinz\tg"])
        ui.status.should start_with("(5) Copied") # the grids read: the status line is the copy's now
        ui.click("mx_addr_#{s.id}")
        ui.status.should end_with(widened({"Age", "(empty)"}))
        grid(ui, s).should eq(["3\tCy\t9\tLinz\tg", "5\t\t\t(no reference)\t", "6\t\t\t(no reference)\t"]) # the copy's record too
    end

    it "keeps the tick and the record across a regroup" do
        ui, s = people
        ui.add_filter(s, "Age")
        keep(ui, s, "Age", ["9"])
        ui.click("mx_addr_#{s.id}")
        regroup(ui, s, ["Group"], aggregates: ["Name", "Age"])
        ui.filter_boxes(s, "Age").should eq([{"(empty) (1)", true}, {"10 (1)", false}, {"2 (1)", false}, {"3 (1)", false}, {"9 (1)", true}])
        ui.pivot_text(s, [""], field: "Name").should eq("")
        ui.pivot_text(s, ["g"], field: "Name").should eq("Cy")
    end

    it "keeps the tick across a history step back and forward" do
        ui, s = people
        ui.shape_menu(s, :commit)
        ui.add_filter(s, "Age")
        keep(ui, s, "Age", ["9"])
        ui.click("mx_addr_#{s.id}")
        ui.history(s, :back)
        grid(ui, s).should eq(["3\tCy\t9\tLinz\tg"])
        ui.history(s, :forward)
        grid(ui, s).should eq(["3\tCy\t9\tLinz\tg", "5\t\t\t(no reference)\t"])
        ui.filter_boxes(s, "Age").should eq([{"(empty) (1)", true}, {"10 (1)", false}, {"2 (1)", false}, {"3 (1)", false}, {"9 (1)", true}])
    end

    it "widens after a commit and a history step back and forward, as in a fresh Shape" do
        ui, s = people
        ui.shape_menu(s, :commit)
        ui.history(s, :back)
        ui.history(s, :forward)
        ui.add_filter(s, "Age")
        ui.click("mx_addr_#{s.id}")
        ui.status.should end_with(widened({"Age", "(empty)"}))
        grid(ui, s).last.should eq("5\t\t\t(no reference)\t")
    end

    it "ticks the new rank in a Rank filter, the other records keeping theirs" do
        ui, s = people
        ui.add_filter(s, "Rank")
        keep(ui, s, "Rank", ["2"])
        grid(ui, s).should eq(["2\tBo\t10\tGraz\th"])
        ui.click("mx_addr_#{s.id}")
        ui.status.should end_with(widened({"Rank", "5"}))
        grid(ui, s).should eq(["2\tBo\t10\tGraz\th", "5\t\t\t(no reference)\t"])
        ui.filter_boxes(s, "Rank").should eq([{"1 (1)", false}, {"2 (1)", true}, {"3 (1)", false}, {"4 (1)", false}, {"5 (1)", true}])
    end

    it "ticks the missing record in a filter on a field reached through a reference, changing no city" do
        CrymbleUI::Widget.clipboard = CrymbleUI::Testing::TestClipboard.new
        ui = EmbraceUI.new(Fixtures.app_on(DOC, ["People", "Cities"])[0])
        s = ui.shape("People")
        cities = ui.copied(ui.shape("Cities"))
        ui.expand(s, "People", "Home")
        ui.expand(s, "People", "Home", "Cities")
        ui.select_field(s, "People", "Home", "Cities", "Country")
        ui.add_filter(s, "Home ► Cities:Country")
        keep(ui, s, "Home ► Cities:Country", ["AT"])
        ui.filter_boxes(s, "Home ► Cities:Country").should eq([{"AT (4)", true}])
        ui.click("mx_addr_#{s.id}")
        ui.status.should end_with(widened({"Home ► Cities:Country", "(no Home ► Cities)"}))
        grid(ui, s).last.should eq("5\t\t\t(no reference)\t\t")
        ui.filter_boxes(s, "Home ► Cities:Country").should eq([{"(no Home ► Cities) (1)", true}, {"AT (4)", true}])
        ui.copied(ui.shape("Cities")).should eq(cities) # no city made for the new person, none changed
        ui.saved_data.should eq(unfiltered { |u, t| u.click("mx_addr_#{t.id}") })
    end

    it "ticks the missing record in a filter on a field reached through an incoming reference" do
        ui, s = people(DOC_LABELS)
        ui.expand(s, "People", "Name")
        ui.expand(s, "People", "Name", inward("Teams", via: "Member"))
        ui.select_field(s, "People", "Name", inward("Teams", via: "Member"), "Team")
        ui.add_filter(s, "Name ◄ Teams:Team")
        grid(ui, s).should eq(["1\tAl\t3\tLinz\tg\t\tt1"])
        ui.click("mx_addr_#{s.id}")
        ui.status.should end_with(widened({"Name ◄ Teams:Team", "(no Name ◄ Teams)"}))
        # the people without a team show too: the tick is the filter's, not the new record's
        grid(ui, s).should eq(["1\tAl\t3\tLinz\tg\t\tt1", "2\tBo\t10\tGraz\th\t\t", "3\tCy\t9\tLinz\tg\t\t", "4\tDi\t2\tGraz\th\t\t",
                               "5\t\t\t(no reference)\t\t\t"])
        ui.filter_boxes(s, "Name ◄ Teams:Team").should eq([{"(no Name ◄ Teams) (4)", true}, {"t1 (1)", true}])
    end
end

describe "the Filter section's labels" do
    it "names the empty value \"(empty)\", and a Bool \"true\" and \"false\" as before" do
        ui, s = people(DOC_LABELS)
        ui.press_on_cell(s, 1, "Ok", "Ctrl+T")
        ui.press_on_cell(s, 2, "Ok", "Ctrl+T")
        ui.press_on_cell(s, 2, "Ok", "Space")
        ui.add_filter(s, "Ok")
        ui.filter_boxes(s, "Ok").should eq([{"(empty) (2)", true}, {"false (1)", true}, {"true (1)", true}])
        ui.search_filter(s, "Ok", "empty")
        ui.filter_boxes(s, "Ok").should eq([{"(empty) (2)", true}])
        ui.cell_text(s, 3, "Ok").should eq("")
    end

    it "names a missing record by the path to its table, the root table's included" do
        ui, s = people(DOC_LABELS)
        ui.expand(s, "People", "Home")
        ui.expand(s, "People", "Home", "Cities")
        ui.select_field(s, "People", "Home", "Cities", "Country")
        ui.select_field(s, "People", "Home", "Cities", "(Show all records?)")
        ui.expand(s, "People", "Home", "Cities", "Region")
        ui.expand(s, "People", "Home", "Cities", "Region", "Regions")
        ui.select_field(s, "People", "Home", "Cities", "Region", "Regions", "Land")
        grid(ui, s).last.should eq("\t\t\t\t\t\tDE\tN1") # Wien: no person lives there
        ui.add_filter(s, "Age")
        ui.add_filter(s, "Home ► Cities:Region ► Regions:Land")
        ui.filter_boxes(s, "Age").should eq([{"(no People) (1)", true}, {"10 (1)", true}, {"2 (1)", true}, {"3 (1)", true}, {"9 (1)", true}])
        ui.filter_boxes(s, "Home ► Cities:Region ► Regions:Land").should eq([{"(no Home ► Cities:Region ► Regions) (2)", true}, {"N1 (3)", true}])
        ui.search_filter(s, "Age", "no people")
        ui.filter_boxes(s, "Age").should eq([{"(no People) (1)", true}])
        ui.search_filter(s, "Home ► Cities:Region ► Regions:Land", "no home")
        ui.filter_boxes(s, "Home ► Cities:Region ► Regions:Land").should eq([{"(no Home ► Cities:Region ► Regions) (2)", true}])
    end
end

describe "a record added in a filtered pivot" do
    it "shows a new group made by a header Insert, ticking it" do
        ui, s = people
        regroup(ui, s, ["Group"])
        ui.add_filter(s, "Group")
        keep(ui, s, "Group", ["g"])
        ui.focus_header_part(s, "g", 0)
        ui.press_in_grid(s, "Insert")
        ui.status.should end_with(widened({"Group", "~new_value_001"}))
        ui.pivot_text(s, ["~new_value_001"], field: "Name").should eq("")
        ui.filter_boxes(s, "Group").should eq([{"g (2)", true}, {"h (2)", false}, {"~new_value_001 (1)", true}])
        ui.saved_data.should eq(unfiltered { |u, t| regroup(u, t, ["Group"]); u.focus_header_part(t, "g", 0); u.press_in_grid(t, "Insert") })
    end

    it "makes a new group unique over the records the filter hides too" do
        doc = DOC + "\n    Ed | 5 | Wien | ~new_value_001"
        ui, s = people(doc)
        regroup(ui, s, ["Group"])
        ui.add_filter(s, "Group")
        keep(ui, s, "Group", ["g"])
        ui.focus_header_part(s, "g", 0)
        ui.press_in_grid(s, "Insert")
        ui.status.should end_with(widened({"Group", "~new_value_002"}))
        ui.filter_boxes(s, "Group").should eq([{"g (2)", true}, {"h (2)", false}, {"~new_value_001 (1)", false}, {"~new_value_002 (1)", true}])
        ui.saved_data.should eq(unfiltered(doc) { |u, t| regroup(u, t, ["Group"]); u.focus_header_part(t, "g", 0); u.press_in_grid(t, "Insert") })
    end

    it "ticks the empty value of a filter on another field than the header's" do
        ui, s = people
        regroup(ui, s, ["Age"])
        ui.add_filter(s, "Group")
        ui.focus_header_part(s, "3", 0)
        ui.press_in_grid(s, "Insert")
        ui.status.should end_with(widened({"Group", "(empty)"}))
        ui.filter_boxes(s, "Group").should eq([{"(empty) (1)", true}, {"g (2)", true}, {"h (2)", true}])
    end

    {["Graz"], ["Graz", "Linz"]}.each do |shown|
        it "picks the city of a reference header Insert over every record, those the filter hides included (#{shown.join(", ")} ticked)" do
            ui, s = people
            regroup(ui, s, ["Home"])
            ui.add_filter(s, "Home")
            keep(ui, s, "Home", shown)
            ui.focus_header_part(s, "Graz", 0)
            ui.press_in_grid(s, "Insert")
            ui.status.should end_with(widened({"Home", "Wien"}))
            ui.pivot_text(s, ["Wien"], field: "Name").should eq("")
            ui.filter_boxes(s, "Home").should eq([{"Graz (2)", true}, {"Linz (2)", shown.includes?("Linz")}, {"Wien (1)", true}])
            ui.saved_data.should eq(unfiltered { |u, t| regroup(u, t, ["Home"]); u.focus_header_part(t, "Graz", 0); u.press_in_grid(t, "Insert") })
        end
    end

    it "picks the city of a row header Insert in a pivot with column headers as unfiltered" do
        ui, s = people
        regroup(ui, s, ["Home"], ["Group"])
        ui.add_filter(s, "Group")
        keep(ui, s, "Group", ["g"])
        ui.focus_header_part(s, "Linz", 0)
        ui.press_in_grid(s, "Insert")
        ui.status.should end_with(widened({"Group", "(empty)"}))
        ui.filter_boxes(s, "Group").should eq([{"(empty) (1)", true}, {"g (2)", true}, {"h (2)", false}])
        ui.saved_data.should eq(unfiltered { |u, t| regroup(u, t, ["Home"], ["Group"]); u.focus_header_part(t, "Linz", 0); u.press_in_grid(t, "Insert") })
    end

    it "puts a value typed into an empty intersection there, an earlier record hidden" do
        ui, s = people
        regroup(ui, s, ["Group"], ["Home"])
        ui.add_filter(s, "Age")
        keep(ui, s, "Age", ["3", "10", "2"])
        snapshots = Persistency::Backend::Memory.snapshots
        ui.type_into_pivot_cell(s, rows: ["h"], cols: ["Linz"], text: "Ed")
        Persistency::Backend::Memory.snapshots.should eq(snapshots + 1) # one all-or-nothing: one clone of the store
        ui.status.should end_with(widened({"Age", "(empty)"}))
        ui.pivot_text(s, ["h"], ["Linz"]).should eq("Ed")
        ui.filter_boxes(s, "Age").should eq([{"(empty) (1)", true}, {"10 (1)", true}, {"2 (1)", true}, {"3 (1)", true}, {"9 (1)", false}])
        ui.saved_data.should eq(unfiltered { |u, t| regroup(u, t, ["Group"], ["Home"]); u.type_into_pivot_cell(t, rows: ["h"], cols: ["Linz"], text: "Ed") })
    end

    # Guard (green before): a clone carries every value of the record it was made from, so it passes every filter
    {"Insert" => ->(ui : EmbraceUI, s : ShapeState) { ui.insert_record(s, 4, "Name") },
     "the cell menu's Insert record(s)" => ->(ui : EmbraceUI, s : ShapeState) { ui.context_menu_on(s, 4, "Name"); ui.context_menu(:insert_records) }}.each do |gesture, insert|
        it "clones the record #{gesture} is made on, ticking nothing" do
            ui, s = people
            ui.add_filter(s, "Age")
            keep(ui, s, "Age", ["3", "10", "2"])
            before = ui.filter_boxes(s, "Age")
            insert.call(ui, s)
            ui.status.should_not contain("now also shows")
            grid(ui, s).count(&.ends_with?("\tDi\t2\tGraz\th")).should eq(2)
            ui.filter_boxes(s, "Age").should eq(before.map { |label, ticked| {label == "2 (1)" ? "2 (2)" : label, ticked} })
            ui.saved_data.should eq(unfiltered { |u, t| insert.call(u, t) })
        end
    end
end

describe "a record add refused in a filtered Shape" do
    # After a refusal, Add record must widen again: a tick the refused act left behind would make it silent.
    it "says the store's reason for a value typed into an intersection with no record to hold it, and ticks nothing" do
        ui, s = people
        ui.expand(s, "People", "Home")
        ui.expand(s, "People", "Home", "Cities")
        ui.select_field(s, "People", "Home", "Cities", "Country")
        ui.select_field(s, "People", "Home", "Cities", "(Show all records?)")
        regroup(ui, s, ["Home ► Cities:Country"], ["Group"])
        ui.add_filter(s, "Age")
        boxes, at, saved = ui.filter_boxes(s, "Age"), ui.history_position(s), ui.saved_data
        title = ui.window_title # saved_data saved the document
        title.should_not start_with("*")
        ui.type_into_pivot_cell(s, rows: ["DE"], cols: ["h"], text: "Ed")
        ui.status.should end_with("Cannot store a value in a record that does not exist (it is reached through a reference); ignoring command")
        ui.window_title.should eq(title) # nothing changed, so nothing is unsaved
        ui.filter_boxes(s, "Age").should eq(boxes)
        ui.history_position(s).should eq(at)
        ui.saved_data.should eq(saved)
        ui.click("mx_addr_#{s.id}")
        ui.status.should end_with(widened({"Age", "(empty)"}))
    end

    it "takes back the tick of a record added for a text typed into a reference cell, with the record" do
        ui, s = people
        regroup(ui, s, ["Group"], ["Age"], ["Home"])
        ui.add_filter(s, "Home")
        boxes, saved = ui.filter_boxes(s, "Home"), ui.saved_data
        title = ui.window_title # saved_data saved the document
        title.should_not start_with("*")
        ui.type_into_pivot_cell(s, rows: ["g"], cols: ["10"], text: "Linz")
        ui.status.should end_with("A reference cell takes a record picked from its list, not a value; ignoring command")
        ui.window_title.should eq(title) # nothing changed, so nothing is unsaved
        ui.filter_boxes(s, "Home").should eq(boxes)
        ui.saved_data.should eq(saved)
        ui.click("mx_addr_#{s.id}")
        ui.status.should end_with(widened({"Home", "(no reference)"}))
    end

    it "keeps the tick of a record added for a value typed into a value cell (the twin)" do
        ui, s = people
        regroup(ui, s, ["Group"], ["Age"], ["Name"])
        ui.add_filter(s, "Home")
        ui.saved_data
        title = ui.window_title # saved_data saved the document
        title.should_not start_with("*")
        ui.type_into_pivot_cell(s, rows: ["g"], cols: ["10"], text: "Ed")
        ui.status.should end_with(widened({"Home", "(no reference)"}))
        ui.window_title.should eq("*#{title}") # the act's record is unsaved
        ui.pivot_text(s, ["g"], ["10"]).should eq("Ed")
        ui.filter_boxes(s, "Home").should eq([{"(no reference) (1)", true}, {"Graz (2)", true}, {"Linz (2)", true}])
    end
end

