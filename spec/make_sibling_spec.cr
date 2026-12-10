require "spec"
require "../spec/spec_helper"
require "../src/global"
require "../src/virtualtable"
require "../src/table/pivot"

include Table::VirtualTable

# A RECORD ADDED BELOW A HEADER ("make_sibling"): a header Insert hands the VirtualTable the candidates of a new group
# (cities nobody shown lives in); it makes the lowest record that shows the group - reusing a record only when it is
# found through an in-edge and already references the rank the walk chose for its target, else making a new one -
# and links the chosen ranks. A no-in-edge node's record is only ever new: nothing finds an existing one there.

alias Lids = Hash(String, FieldLID | TableLID | RecordLID)

private def store(text : String) : {Persistency::Default, Lids}
    l = Persistency::Default.new
    hash = Lids.new
    TableReader(Persistency::Default, Persistency::Cell).new(l, hash) << text
    {l, hash}
end

# Each record of `table` as {its `name` value, the `name` value of the record its `ref` field references}
private def records(l : Persistency::Default, hash : Lids, table : String, name : String, ref : String, target : String) : Array({Cell, Cell})
    l.get_record_lids(hash[table].as(TableLID)).map do |r|
        referenced = l.get_value(hash[ref].as(FieldLID), r)
        {l.get_value(hash[name].as(FieldLID), r).as(Cell),
         referenced.is_a?(RecordLID) ? l.get_value(hash[target].as(FieldLID), referenced).as(Cell) : nil.as(Cell)}
    end
end

# A pivot over `vt` grouped by its column `group`, Name aggregated - Insert on a header is hyperplane_add at it
private def grouped(vt, group : Int32, aggregate : Int32) : Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell)
    fl = Helper(FieldlistCell).array2table(4, [
        group, Table::Lazy::Pivot::Classes::Row.value, 0, true,
        aggregate, Table::Lazy::Pivot::Classes::Aggregate.value, 0, true])
    Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell).new(vt, Table::Lazy::Raw::Indexed.new(fl, 1))
end

private def column(vt, name : String) : Int32
    (0...vt.size[1]).find { |i| vt.hyperplane_get_name(1, [0, i]) == name }.not_nil!
end

# Cities (in the order given), persons living there, teams referencing persons: the persons VirtualTable shows each
# person's team ("name ◄ teams:team"), so a person without a team (Sauron) is hidden by the join.
private def with_teams(cities : Array(String))
    l, hash = store(<<-EOT)
        cities
        city
        #{cities.join("\n    ")}

        persons
        name    | livesin_city
        Sauron  | Mordor
        Alan    | Boston
        Denny   | Boston

        teams
        team | member_name
        t1   | Alan
        EOT
    c = Configurator(Cell, BaseCell).new(l, hash["persons"])
    c.toggle_expand(c.tree[hash["name"]])
    teams = c.tree[hash["name"]][hash["member"]]
    c.toggle_expand(teams)
    c.toggle_select(c.tree)
    c.toggle_select(teams[hash["team"]])
    {l, hash, c.run}
end

# Cities referenced from two places, persons.livesin and offices.in: the persons VirtualTable shows each person's
# city's office ("livesin ► cities:city ◄ offices:office"), so a person whose city has no office is hidden by the join.
private def with_offices(cities : Array(String), sauron = false)
    l, hash = store(<<-EOT)
        cities
        city
        #{cities.join("\n    ")}

        persons
        name    | livesin_city
        #{sauron ? "Sauron | Mordor\n    " : ""}Alan    | Boston

        offices
        office | in_city
        o1     | Boston
        EOT
    c = Configurator(Cell, BaseCell).new(l, hash["persons"])
    c.toggle_expand(c.tree[hash["livesin"]])
    city = c.tree[hash["livesin"]][hash["city"]]
    c.toggle_expand(city)
    c.toggle_expand(city[hash["city"]])
    office = city[hash["city"]][hash["in"]]
    c.toggle_expand(office)
    c.toggle_select(office[hash["office"]])
    c.toggle_select(c.tree)
    {l, hash, c.run}
end

describe "make_sibling" do
    it "makes a new person for a candidate city a shown person lives in (no in-edge on persons)" do
        l, hash = store(<<-EOT)
            cities
            city
            Graz
            Linz

            persons
            name | livesin_city
            Al   | Graz
            Bo   | Linz
            EOT
        c = Configurator(Cell, BaseCell).new(l, hash["persons"])
        c.toggle_select(c.tree)
        vt = c.run
        livesin = column(vt, "livesin")
        linz = vt[[1, livesin]].as(ReferenceCell(BaseCell))
        vt.hyperplane_add(0, [0, livesin], clusters: {} of Int32 => Cell, candidates: [linz.as(Cell)])
        records(l, hash, "persons", "name", "livesin", "city").should eq([{"Al", "Graz"}, {"Bo", "Linz"}, {nil, "Linz"}])
    end

    it "makes a new team for a person found through the incoming relation, every team and person kept" do
        l, hash, vt = with_teams(["Mordor", "Boston", "Seattle"])
        livesin = column(vt, "livesin")
        boston = vt[[0, livesin]].as(ReferenceCell(BaseCell))
        boston.value.should eq("Boston")
        vt.hyperplane_add(0, [0, livesin], clusters: {} of Int32 => Cell, candidates: [boston.as(Cell)])
        records(l, hash, "persons", "name", "livesin", "city").should eq([{"Sauron", "Mordor"}, {"Alan", "Boston"}, {"Denny", "Boston"}])
        teams = records(l, hash, "teams", "team", "member", "name")
        teams[0].should eq({"t1", "Alan"})
        teams.size.should eq(2)
        {"Alan", "Denny"}.should contain(teams[1][1])
    end

    # The hidden person lives in the first candidate (Mordor): reused, given a new team. Guard (green before).
    it "reuses a hidden person who already lives in the candidate chosen" do
        l, hash, vt = with_teams(["Mordor", "Boston", "Seattle"])
        grouped(vt, column(vt, "livesin"), column(vt, "name")).hyperplane_add(0, [0, 0])
        records(l, hash, "persons", "name", "livesin", "city").should eq([{"Sauron", "Mordor"}, {"Alan", "Boston"}, {"Denny", "Boston"}])
        records(l, hash, "teams", "team", "member", "name").should eq([{"t1", "Alan"}, {nil, "Sauron"}])
    end

    # The first candidate is Seattle, where nobody lives: the hidden person (Mordor) keeps their city
    it "makes a new person rather than move a hidden one to the candidate chosen" do
        l, hash, vt = with_teams(["Seattle", "Boston", "Mordor"])
        grouped(vt, column(vt, "livesin"), column(vt, "name")).hyperplane_add(0, [0, 0])
        records(l, hash, "persons", "name", "livesin", "city").should eq([{"Sauron", "Mordor"}, {"Alan", "Boston"}, {"Denny", "Boston"}, {nil, "Seattle"}])
        records(l, hash, "teams", "team", "member", "name").should eq([{"t1", "Alan"}, {nil, nil}])
    end

    # Cities referenced from two places (persons.livesin and offices.in): each referencing node is constrained
    it "constrains every node referencing a table, a table referenced from two places included" do
        l, hash, vt = with_offices(["Mordor", "Boston", "Seattle"])
        grouped(vt, column(vt, "livesin"), column(vt, "name")).hyperplane_add(0, [0, 0])
        records(l, hash, "persons", "name", "livesin", "city").should eq([{"Alan", "Boston"}, {nil, "Mordor"}])
        records(l, hash, "offices", "office", "in", "city").should eq([{"o1", "Boston"}, {nil, "Mordor"}])
    end

    # The root node has no in-edge, yet a root record hidden by a join elsewhere (Sauron: Mordor has no office) constrains
    # it: the record is still made new - a root record is never found through an in-edge.
    it "makes a new root record when a hidden one constrains the root" do
        l, hash, vt = with_offices(["Mordor", "Boston", "Seattle"], sauron: true)
        vt.size[0].should eq(1) # the precondition: Sauron hidden by the join on offices
        grouped(vt, column(vt, "livesin"), column(vt, "name")).hyperplane_add(0, [0, 0])
        records(l, hash, "persons", "name", "livesin", "city").should eq([{"Sauron", "Mordor"}, {"Alan", "Boston"}, {nil, "Mordor"}])
        records(l, hash, "offices", "office", "in", "city").should eq([{"o1", "Boston"}, {nil, "Mordor"}])
    end

    # The new record's rank is its table's record count + 1, whoever holds a reference: a person without a city
    # (Nobody) counts too, so the new person - not Nobody - is moved to the Rank header's rank
    it "moves the new record to the rank of its header, a record without a reference counted" do
        l, hash = store(<<-EOT)
            cities
            city
            Mordor
            Boston

            persons
            name    | livesin_city
            Alan    | Boston
            Nobody  |
            EOT
        c = Configurator(Cell, BaseCell).new(l, hash["persons"])
        c.toggle_select(c.tree)
        vt = c.run
        fl = Helper(FieldlistCell).array2table(4, [
            0, Table::Lazy::Pivot::Classes::Row.value, 0, true,
            column(vt, "livesin"), Table::Lazy::Pivot::Classes::Row.value, 1, true,
            column(vt, "name"), Table::Lazy::Pivot::Classes::Aggregate.value, 0, true])
        h = Table::Lazy::Pivot::Hierarchic(Cell, BaseCell, FieldlistCell).new(vt, Table::Lazy::Raw::Indexed.new(fl, 1))
        h[[0, 1]].as(ReferenceCell(BaseCell)).value.should eq("Boston") # Alan's city, under Rank 1
        h.hyperplane_add(0, [0, 1])
        records(l, hash, "persons", "name", "livesin", "city").should eq([{nil, "Mordor"}, {"Alan", "Boston"}, {"Nobody", nil}])
    end
end
