require "crexcel"
require "xlsx-parser"
require "spec"
require "../src/global"
require "../src/persistency"
require "../spec/spec_helper"
require "crymble-ui/testing/perf_counters"

include Persistency # to use FieldLID

module SpecHelpers::PersistencyHelper # if we name it SpecHelper::Persistency we get compilation errors in another module / name conflicts with ::Persistency
    def self.singularity_query(l, hash)
        res = l.complex_query({table_lids: [hash["persons"], hash["colors"]], field_lids: [[hash["name"],hash["eyecolor"]], [hash["color"]]], table_joins: [{3,0}], where_not_nil_columns: [] of Int32}, true)
        res.map {|row| [1,2,5,6].map {|i| row[i]} } # keep rank,value,rank,value
    end
end

describe Persistency::Default do
    it "singularities work" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            colors
            color
            Red
            Brown

            persons
            name    | eyecolor_color
            Sauron  | Red
            Samwise | Brown
        EOT
        # normal test
        SpecHelpers::PersistencyHelper.singularity_query(l, hash).should eq([[1, "Sauron", 1  , "Red"], [2, "Samwise", 2  , "Brown"]])
        # singularity #1: removed referenced record
        l.get_value(hash["color"], hash["Red"]).should eq("Red") # field,record -> value
        l.remove_record(hash["colors"], hash["Red"])
        l.get_value(hash["color"], hash["Red"]).should eq("Red") # field,record -> value; still there, only record removed from table linked list; in general, this also needs to be like this (with later access right restrictions)
        SpecHelpers::PersistencyHelper.singularity_query(l, hash).should eq([[1, "Sauron", nil, nil  ], [2, "Samwise", 1  , "Brown"]])
        # singularity #2: removed referenced field, but somewhere the field_lid is still stored (i.e. referencing field)
        l.remove_field(hash["colors"], hash["color"])
        SpecHelpers::PersistencyHelper.singularity_query(l, hash).should eq([[1, "Sauron", nil, nil  ], [2, "Samwise", 1  , nil    ]])
        # singularity #3: removed referenced table: on Perstistency this can only happen when a table_lid is given, which is not valid anymore
        # (since nil as a table_lid is not allowed on the API; hence this case needs to be covered by VT)
        l.remove_table(hash["colors"])
        SpecHelpers::PersistencyHelper.singularity_query(l, hash).should eq([[1, "Sauron", nil, nil  ], [2, "Samwise", nil, nil    ]])
    end
    it "works" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            cities
            city    | liesin
            Mordor  | MiddleEarth
            Shire   | MiddleEarth
            Boston  | USA
            Seattle | USA

            persons
            name    | livesin_city
            Horst   | Mordor
        EOT
        res = l.complex_query({table_lids: [hash["persons"], hash["cities"]], field_lids: [[hash["name"],hash["livesin"]], [hash["city"],hash["liesin"]]], table_joins: [{3,0}], where_not_nil_columns: [] of Int32}, true)
        res[0][0].nil?.should be_false # we do have sth. on the left hand side
        l.remove_record(hash["persons"], res[0][0].as(RecordLID))
        res = l.complex_query({table_lids: [hash["persons"], hash["cities"]], field_lids: [[hash["name"],hash["livesin"]], [hash["city"],hash["liesin"]]], table_joins: [{3,0}], where_not_nil_columns: [] of Int32}, true)
        res[0][0].should eq(nil) # now left hand side is empty
    end
    it "move_records re-homes records and re-keys into matching fields" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            foo
            a   | b
            a1  | b1
            a2  | b2
            a3  | b3
        EOT
        foo   = hash["foo"].as(TableLID)
        foo_a = hash["a"].as(FieldLID)
        # a structure-matching target (two value fields), built as the UX/test layer would
        bar   = l.add_table("bar")
        bar_a = l.add_field(bar, "a")
        l.add_field(bar, "b")
        r1, r2, r3 = l.get_record_lids(foo)
        # move the MIDDLE record, then the (new) tail — exercises source tail-repair + growing target tail
        l.move_records([r2], foo, bar)
        l.get_record_lids(foo).should eq([r1, r3])
        l.get_record_lids(bar).should eq([r2])
        l.move_records([r3], foo, bar)
        l.get_record_lids(foo).should eq([r1])
        l.get_record_lids(bar).should eq([r2, r3])
        # re-key: value lands on the target field once, source cell cleared (no redundancy)
        l.get_value(bar_a, r2).should eq("a2")
        l.get_value(foo_a, r2).should eq(nil)
        # re-home: BelongsTo follows the record
        l.get_table_lid(r2).should eq(bar)
    end
    it "move_records is its own inverse (out then back, incl. save/load)" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            foo
            a   | b
            a1  | b1
            a2  | b2
            a3  | b3
        EOT
        foo = hash["foo"].as(TableLID)
        bar = l.add_table("bar")
        l.add_field(bar, "a"); l.add_field(bar, "b")
        records = l.get_record_lids(foo)
        before  = l.get_table(foo)
        l.move_records(records, foo, bar)                       # all out
        l.get_record_lids(foo).should eq([] of RecordLID)       # source emptied
        l.get_table(bar).map(&.[2..]).should eq(before.map(&.[2..]))  # the values are now in bar
        l.move_records(records, bar, foo)                       # all back, same order
        l.get_record_lids(bar).should eq([] of RecordLID)       # target emptied
        l.get_record_lids(foo).should eq(records)               # chain restored, original order
        l.get_table(foo).should eq(before)                      # ranks + values restored
        commit = l.context.current_commit
        l.load(l.save)                                          # the move's nil/value chain writes serialize cleanly
        l.context.current_commit = commit                       # load resets to RootCommit; re-point at the data
        l.get_table(foo).should eq(before)
    end
    it "move_records preconditions raise ConditionsNotMet" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            foo
            a   | b
            a1  | b1
            a2  | b2

            otherfoo
            x   | y
            x1  | y1
        EOT
        foo   = hash["foo"].as(TableLID)
        other = hash["otherfoo"].as(TableLID)            # 2 value fields -> structurally matches foo
        r     = l.get_record_lids(foo)
        foreign = l.get_record_lids(other)[0]
        bar1  = l.add_table("bar1"); l.add_field(bar1, "a")            # 1 field -> count mismatch
        cityt = l.add_table("city"); cityf = l.add_field(cityt, "city")
        barref = l.add_table("barref")                                # 2 fields, but field 1 is a reference
        l.add_field(barref, "a", cityf); l.add_field(barref, "b")
        expect_raises(ConditionsNotMet, "Cannot move, no records given; ignoring command")                        { l.move_records([] of RecordLID, foo, bar1) }
        expect_raises(ConditionsNotMet, "Cannot move records into the same table; ignoring command")              { l.move_records(r, foo, foo) }
        expect_raises(ConditionsNotMet, "Cannot move, a record is not in the source table; ignoring command")     { l.move_records([foreign], foo, other) }
        expect_raises(ConditionsNotMet, "different field count")                                                  { l.move_records(r, foo, bar1) }
        expect_raises(ConditionsNotMet, "reference shape differs")                                                { l.move_records(r, foo, barref) }
    end
    it "dumping works" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            cities
            city    | liesin
            Mordor  | MiddleEarth
            Shire   | MiddleEarth
            Boston  | USA
            Seattle | USA

            persons
            name    | livesin_city
            Sauron  | Mordor
            Samwise | Shire
            Alan    | Boston
            Denny   | Boston
            Stale   | Boston
            Nil     | nil
        EOT
        x = TableWriter(Persistency::Default,Persistency::Cell).new(l).dump
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << x
        l.complex_query({table_lids: [hash["persons"], hash["cities"]], field_lids: [[hash["name"],hash["livesin"]], [hash["city"],hash["liesin"]]], table_joins: [{3,0}], where_not_nil_columns: [0,4]}, false).should eq( # LHS => RHS
        [[12 , 1 , "Sauron" , 5      , 5  , 1  , "Mordor" , "MiddleEarth"],
        [13 , 2  , "Samwise", 6      , 6  , 2  , "Shire"  , "MiddleEarth"],
        [14 , 3  , "Alan"   , 7      , 7  , 3  , "Boston" , "USA" ],
        [15 , 4  , "Denny"  , 7      , 7  , 3  , "Boston" , "USA" ],
        [16 , 5  , "Stale"  , 7      , 7  , 3  , "Boston" , "USA" ],
        [17 , 6  , "Nil"    , nil    , nil, nil, nil      , nil ],
        [nil, nil, nil      , nil    , 8  , 4  , "Seattle", "USA" ]])
    end
    it "works" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            cities
            city    | liesin
            Mordor  | MiddleEarth
            Shire   | MiddleEarth
            Boston  | USA
            Seattle | USA

            persons
            name    | livesin_city
            Sauron  | Mordor
            Samwise | Shire
            Alan    | Boston
            Denny   | Boston
            Stale   | Boston
            Nil     | nil
        EOT

        l.set_value(hash["livesin"], hash["Stale"], 1234i64)
        l.set_value(hash["livesin"], hash["Nil"], nil)

        l.complex_query({table_lids: [hash["persons"], hash["cities"]], field_lids: [[hash["name"],hash["livesin"]], [hash["city"],hash["liesin"]]], table_joins: [{3,0}], where_not_nil_columns: [0,4]}, false).should eq( # LHS => RHS
        [[12 , 1 , "Sauron" , 5      , 5  , 1  , "Mordor" , "MiddleEarth"],
        [13 , 2  , "Samwise", 6      , 6  , 2  , "Shire"  , "MiddleEarth"],
        [14 , 3  , "Alan"   , 7      , 7  , 3  , "Boston" , "USA" ],
        [15 , 4  , "Denny"  , 7      , 7  , 3  , "Boston" , "USA" ],
        [16 , 5  , "Stale"  , 1234i64, nil, nil, nil      , nil ],
        [17 , 6  , "Nil"    , nil    , nil, nil, nil      , nil ],
        [nil, nil, nil      , nil    , 8  , 4  , "Seattle", "USA" ]])

        l.complex_query({table_lids: [hash["cities"], hash["persons"]], field_lids: [[hash["city"],hash["liesin"]], [hash["name"],hash["livesin"]]], table_joins: [{0,3}], where_not_nil_columns: [0,4]}, false).should eq( # RHS => LHS
        [[5  , 1  , "Mordor" , "MiddleEarth", 12 , 1  , "Sauron" , 5],
        [6  , 2  , "Shire"  , "MiddleEarth", 13 , 2  , "Samwise", 6],
        [7  , 3  , "Boston" , "USA"        , 14 , 3  , "Alan"   , 7],
        [7  , 3  , "Boston" , "USA"        , 15 , 4  , "Denny"  , 7],
        [8  , 4  , "Seattle", "USA"        , nil, nil, nil      , nil],
        [nil, nil, nil      , nil          , 16 , 5  , "Stale"  , 1234i64],
        [nil, nil, nil      , nil          , 17 , 6  , "Nil"    , nil]])

        l.get_table(MetaFieldLIDs::TableLastTable).should eq([[hash["cities"], 1, "cities"], [hash["persons"], 2, "persons"]])
    end
    it "works" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            tab
            col
            some
            thing
            nil
        EOT
        query = {table_lids: [hash["tab"]], field_lids: [[hash["col"]]], table_joins: [] of {Int32,Int32}, where_not_nil_columns: [] of Int32}
        l.complex_query(query, false).size.should eq(3)
        l.complex_query(query, true).size.should eq(3)
        query[:where_not_nil_columns] << 2
        l.complex_query(query, false).size.should eq(2)
        l.complex_query(query, true).size.should eq(2)
    end
    it "testing move" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            tab
            col
            some
            thing
            nil
        EOT
        l.get_table(hash["tab"]).should eq([[4, 1, "some"], [5, 2, "thing"], [6, 3, nil]])
        l.move_record_by_rank(hash["tab"], 1, 2)
        l.get_table(hash["tab"]).should eq([[5, 1, "thing"], [4, 2, "some"], [6, 3, nil]])
        l.move_record_by_rank(hash["tab"], 1, 3)
        l.get_table(hash["tab"]).should eq([[4, 1, "some"], [6, 2, nil], [5, 3, "thing"]])
        l.move_record_by_rank(hash["tab"], 1, 4)
        l.get_table(hash["tab"]).should eq([[6, 1, nil], [5, 2, "thing"], [4, 3, "some"]])
        l.move_record_by_rank(hash["tab"], 3, 2)
        l.get_table(hash["tab"]).should eq([[6, 1, nil], [4, 2, "some"], [5, 3, "thing"]])
        l.move_record_by_rank(hash["tab"], 3, 1)
        l.get_table(hash["tab"]).should eq([[5, 1, "thing"], [6, 2, nil], [4, 3, "some"]])
        l.move_record_by_rank(hash["tab"], 3, 0)
        l.get_table(hash["tab"]).should eq([[4, 1, "some"], [5, 2, "thing"], [6, 3, nil]])
        l.move_record_by_rank(hash["tab"], 1, 1)
        l.get_table(hash["tab"]).should eq([[4, 1, "some"], [5, 2, "thing"], [6, 3, nil]])
        l.move_record_by_rank(hash["tab"], 2, 2)
        l.get_table(hash["tab"]).should eq([[4, 1, "some"], [5, 2, "thing"], [6, 3, nil]])
        l.move_record_by_rank(hash["tab"], 3, 3)
        l.get_table(hash["tab"]).should eq([[4, 1, "some"], [5, 2, "thing"], [6, 3, nil]])
    end
    it "works" do
        data = [%w(first second third),["1",2,42.3],[4,nil,6],[7,8,9]]
        # first, write data to .xlsx
        file = File.tempname(".xlsx")
        workbook = Crexcel::Workbook.new(file)
        worksheet = workbook.add_worksheet("test")
        data.each.with_index do |row, i|
            worksheet.write_row(i, row)
        end
        workbook.close
        l = Persistency::Default.new
        # second, import .xlsx
        table_lid = l.import(file, "test")
        # third, export .xlsx
        l.export(file, table_lid)
        # fourth, read .xlsx back in
        book = XlsxParser::Book.new(file)
        res = book.sheets[0].rows.map(&.values).to_a
        # fifth, compare with original data
        res.should eq(data)

        ref_old = l.get_table(table_lid)
        ref_old_commit = l.context.current_commit
        ref_new_commit = l.close_and_add_commit

        ref = l.get_table(table_lid).transpose[2..-1].transpose # remove RecordLID and Rank
        ref.should eq([["1", 2, 42.3], [4, nil, 6], [7, 8, 9]])

        l.add_record(table_lid)
        l.get_table(table_lid).transpose[2..-1].transpose.should eq([["1", 2, 42.3], [4, nil, 6], [7, 8, 9], [nil, nil, nil]])

        table_lid2 = l.import(file, "test")
        # l.get_table(table_lid2)

        # check that querying commit table is independent of current commit
        l.get_field(MetaFieldLIDs::RootCommit).should eq({ref_old_commit=>MetaFieldLIDs::RootCommit, ref_new_commit=>ref_old_commit}) # test #1
        version = l.version
        l.context.current_commit = ref_old_commit
        l.version.should eq(version) # changing current commit shouldn't change the version
        l.get_field(MetaFieldLIDs::RootCommit).should eq({ref_old_commit=>MetaFieldLIDs::RootCommit, ref_new_commit=>ref_old_commit}) # test #2

        l.get_table(table_lid).should eq(ref_old)

        ref = l.get_table(table_lid)
        ref.transpose[2..-1].transpose.should eq([["1", 2, 42.3], [4, nil, 6], [7, 8, 9]])
        l.context.current_commit.should eq(ref_old_commit)

        l.get_table(12345678).should eq(Array(Array(Cell)).new)
    end
    it "works" do
        l = Persistency::Default.new
        table = l.add_table("foo")
        person = l.add_field(table, "person")
        m = l.add_field(table, "mother", person)
        f = l.add_field(table, "father", person)
        l.get_outward_reference(m).should eq(person)
        l.get_inward_references(person).should eq([m,f])
        l.get_table_lid(person).should eq(table)
        l.get_table_lid(m).should eq(table)
        l.get_table_lid(f).should eq(table)
    end
    it "refers_to_kind / has_outward_reference? classify a field-targeted reference and a value field" do
        l = Persistency::Default.new
        users = l.add_table("Users")
        roles = l.add_table("Roles")
        name = l.add_field(users, "name")
        # Classic field-targeted reference.
        owner_field = l.add_field(roles, "owner", name)
        l.refers_to_kind(owner_field).should eq(:field)
        l.has_outward_reference?(owner_field).should be_true
        l.get_outward_reference(owner_field).should eq(name)
        # Plain value field: no reference of either kind.
        addr = l.add_field(users, "addr")
        l.refers_to_kind(addr).should be_nil
        l.has_outward_reference?(addr).should be_false
    end

    it "bulk_link_records! creates one link row per (a_record, b_record) pair, idempotently" do
        # The foundation for the m:n bulk-link UX: in A's shape with an
        # A ← L → B expansion, the user filters B's shape to a target set
        # and invokes "link all visible to this A". Under the hood this
        # primitive does the multi-record creation in one go, skipping
        # pairs that already have a link row (so the user can run the
        # action repeatedly without piling up duplicates).
        l = Persistency::Default.new
        users = l.add_table("Users")
        uname = l.add_field(users, "name")
        a1 = l.add_record(users); l.set_value(uname, a1, "Alice")
        a2 = l.add_record(users); l.set_value(uname, a2, "Bob")
        tags = l.add_table("Tags")
        tname = l.add_field(tags, "name")
        t1 = l.add_record(tags); l.set_value(tname, t1, "red")
        t2 = l.add_record(tags); l.set_value(tname, t2, "green")
        t3 = l.add_record(tags); l.set_value(tname, t3, "blue")
        t4 = l.add_record(tags); l.set_value(tname, t4, "yellow")
        link = l.add_table("UserTags")
        user_ref = l.add_field(link, "user", uname)
        tag_ref  = l.add_field(link, "tag",  tname)
        l.get_record_lids(link).size.should eq(0)

        created = l.bulk_link_records!(link, user_ref, a1, tag_ref, [t1, t2, t3])
        created.size.should eq(3)
        l.get_record_lids(link).size.should eq(3)
        # Each created row links Alice to one of the three tags.
        created.each do |lid|
            l.get_value(user_ref, lid).should eq(a1)
        end
        created.map { |lid| l.get_value(tag_ref, lid) }.to_set.should eq(Set{t1.as(Cell), t2.as(Cell), t3.as(Cell)})

        # Idempotent: re-running with the same (a, b) pairs creates nothing.
        l.bulk_link_records!(link, user_ref, a1, tag_ref, [t1, t2, t3]).should eq([] of RecordLID)
        l.get_record_lids(link).size.should eq(3)

        # Partial overlap: only the previously-unseen pair (a1, t4) gets a
        # fresh row. (a1, t2) is skipped because it already exists.
        added = l.bulk_link_records!(link, user_ref, a1, tag_ref, [t2, t4])
        added.size.should eq(1)
        l.get_value(tag_ref, added.first).should eq(t4)
        l.get_record_lids(link).size.should eq(4)

        # The (a, b) match is identity-keyed both ways: linking Bob to the
        # same tag set doesn't collide with Alice's links.
        bob_added = l.bulk_link_records!(link, user_ref, a2, tag_ref, [t1, t2])
        bob_added.size.should eq(2)
        l.get_record_lids(link).size.should eq(6)
    end
    it "testing VT and Persistency commits" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            people
            name
            A
            B
            C
        EOT
        context = l.context
        l.load(l.save) # testing load&save
        l.context = context
        l.get_table(hash["people"]).should eq([[4, 1, "A"], [5, 2, "B"], [6, 3, "C"]])
        frozen = l.context.current_commit
        l.close_and_add_commit
        l.move_record_by_rank(hash["people"], 2, 1)
        l.get_table(hash["people"]).should eq([[5, 1, "B"], [4, 2, "A"], [6, 3, "C"]])
        l.context.current_commit = frozen # rolling back
        l.get_table(hash["people"]).should eq([[4, 1, "A"], [5, 2, "B"], [6, 3, "C"]])
        l.load(l.save) # testing load&save
        l.context = context
        l.get_table(hash["people"]).should eq([[4, 1, "A"], [5, 2, "B"], [6, 3, "C"]])
    end
    it "testing factor out & in" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            persons
            name    | livesin
            Sauron  | Mordor
            Samwise | Shire
            Alan    | Boston
            Denny   | Boston
        EOT
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , "Mordor"],
            [2, "Samwise", "Shire" ],
            [3, "Alan"   , "Boston"],
            [4, "Denny"  , "Boston"]
        ])
        # prepare a new table to take the reference
        table_lid2 = l.add_table("cities")
        field_lid2 = l.add_field(table_lid2, "city")
        # first test: we factor out into empty table
        l.factor_out_reference(hash["persons"], hash["livesin"], table_lid2, field_lid2).should eq(false)
        cities = l.get_table(table_lid2)
        cities.map(&.[1..]).should eq([
            [1, "Boston"],
            [2, "Mordor"],
            [3, "Shire" ]
        ])
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , cities[1][0]], # now having proper references (RecordLIDs)
            [2, "Samwise", cities[2][0]],
            [3, "Alan"   , cities[0][0]],
            [4, "Denny"  , cities[0][0]]
        ])
        # undoing, i.e. removing the reference again
        l.factor_in_reference(hash["persons"], hash["livesin"])
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , "Mordor"],
            [2, "Samwise", "Shire" ],
            [3, "Alan"   , "Boston"],
            [4, "Denny"  , "Boston"]
        ])
        # doing the inital factor out again, target table should not change
        l.factor_out_reference(hash["persons"], hash["livesin"], table_lid2, field_lid2).should eq(false)
        cities = l.get_table(table_lid2)
        cities.map(&.[1..]).should eq([
            [1, "Boston"],
            [2, "Mordor"],
            [3, "Shire" ]
        ])
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , cities[1][0]],
            [2, "Samwise", cities[2][0]],
            [3, "Alan"   , cities[0][0]],
            [4, "Denny"  , cities[0][0]]
        ])
        # test factor_in with deleted referenced table
        l.remove_table(table_lid2)
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , cities[1][0]], # VT would show "(no reference)"
            [2, "Samwise", cities[2][0]],
            [3, "Alan"   , cities[0][0]],
            [4, "Denny"  , cities[0][0]]
        ])
        l.factor_in_reference(hash["persons"], hash["livesin"])
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , "Mordor"],
            [2, "Samwise", "Shire" ],
            [3, "Alan"   , "Boston"],
            [4, "Denny"  , "Boston"]
        ])
    end
    it "moving field outwards and inwards works - good case" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            cities
            city    | liesin
            Mordor  | MiddleEarth
            Shire   | MiddleEarth
            Boston  | USA
            Seattle | USA
            Munich  | Germany

            persons
            name    | livesin_city | sth
            Sauron  | Mordor       | a
            Samwise | Shire        | b
            Alan    | Boston       | c
            Denny   | Boston       | c
            Stale   | Boston       | nil
        EOT
        # first we test #move_field_outwards (on partially defined data)
        field_lid = l.move_field_outwards(hash["persons"], hash["livesin"], hash["cities"], hash["sth"])
        cities = l.get_table(hash["cities"])
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , cities[0][0]], # "sth" is removed...
            [2, "Samwise", cities[1][0]],
            [3, "Alan"   , cities[2][0]],
            [4, "Denny"  , cities[2][0]],
            [5, "Stale"  , cities[2][0]]
        ])
        l.get_table(hash["cities"]).map(&.[1..]).should eq([
            [1, "Mordor" , "MiddleEarth", "a"], # ... and now "sth" shows up here
            [2, "Shire"  , "MiddleEarth", "b"],
            [3, "Boston" , "USA"        , "c"],
            [4, "Seattle", "USA"        , nil],
            [5, "Munich" , "Germany"    , nil]
        ])
        l.set_value(field_lid, cities[4][0].as(RecordLID), "hi") # we insert a unreferenced element
        # then we test #move_field_inwards (and see filling up)
        field_lid = l.move_field_inwards(hash["persons"], hash["livesin"], hash["cities"], field_lid)
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , cities[0][0], "a"], # "sth" showing up here again
            [2, "Samwise", cities[1][0], "b"],
            [3, "Alan"   , cities[2][0], "c"],
            [4, "Denny"  , cities[2][0], "c"],
            [5, "Stale"  , cities[2][0], "c"] # this gets filled
        ])
        l.get_table(hash["cities"]).map(&.[1..]).should eq([
            [1, "Mordor" , "MiddleEarth", nil ],
            [2, "Shire"  , "MiddleEarth", nil ],
            [3, "Boston" , "USA"        , nil ],
            [4, "Seattle", "USA"        , nil ],
            [5, "Munich" , "Germany"    , "hi"]
        ])
        # user can manually drop the original "sth" column
    end
    it "moving field outwards works - bad case" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            cities
            city    | liesin
            Mordor  | MiddleEarth
            Shire   | MiddleEarth
            Boston  | USA
            Seattle | USA

            persons
            name    | livesin_city | sth
            Sauron  | Mordor       | a
            Samwise | Shire        | b
            Alan    | Boston       | d
            Denny   | Boston       | c
            Stale   | Boston       | c
        EOT
        expect_raises(ConditionsNotMet, "Cannot move, field 'sth' cannot have several values at once, e.g. at 'Boston' both 'd' and 'c'; ignoring command") do
            field_lid = l.move_field_outwards(hash["persons"], hash["livesin"], hash["cities"], hash["sth"])
        end
        # and checking that nothing was changed
        cities = l.get_table(hash["cities"])
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , cities[0][0], "a"],
            [2, "Samwise", cities[1][0], "b"],
            [3, "Alan"   , cities[2][0], "d"],
            [4, "Denny"  , cities[2][0], "c"],
            [5, "Stale"  , cities[2][0], "c"]
        ])
        l.get_table(hash["cities"]).map(&.[1..]).should eq([
            [1, "Mordor"  , "MiddleEarth" ],
            [2, "Shire"   , "MiddleEarth" ],
            [3, "Boston"  , "USA"         ],
            [4, "Seattle" , "USA"         ]
        ])
    end
    it "move_field works" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            persons
            name    | livesin | sth
            Sauron  | Mordor  | A
            Samwise | Shire   | B
            Alan    | Boston  | C
            Denny   | Boston  | D
        EOT
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , "Mordor", "A"],
            [2, "Samwise", "Shire" , "B"],
            [3, "Alan"   , "Boston", "C"],
            [4, "Denny"  , "Boston", "D"]
        ])
        l.move_field(hash["persons"], hash["sth"], hash["name"]) # replaces "name"'s position, moving forward
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "A", "Sauron" , "Mordor"],
            [2, "B", "Samwise", "Shire" ],
            [3, "C", "Alan"   , "Boston"],
            [4, "D", "Denny"  , "Boston"]
        ])
        l.move_field(hash["persons"], hash["sth"], hash["livesin"]) # replaces "livesin"'s position, moving backward
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , "Mordor", "A"],
            [2, "Samwise", "Shire" , "B"],
            [3, "Alan"   , "Boston", "C"],
            [4, "Denny"  , "Boston", "D"]
        ])
    end
    it "merge_fields works - good case" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            persons
            name    | sth | dummy | else
            Sauron  | A   | 1     | nil
            Samwise | B   | 2     | B
            Alan    | C   | 3     | C
            Denny   | nil | 4     | D
        EOT
        l.merge_fields(hash["persons"], hash["sth"], hash["else"])
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , 1, "A"],
            [2, "Samwise", 2, "B"],
            [3, "Alan"   , 3, "C"],
            [4, "Denny"  , 4, "D"]
        ])
    end
    it "merge_fields works - bad case" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            persons
            name    | sth | dummy | else
            Sauron  | A   | 1     | nil
            Samwise | B   | 2     | B
            Alan    | C   | 3     | C
            Denny   | C   | 4     | D
        EOT
        expect_raises(ConditionsNotMet, "Cannot merge, e.g. values 'C' and 'D' are different; ignoring command") do
            l.merge_fields(hash["persons"], hash["sth"], hash["else"])
        end
        l.get_table(hash["persons"]).map(&.[1..]).should eq([
            [1, "Sauron" , "A", 1, nil],
            [2, "Samwise", "B", 2, "B"],
            [3, "Alan"   , "C", 3, "C"],
            [4, "Denny"  , "C", 4, "D"]
        ])
    end
    it "sparse get_field only lists non-nil values" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            colors
            color  | sth
            Red    | nil
            Brown  | a
        EOT
        tab = l.get_table(hash["colors"])
        l.get_field(hash["sth"]).should eq({tab[1][0] => "a"})
        l.set_value(hash["sth"], tab[0][0].as(RecordLID), "x")
        l.get_field(hash["sth"]).should eq({tab[1][0] => "a", tab[0][0] => "x"})
        l.set_value(hash["sth"], tab[0][0].as(RecordLID), nil)
        l.get_field(hash["sth"]).should eq({tab[1][0] => "a"})
    end
    it "associate_fields and dissociate_fields works" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            allocations
            day       | Alice | Bob | Carol | mux | value
            Monday    | x     | x   | x     |     |
            Tuesday   |       | x   |       |     |
            Wednesday |       | x   | x     |     |
        EOT
        l.get_table(hash["allocations"]).map(&.[1..]).should eq([
            [1, "Monday"   , "x", "x", "x", nil, nil],
            [2, "Tuesday"  , nil, "x", nil, nil, nil],
            [3, "Wednesday", nil, "x", "x", nil, nil]
        ])
        l.associate_fields(hash["allocations"], [hash["Alice"], hash["Bob"], hash["Carol"]], hash["mux"], hash["value"])
        l.get_table(hash["allocations"]).map(&.[2..]).sort.should eq([
            ["Monday"   , "Alice", "x"],
            ["Monday"   , "Bob"  , "x"],
            ["Monday"   , "Carol", "x"],
            ["Tuesday"  , "Bob"  , "x"],
            ["Wednesday", "Bob"  , "x"],
            ["Wednesday", "Carol", "x"]
        ])
        l.dissociate_fields(hash["allocations"], hash["mux"], hash["value"])
        l.get_table(hash["allocations"]).map(&.[1..]).should eq([ # this is back from where we started
            [1, "Monday"   , "x", "x", "x"],
            [2, "Tuesday"  , nil, "x", nil],
            [3, "Wednesday", nil, "x", "x"]
        ])
    end
    it "stepwise associate_fields works" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            allocations
            day       | Alice | Bob | Carol | mux | value
            Monday    | x     | x   | x     |     |
            Tuesday   |       | x   |       |     |
            Wednesday |       | x   | x     |     |
        EOT
        l.associate_fields(hash["allocations"], [hash["Alice"]], hash["mux"], hash["value"]) # three steps - or two - same result at the end
        l.get_table(hash["allocations"]).map(&.[2..]).sort.should eq([
            ["Monday"   , "x", "x", "Alice", "x"],
            ["Tuesday"  , "x", nil, nil    , nil],
            ["Wednesday", "x", "x", nil    , nil]
        ])
        l.associate_fields(hash["allocations"], [hash["Bob"]], hash["mux"], hash["value"])
        l.get_table(hash["allocations"]).map(&.[2..]).sort.should eq([
            ["Monday"   , "x", "Alice", "x"], # Monday+Carol still in (part of the context)
            ["Monday"   , "x", "Bob"  , "x"], # here we see a repetition of Monday+Carol (first row)
            ["Tuesday"  , nil, "Bob"  , "x"],
            ["Wednesday", "x", "Bob"  , "x"]
        ])
        l.associate_fields(hash["allocations"], [hash["Carol"]], hash["mux"], hash["value"])
        l.get_table(hash["allocations"]).map(&.[2..]).sort.should eq([
            ["Monday"   , "Alice", "x"],
            ["Monday"   , "Bob"  , "x"],
            ["Monday"   , "Carol", "x"], # must show up only once
            ["Tuesday"  , "Bob"  , "x"],
            ["Wednesday", "Bob"  , "x"],
            ["Wednesday", "Carol", "x"]
        ])
    end
    it "associate_fields field and record singularities work" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            allocations
            day       | Alice | Bob | Carol | mux | value
            Monday    |       |     |       |     |
            Tuesday   |       |     |       |     |
            Wednesday |       |     |       |     |
        EOT
        l.associate_fields(hash["allocations"], [hash["Alice"], hash["Bob"], hash["Carol"]], hash["mux"], hash["value"])
        l.get_table(hash["allocations"]).map(&.[2..]).sort.should eq([
            [nil        , "Alice", nil],
            [nil        , "Bob"  , nil],
            [nil        , "Carol", nil],
            ["Monday"   , nil    , nil], # since we operate in one table, we have to insert dummy (nil) entries in order not to lose ex-field names (A/B/C)
            ["Tuesday"  , nil    , nil], # likewise record contexts (Mo/Tu/We) should not be lost
            ["Wednesday", nil    , nil]
        ])
    end
    it "associate_fields record singularities work" do
        l = Persistency::Default.new
        hash = Hash(String, FieldLID|TableLID|RecordLID).new
        help = TableReader(Persistency::Default,Persistency::Cell).new(l, hash)
        help << <<-EOT
            allocations
            day       | Alice | Bob | Carol | mux | value
        EOT
        l.associate_fields(hash["allocations"], [hash["Alice"], hash["Bob"], hash["Carol"]], hash["mux"], hash["value"])
        l.get_table(hash["allocations"]).map(&.[2..]).sort.should eq([
            [nil, "Alice", nil],
            [nil, "Bob"  , nil],
            [nil, "Carol", nil]
        ])
    end
    it "simple branches work" do # see booklet 14.3.2025
        commits = [MetaFieldLIDs::RootCommit]
        l = Persistency::Default.new
        commits << l.context.current_commit # 1, done by Basic constructor
        l.context.current_commit = commits[0]
        commits << l.close_and_add_commit # 2
        commits << l.close_and_add_commit # 3
        l.context.current_commit = commits[2]
        commits << l.close_and_add_commit # 4
        l.context.current_commit = commits[3]
        commits << l.close_and_add_commit # 5
        commits << l.close_and_add_commit # 6
        l.context.current_commit = commits[5]
        commits << l.close_and_add_commit # 7
        commits << l.close_and_add_commit # 8
        commits << l.close_and_add_commit # 9
        l.context.current_commit = commits[6]
        commits << l.close_and_add_commit # 10
        l.context.current_commit = commits[2] # current commit doesn't matter for following queries
        l.get_commit_path(commits[ 1]).should eq([0,1].map {|el| commits[el]})
        l.get_commit_path(commits[10]).should eq([0,2,3,5,6,10].map {|el| commits[el]})
        l.get_commit_path(commits[ 4]).should eq([0,2,4].map {|el| commits[el]})
        l.get_commit_path(commits[ 9]).should eq([0,2,3,5,7,8,9].map {|el| commits[el]})
        l.get_ordered_commit_leaves.should eq([1,10,4,9].map {|el| commits[el]})
    end
    it "special works" do
        l = Persistency::Default.new
        l.set_special("foo", "bar")
        l.get_special("foo").should eq("bar")
        l.load(l.save)
        l.get_special("foo").should eq("bar")
    end

    # === Phase 0: meta/net read-path separation ===
    # Background: Context.root_commit clamps the visible commit path for reads.
    # Setting root == current should yield exactly [current]. The earlier impl
    # had a bug walking past root when both were the same commit.

    it "get_commit_path with root==current yields single-commit path" do
        # Two commits, both with writes to the SAME cell but different values.
        # root=current=C → path=[C] only → get_value sees the write at C.
        l = Persistency::Default.new
        table = l.add_table("t")
        field = l.add_field(table, "f", nil)
        record = l.add_record(table)
        l.set_value(field, record, "old")  # lands on whatever commit is currently open
        commit_a = l.context.current_commit
        l.close_and_add_commit              # new open commit
        commit_b = l.context.current_commit
        l.set_value(field, record, "new")  # lands on commit_b
        # Clamp root=current=commit_b → path should be [commit_b] → get_value sees "new"
        l.context.root_commit = commit_b
        l.context.current_commit = commit_b
        l.get_value(field, record).should eq("new")
        # Clamp root=current=commit_a → path should be [commit_a] → get_value sees "old"
        l.context.root_commit = commit_a
        l.context.current_commit = commit_a
        l.get_value(field, record).should eq("old")
    end

    it "net read clamp with root=parent,current=open hides pre-parent writes" do
        l = Persistency::Default.new
        table = l.add_table("t")
        field = l.add_field(table, "f", nil)
        record = l.add_record(table)
        l.set_value(field, record, "oldest")  # on whatever commit is open
        l.close_and_add_commit
        parent_commit = l.context.current_commit
        l.close_and_add_commit
        open_commit = l.context.current_commit
        l.set_value(field, record, "newest")  # lands on open_commit
        # Clamp net path to [open_commit] only: should see "newest"
        l.context.root_commit = open_commit
        l.context.current_commit = open_commit
        l.get_value(field, record).should eq("newest")
        # Clamp to [parent_commit]: no writes at parent → returns nil
        l.context.root_commit = parent_commit
        l.context.current_commit = parent_commit
        l.get_value(field, record).should be_nil
    end

    it "meta-read default metadata_root_commit stays unclamped under net clamp" do
        l = Persistency::Default.new
        table = l.add_table("sales")
        field = l.add_field(table, "amount", nil)
        record = l.add_record(table)
        l.close_and_add_commit
        open_commit = l.context.current_commit
        l.set_value(field, record, 42i64)
        # Clamp net to [open_commit] only, leave metadata_root_commit at default
        l.context.root_commit = open_commit
        l.context.current_commit = open_commit
        # Meta-field reads (Names, BelongsTo) still return values written in earlier commits
        l.get_value(MetaFieldLIDs::Names, table).should eq("sales")
        l.get_value(MetaFieldLIDs::Names, field).should eq("amount")
    end

    it "metadata_root_commit clamps only meta reads, not net reads" do
        l = Persistency::Default.new
        table = l.add_table("t")
        field = l.add_field(table, "f", nil)
        record = l.add_record(table)
        l.close_and_add_commit
        mid = l.context.current_commit
        l.set_value(field, record, "v")  # net write at a later commit
        later = l.context.current_commit
        # Clamp meta to [mid..later] — schema writes from the initial commit become invisible
        l.context.metadata_root_commit = mid
        l.get_value(MetaFieldLIDs::Names, table).should be_nil  # name was written before mid
        # Net read unaffected
        l.get_value(field, record).should eq("v")
    end

    # === Phase 2: changes_in_open_commit summary ===

    it "changes_in_open_commit is empty on fresh persistency (no writes yet)" do
        l = Persistency::Default.new
        # No commits closed; context.current_commit == RootCommit
        l.changes_in_open_commit.empty?.should be_true
    end

    it "changes_in_open_commit counts cell edits by owning table" do
        l = Persistency::Default.new
        table_a = l.add_table("A")
        field_a = l.add_field(table_a, "f_a", nil)
        rec_a = l.add_record(table_a)
        table_b = l.add_table("B")
        field_b = l.add_field(table_b, "f_b", nil)
        rec_b = l.add_record(table_b)
        l.close_and_add_commit  # open commit for pending edits
        l.set_value(field_a, rec_a, "x1")
        l.set_value(field_a, rec_a, "x2")  # second write on same cell (still one entry at this commit)
        l.set_value(field_b, rec_b, "y1")
        changes = l.changes_in_open_commit
        changes.size.should eq(2)
        changes[table_a].cells_changed.should eq(1)
        changes[table_b].cells_changed.should eq(1)
        changes[table_a].records_added.should eq(0)
        changes[table_a].fields_added.should eq(0)
    end

    it "changes_in_open_commit counts record additions" do
        l = Persistency::Default.new
        table = l.add_table("T")
        l.add_field(table, "f", nil)
        l.close_and_add_commit  # seal baseline
        l.add_record(table)
        l.add_record(table)
        changes = l.changes_in_open_commit
        changes[table].records_added.should eq(2)
    end

    it "changes_in_open_commit counts field additions" do
        l = Persistency::Default.new
        table = l.add_table("T")
        l.close_and_add_commit  # seal baseline (table exists, no fields yet)
        l.add_field(table, "new_field", nil)
        changes = l.changes_in_open_commit
        changes[table].fields_added.should eq(1)
    end

    it "changes_in_open_commit counts record removals (records_removed)" do
        l = Persistency::Default.new
        table = l.add_table("T")
        f = l.add_field(table, "f", nil)
        r1 = l.add_record(table)
        r2 = l.add_record(table)
        l.set_value(f, r1, "v1")
        l.set_value(f, r2, "v2")
        l.close_and_add_commit  # seal baseline; r1, r2 belong to table
        l.remove_record(table, r1)  # one removal in open commit
        changes = l.changes_in_open_commit
        changes[table].records_removed.should eq(1)
        changes[table].records_added.should eq(0)
    end

    it "changes_in_open_commit counts field removals (fields_removed)" do
        l = Persistency::Default.new
        table = l.add_table("T")
        f = l.add_field(table, "f", nil)
        l.close_and_add_commit  # seal baseline
        l.remove_field(table, f)
        changes = l.changes_in_open_commit
        changes[table].fields_removed.should eq(1)
        changes[table].fields_added.should eq(0)
    end

    it "changes_in_open_commit attributes a removal to the original table" do
        # Remove a record at the open commit; attribution should land on the
        # table the record belonged to BEFORE the removal (BelongsTo wrote nil
        # at target — we have to look at the prior non-nil value).
        l = Persistency::Default.new
        table_a = l.add_table("A")
        l.add_field(table_a, "f", nil)
        rec_a = l.add_record(table_a)
        table_b = l.add_table("B")
        l.add_field(table_b, "f", nil)
        l.add_record(table_b)
        l.close_and_add_commit
        l.remove_record(table_a, rec_a)
        changes = l.changes_in_open_commit
        changes[table_a]?.try(&.records_removed).should eq(1)
        changes[table_b]?.try(&.records_removed).should eq(nil)  # untouched
    end
    it "changes_in_open_commit shows a record move as removed-from-source + added-to-target" do
        l = Persistency::Default.new
        src = l.add_table("src"); sa = l.add_field(src, "a")
        r = l.add_record(src); l.set_value(sa, r, "x")
        dst = l.add_table("dst"); l.add_field(dst, "a")
        l.close_and_add_commit
        l.move_records([r], src, dst)
        changes = l.changes_in_open_commit
        changes[src].not_nil!.records_removed.should eq(1) # the record left the source
        changes[dst].not_nil!.records_added.should eq(1)   # and joined the target
        changes[src].not_nil!.cells_changed.should eq(0)   # the re-key is the move, not independent edits
        changes[dst].not_nil!.cells_changed.should eq(0)
        changes[src].not_nil!.records_added.should eq(0)
        changes[dst].not_nil!.records_removed.should eq(0)
    end
    it "changes_in_open_commit attributes a post-move removal to the table the record was in" do
        l = Persistency::Default.new
        src = l.add_table("src"); l.add_field(src, "a")
        r = l.add_record(src)
        dst = l.add_table("dst"); l.add_field(dst, "a")
        l.close_and_add_commit               # C1: r created in src
        l.move_records([r], src, dst)        # C2: r moved to dst (src now in the BelongsTo history)
        l.close_and_add_commit
        l.remove_record(dst, r)              # C3 (target): remove it from dst
        changes = l.changes_in_open_commit
        changes[dst]?.try(&.records_removed).should eq(1)  # attributed to dst (where it was), not src
        changes[src]?.try(&.records_removed).should eq(nil)
    end

    # === Phase 3: selective commit via float_writes ===

    it "float_writes moves cell edits for listed tables to the new commit" do
        l = Persistency::Default.new
        table_a = l.add_table("A")
        field_a = l.add_field(table_a, "f", nil)
        rec_a = l.add_record(table_a)
        table_b = l.add_table("B")
        field_b = l.add_field(table_b, "f", nil)
        rec_b = l.add_record(table_b)
        l.close_and_add_commit  # seal baseline
        from_commit = l.context.current_commit
        l.set_value(field_a, rec_a, "a-new")
        l.set_value(field_b, rec_b, "b-new")
        # Close and allocate next commit
        l.close_and_add_commit
        to_commit = l.context.current_commit
        # Float only A's writes → A moves, B stays
        l.float_writes(from: from_commit, to: to_commit, defer_tables: Set{table_a})
        # Verify A at from → gone, at to → present
        l.context.current_commit = from_commit
        l.get_value(field_a, rec_a).should be_nil
        l.get_value(field_b, rec_b).should eq("b-new")
        l.context.current_commit = to_commit
        l.get_value(field_a, rec_a).should eq("a-new")
        l.get_value(field_b, rec_b).should eq("b-new")  # inherited via path
    end

    it "float_writes atomicity: record-add meta writes float together with cell writes" do
        l = Persistency::Default.new
        table = l.add_table("T")
        field = l.add_field(table, "f", nil)
        l.close_and_add_commit  # baseline
        from_commit = l.context.current_commit
        # In open commit: add new record + initial cell value
        new_rec = l.add_record(table)
        l.set_value(field, new_rec, "v")
        # Close and allocate next commit
        l.close_and_add_commit
        to_commit = l.context.current_commit
        l.float_writes(from: from_commit, to: to_commit, defer_tables: Set{table})
        # At from_commit: new record shouldn't exist (Predecessors/TableLastRecord/BelongsTo all floated)
        l.context.current_commit = from_commit
        l.get_value(field, new_rec).should be_nil
        # At to_commit: new record's cell is visible
        l.context.current_commit = to_commit
        l.get_value(field, new_rec).should eq("v")
    end

    # === cells_written_at / records_with_writes_at ===

    it "cells_written_at returns only user-field writes at target commit" do
        l = Persistency::Default.new
        table = l.add_table("T")
        f1 = l.add_field(table, "f1", nil)
        f2 = l.add_field(table, "f2", nil)
        rec = l.add_record(table)
        l.set_value(f1, rec, "v")
        # All writes above are on the initial open commit.
        target = l.context.current_commit
        written = l.cells_written_at(target)
        written.includes?({f1, rec}).should be_true
        # Meta-field writes (BelongsTo, Names, TableLast*, Predecessors) are NOT
        # included even though they also landed on `target`.
        written.none? { |f, _| f < 0 }.should be_true
        # f2 has no value write yet → not in the set
        written.includes?({f2, rec}).should be_false
    end

    it "cells_written_at result is memoized by version" do
        l = Persistency::Default.new
        table = l.add_table("T")
        f = l.add_field(table, "f", nil)
        rec = l.add_record(table)
        l.set_value(f, rec, "v")
        target = l.context.current_commit
        s1 = l.cells_written_at(target)
        s2 = l.cells_written_at(target)
        # Same-object identity: same version + same commit → cached Set instance.
        s1.same?(s2).should be_true
        # After a write (version bump), result recomputed.
        l.set_value(f, rec, "w")  # same cell, still at `target`
        s3 = l.cells_written_at(target)
        s3.same?(s1).should be_false
        # Content still contains the cell.
        s3.includes?({f, rec}).should be_true
    end

    it "records_with_writes_at includes newly-added records even without user-field writes" do
        l = Persistency::Default.new
        table = l.add_table("T")
        f = l.add_field(table, "f", nil)
        l.close_and_add_commit  # seal setup
        commit = l.context.current_commit
        new_rec = l.add_record(table)  # lands in commit, no cell writes
        records = l.records_with_writes_at(commit, table)
        records.should contain(new_rec)
    end

    it "records_with_writes_at from cell writes in an existing record" do
        l = Persistency::Default.new
        table = l.add_table("T")
        f = l.add_field(table, "f", nil)
        rec = l.add_record(table)
        l.close_and_add_commit
        commit = l.context.current_commit
        l.set_value(f, rec, "v")
        records = l.records_with_writes_at(commit, table)
        records.should contain(rec)
    end

    it "float_writes with empty defer set is a no-op" do
        l = Persistency::Default.new
        table = l.add_table("T")
        field = l.add_field(table, "f", nil)
        rec = l.add_record(table)
        l.close_and_add_commit
        from_commit = l.context.current_commit
        l.set_value(field, rec, "x")
        l.close_and_add_commit
        to_commit = l.context.current_commit
        l.float_writes(from: from_commit, to: to_commit, defer_tables: Set(TableLID).new)
        # Everything stays where it was
        l.context.current_commit = from_commit
        l.get_value(field, rec).should eq("x")
        l.context.current_commit = to_commit
        l.get_value(field, rec).should eq("x")  # still inherited via path
    end

    it "orthogonality: meta clamp doesn't leak into net reads" do
        l = Persistency::Default.new
        table = l.add_table("t")
        field = l.add_field(table, "f", nil)
        record = l.add_record(table)
        l.set_value(field, record, "v1")
        l.close_and_add_commit
        mid = l.context.current_commit
        l.set_value(field, record, "v2")  # lands on mid (it's the open commit)
        # Clamp only meta — net reads unaffected
        l.context.metadata_root_commit = mid  # hide pre-mid meta writes (Names etc.)
        # metadata_commit was auto-synced to mid via current_commit=; force it stays at current
        # Net reads: full path, see latest value
        l.get_value(field, record).should eq("v2")
        # Meta reads: clamped — "f" and "t" names were written pre-mid, invisible now
        l.get_value(MetaFieldLIDs::Names, field).should be_nil
    end
end

describe "Persistency::Generic::ImExport#import_rows" do
    it "builds a table from parsed rows, with the given field names" do
        l = Persistency::Default.new
        table_lid = l.import_rows([["a", 1i64] of Persistency::Cell, ["b", 2i64] of Persistency::Cell], "t", ["Name", "Num"])
        fields = l.get_field_lids(table_lid)
        fields.map { |f| l.get_value(Persistency::MetaFieldLIDs::Names, f) }.should eq(["Name", "Num"])
        records = l.get_record_lids(table_lid)
        records.map { |r| l.get_value(fields[0], r) }.should eq(["a", "b"])
    end

    it "stores an empty name for every field when none are given — display_name shows (unnamed)" do
        l = Persistency::Default.new
        table_lid = l.import_rows([["x"] of Persistency::Cell], "t", [""])
        l.display_name(l.get_field_lids(table_lid).first).should eq(Constant::Unnamed)
    end

    # A SHORT row means "these cells were never written", not "these cells are empty".
    # Padding it here would write an explicit value where the source had none — which
    # a diff-Shape would highlight and the commit summary would count. The two callers
    # disagree about blanks (a blank .xlsx cell stays undefined, a blank TSV field is
    # ""), so the policy belongs to each caller and this must stay ragged-tolerant.
    it "leaves a short row's trailing cells UNWRITTEN rather than padding them" do
        l = Persistency::Default.new
        table_lid = l.import_rows([["a", "b"] of Persistency::Cell, ["c"] of Persistency::Cell], "t", ["F1", "F2"])
        fields = l.get_field_lids(table_lid)
        records = l.get_record_lids(table_lid)
        l.get_value(fields[1], records[1]).should be_nil                  # undefined, not ""
        l.cells_written_at(l.context.current_commit).size.should eq(3)    # 3 writes, not 4
    end

    it "refuses a row wider than the field names, before mutating anything" do
        l = Persistency::Default.new
        before = l.get_record_lids(Persistency::MetaFieldLIDs::TableLastTable).size
        expect_raises(ConditionsNotMet, /more cells than the header/) do
            l.import_rows([["a", "b"] of Persistency::Cell], "t", ["only_one"])
        end
        l.get_record_lids(Persistency::MetaFieldLIDs::TableLastTable).size.should eq(before) # no half-table
    end

    it "refuses an empty payload before mutating anything" do
        l = Persistency::Default.new
        before = l.get_record_lids(Persistency::MetaFieldLIDs::TableLastTable).size
        expect_raises(ConditionsNotMet, /at least one row and one column/) do
            l.import_rows([] of Array(Persistency::Cell), "t", ["F1"])
        end
        l.get_record_lids(Persistency::MetaFieldLIDs::TableLastTable).size.should eq(before)
    end
end

describe "Persistency::Generic::LoadSave (.embrace file format)" do
  it "saves as plain zlib-compressed JSON, not encrypted" do
    l = Persistency::Default.new
    bytes = l.save
    # The saved bytes must decompress directly as a zlib stream to JSON —
    # i.e. no AES layer in front (an open format anyone can read).
    json = Compress::Zlib::Reader.new(IO::Memory.new(bytes)).gets_to_end
    json.should start_with("{")
  end
end

# A READ on another context's behalf must leave the stack as it found it, RAISE OR NOT.
#
# Found on main 2026-09-22 by diffing against the crow branch: the pending-changes summary
# (gui/embrace.cr) pushed the shape's context, read `changes_in_open_commit`, and popped on the
# normal path only - so a raise inside the read left the ContextStack one frame deeper for the
# rest of the session, and every later read on the base context would answer from the wrong path.
# The branch had already wrapped the same call in `ensure`.
#
# Every context switch in src/ goes through it now (spec/context_stack_guard_spec.cr); a site that
# used to keep the popped context needs nothing back - it is the object it pushed.
describe "Persistency#with_context" do
    it "restores the stack depth, and returns the block's value" do
        p = Persistency::Default.new
        before = p.contexts.size
        result = p.with_context(p.context.clone) { 42 }
        result.should eq(42)
        p.contexts.size.should eq(before)
    end

    it "restores the stack depth when the block RAISES" do
        p = Persistency::Default.new
        before = p.contexts.size
        expect_raises(Exception, "boom") do
            p.with_context(p.context.clone) { raise "boom" }
        end
        p.contexts.size.should eq(before),
            "a raise inside the block left the stack #{p.contexts.size - before} frame(s) deeper"
    end
end

# The pending-changes summary scans every stored value, and each Shape's history section asks it on every rebuild.
# It answers from a cache keyed on what it reads - the store's version and the context's commit window - so a
# second question with nothing changed scans nothing, also through another context on the same window (two Shapes
# on one commit); and every change it reads still reaches the answer.
private def changes_document : {Persistency::Default, TableLID, FieldLID, Array(RecordLID)}
    l = Persistency::Default.new
    table = l.add_table("T")
    fields = (1..3).map { |i| l.add_field(table, "f#{i}", nil) }
    records = (1..200).map do |i|
        r = l.add_record(table)
        fields.each { |f| l.set_value(f, r, "v#{i}") }
        r
    end
    l.close_and_add_commit # the baseline sealed; the next write opens the commit the summary reads
    l.set_value(fields[0], records[0], "edited")
    {l, table, fields[0], records}
end

# The instructions `block` retires on this thread (pinned: the counters refuse a fiber the runtime may move)
private def instructions(&block : -> _) : Int64
    sample = nil
    CrymbleUI.on_gui_thread do
        counters = CrymbleUI::Testing::PerfCounters.open
        sample = counters.measure { block.call }
        counters.close
    end
    got = sample.not_nil!
    pending!("the group got no counters here: pinned events before it leave it too few") unless got.counted
    got.instructions
end

# The bound (a spec build, 2026-11-05): the scan of this document retires ~580 K instructions (~1.04 M the first,
# which fills the store's read cache), the answer from a cache 2.5-3.3 K
private CHANGES_AGAIN_INSTRUCTIONS = 20_000

describe "changes_in_open_commit, asked again" do
    it "retires at most #{CHANGES_AGAIN_INSTRUCTIONS} instructions with nothing changed - also through another context on the same commit" do
        pending!("no perf_event here (kernel.perf_event_paranoid > 2, or no PMU)") unless CrymbleUI::Testing::PerfCounters.available?
        l, _, _, _ = changes_document
        first = instructions { l.changes_in_open_commit }
        again = instructions { l.changes_in_open_commit }
        other = l.context.clone
        through_other = instructions { l.with_context(other) { l.changes_in_open_commit } }
        puts "    [changes again] first #{first}, again #{again}, through another context #{through_other}" if ENV["SPEC_VERBOSE"]?
        again.should be <= CHANGES_AGAIN_INSTRUCTIONS
        through_other.should be <= CHANGES_AGAIN_INSTRUCTIONS
    end

    it "counts a cell written since" do
        l, table, field, records = changes_document
        l.changes_in_open_commit[table].cells_changed.should eq(1) # control
        l.set_value(field, records[1], "edited too")
        l.changes_in_open_commit[table].cells_changed.should eq(2)
    end

    it "answers each context for its own commit, asked in turns" do
        l, table, field, records = changes_document
        sealed = l.context.clone
        l.close_and_add_commit # `sealed` stays on the commit holding one edit
        l.set_value(field, records[1], "next")
        l.set_value(field, records[2], "next")
        3.times do
            l.changes_in_open_commit[table].cells_changed.should eq(2)
            l.with_context(sealed) { l.changes_in_open_commit[table].cells_changed }.should eq(1)
        end
    end

    it "follows the context moved to another commit without a write" do
        l, table, field, records = changes_document
        one = l.context.current_commit
        l.close_and_add_commit
        l.set_value(field, records[1], "next")
        l.set_value(field, records[2], "next")
        two = l.context.current_commit
        l.changes_in_open_commit[table].cells_changed.should eq(2) # control
        l.context.current_commit = one
        l.changes_in_open_commit[table].cells_changed.should eq(1)
        l.context.current_commit = two
        l.changes_in_open_commit[table].cells_changed.should eq(2)
    end

    it "is not changed by what a caller does with the answer" do
        l, table, _, _ = changes_document
        l.changes_in_open_commit.clear
        l.changes_in_open_commit[table].cells_changed.should eq(1)
    end

    it "counts what a refused transaction left: the rolled-back write is gone" do
        l, table, field, records = changes_document
        l.changes_in_open_commit # cached
        expect_raises(Exception, "refused") do
            l.transaction do
                l.set_value(field, records[1], "rolled back")
                raise "refused"
            end
        end
        l.changes_in_open_commit[table].cells_changed.should eq(1)
    end
end

# A query reads each table's record chain once - for its join and for every field of it - and a field's column in one
# pass: the reads below the caches (bulk reads: a column, or a record chain walked) and the bytes it asks for. (What
# it answers - joins, removed records, fields and tables - is the singularities spec's and the joins' above.)
private def query_document : {Persistency::Default, TableLID, Array(FieldLID)}
    l = Persistency::Default.new
    table = l.add_table("T")
    fields = (1..3).map { |i| l.add_field(table, "f#{i}", nil) }
    200.times do |i|
        r = l.add_record(table)
        fields.each { |f| l.set_value(f, r, "v#{i}") }
    end
    {l, table, fields}
end

private def query(l, table, fields) : Array(Array(Persistency::Cell))
    l.complex_query({table_lids: [table], field_lids: [fields], table_joins: [] of {Int32, Int32}, where_not_nil_columns: [] of Int32}, false)
end

# The bound (a spec build, 2026-11-05): this query asks 220,108 bytes; with each field's record chain walked again and
# its column copied twice, 439,036
private QUERY_BYTES = 300_000

describe "complex_query's reads" do
    it "walks each table's record chain once: one bulk read for it, and one a field" do
        l, table, fields = query_document
        query(l, table, fields).size.should eq(200) # control
        before = Persistency::Backend::Memory.bulk_reads
        query(l, table, fields)
        (Persistency::Backend::Memory.bulk_reads - before).should be <= 1 + fields.size
    end

    it "asks at most #{QUERY_BYTES} bytes for 200 records of three fields" do
        l, table, fields = query_document
        query(l, table, fields) # warm: the store's read cache filled
        bytes = 0_i64
        CrymbleUI.on_gui_thread do # pinned: the counters refuse a fiber the runtime may move
            counters = CrymbleUI::Testing::PerfCounters.open
            bytes = counters.measure { query(l, table, fields) }.gc_bytes
            counters.close
        end
        puts "    [query] #{bytes} bytes" if ENV["SPEC_VERBOSE"]?
        bytes.should be <= QUERY_BYTES
    end

    it "answers as before: every record's values in rank order" do
        l, table, fields = query_document
        rows = query(l, table, fields)
        rows.map { |row| row[1] }.should eq((1..200).map(&.to_i64)) # the ranks
        rows.map { |row| row[2..] }.should eq((0...200).map { |i| ["v#{i}", "v#{i}", "v#{i}"] })
    end
end

# THE WRITE LOG: every value write the store takes is kept as an entry - its version, field, record and commit - so a
# table can be told which cells moved since the version it read; every other move of the version (a metadata write,
# a commit opened, writes floated, a rollback, a clone, a load) raises the log's FLOOR, below which the store cannot
# say ("nil": re-derive). Each floor row first shows the log answering, so it is red while no log is kept.
private def logged_document : {Persistency::Default, FieldLID, RecordLID, TableLID}
    l = Persistency::Default.new
    table = l.add_table("T")
    field = l.add_field(table, "f", nil)
    record = l.add_record(table)
    l.set_value(field, record, "a") # the commit open from here on
    {l, field, record, table}
end

# A value write after `v`: the log names it.
private def logged_write(l, field, record, value) : Int32
    v = l.version
    l.set_value(field, record, value)
    l.value_writes_since(v).try(&.to_a).should eq([Persistency::WriteEntry.new(l.version, field, record, l.context.current_commit)])
    v
end

describe "the store's write log" do
    it "keeps each value write as exactly its entry, oldest first" do
        l, field, record, _ = logged_document
        v = l.version
        l.set_value(field, record, "b")
        l.set_value(field, record, "c")
        entries = l.value_writes_since(v).try(&.to_a)
        entries.should eq([Persistency::WriteEntry.new(v + 1, field, record, l.context.current_commit),
                           Persistency::WriteEntry.new(v + 2, field, record, l.context.current_commit)])
        l.value_writes_since(l.version).try(&.size).should eq(0) # nothing since now - and it can say so
    end

    {
        "a metadata write (a record added)" => ->(l : Persistency::Default, table : TableLID) { l.add_record(table); nil },
        "a commit opened"                   => ->(l : Persistency::Default, table : TableLID) { l.close_and_add_commit; nil },
        "writes floated to another commit"  => ->(l : Persistency::Default, table : TableLID) {
            from = l.context.current_commit
            l.close_and_add_commit
            l.float_writes(from: from, to: l.context.current_commit, defer_tables: Set{table})
            nil
        },
        "a rolled-back transaction" => ->(l : Persistency::Default, table : TableLID) {
            l.transaction { l.add_record(table); raise "refused" } rescue nil
            nil
        },
    }.each do |move, act|
        it "cannot say past #{move}: its floor rises" do
            l, field, record, table = logged_document
            v = logged_write(l, field, record, "b")
            act.call(l, table)
            l.value_writes_since(v).should be_nil
            l.value_writes_since(l.version).try(&.size).should eq(0)
        end
    end

    it "starts a clone with a log of its own: empty, its floor at the copied version" do
        l, field, record, _ = logged_document
        v = logged_write(l, field, record, "b")
        copy = l.clone
        copy.value_writes_since(v).should be_nil
        copy.value_writes_since(copy.version).try(&.size).should eq(0)
        l.set_value(field, record, "c") # the original's log is not the clone's
        copy.value_writes_since(copy.version).try(&.size).should eq(0)
        l.value_writes_since(v).try(&.size).should eq(2)
    end

    it "starts a loaded store with an empty log" do
        l, field, record, _ = logged_document
        logged_write(l, field, record, "b")
        loaded = Persistency::Default.new
        loaded.load(l.save)
        loaded.value_writes_since(loaded.version).try(&.size).should eq(0)
        loaded.value_writes_since(loaded.version - 1).should be_nil
    end

    it "keeps log_limit writes; past them, it cannot say" do
        l, field, record, _ = logged_document
        Persistency.log_limit = 3
        v = l.version
        4.times { |i| l.set_value(field, record, "v#{i}") }
        l.value_writes_since(v).should be_nil
        l.value_writes_since(v + 1).try(&.size).should eq(3)
    ensure
        Persistency.log_limit = 4096
    end

    it "logs nothing for a write a transaction rolled back" do
        l, field, record, _ = logged_document
        logged_write(l, field, record, "b")
        l.transaction { l.set_value(field, record, "c"); raise "refused" } rescue nil
        l.get_value(field, record).should eq("b")
        l.value_writes_since(l.version).try(&.size).should eq(0)
    end

    # What the unsaved-changes test compares: the contents' version comes back with the contents, the version does not
    it "holds the contents' version through a rollback, and moves it with the next write" do
        l, field, record, _ = logged_document
        logged_write(l, field, record, "b")
        held = l.version
        l.content_version.should eq(held)
        l.transaction { l.set_value(field, record, "c"); raise "refused" } rescue nil
        l.version.should be > held
        l.content_version.should eq(held)
        l.set_value(field, record, "d")
        l.content_version.should eq(l.version)
    end

    it "asserts on a version it has not reached" do
        l, _, _, _ = logged_document
        expect_raises(CrymbleUI::InvariantViolation) { l.value_writes_since(l.version + 1) }
    end
end

# THE READ CAPTURE: the fields a rebuild reads, noted where they are read - a read the store's own cache answers
# included - so a table knows what its rebuild rested on. A write never runs inside one.
describe "the store's read capture" do
    it "notes a read its cache answered" do
        l, field, record, _ = logged_document
        l.get_value(field, record) # cached from here on
        l.capture_reads { l.get_value(field, record) }.should eq({field => Persistency::Role::Structure})
    end

    it "notes a column read in bulk" do
        l, field, _, _ = logged_document
        l.capture_reads { l.get_field(field) }.should eq({field => Persistency::Role::Structure})
    end

    it "refuses a transaction inside a capture (asserted: a write never runs inside a rebuild)" do
        l, field, record, _ = logged_document
        expect_raises(CrymbleUI::InvariantViolation) { l.capture_reads { l.transaction { l.set_value(field, record, "b") } } }
    end
end

# A READ-ONLY WINDOW: a Context made by read_only_clone(reason) - a Shape showing a commit's changes reads through
# one. The store refuses every data and metadata write in it, with that reason, before anything on the write side
# changes: data, version counters, commit states, LIDs. These calls run outside any transaction; inside one, the
# refusal comes first too (a transaction in a read-only window is refused at its entry).
describe "a read-only Context" do
    reason = "read-only here"

    # A store with a table, a field and a record, committed; then one value written in the open commit.
    open_store = ->{
        l = Persistency::Default.new
        table = l.add_table("T")
        field = l.add_field(table, "F")
        record = l.add_record(table)
        l.set_value(field, record, "a")
        l.close_and_add_commit
        l.set_value(field, record, "b")
        {l, table, field, record}
    }

    {
        "a value write"           => ->(l : Persistency::Default, t : TableLID, f : FieldLID, r : RecordLID) { l.set_value(f, r, "c"); nil },
        "a metadata write"        => ->(l : Persistency::Default, t : TableLID, f : FieldLID, r : RecordLID) { l.set_value(MetaFieldLIDs::Names, f, "G"); nil },
        "a record added"          => ->(l : Persistency::Default, t : TableLID, f : FieldLID, r : RecordLID) { l.add_record(t); nil },
        "a field added"           => ->(l : Persistency::Default, t : TableLID, f : FieldLID, r : RecordLID) { l.add_field(t, "G"); nil },
        "a table added"           => ->(l : Persistency::Default, t : TableLID, f : FieldLID, r : RecordLID) { l.add_table("U"); nil },
        "a commit"                => ->(l : Persistency::Default, t : TableLID, f : FieldLID, r : RecordLID) { l.close_and_add_commit; nil },
        "writes floated"          => ->(l : Persistency::Default, t : TableLID, f : FieldLID, r : RecordLID) {
            c = l.context.current_commit; l.float_writes(from: c, to: c, defer_tables: Set{t}); nil },
        "a transaction"           => ->(l : Persistency::Default, t : TableLID, f : FieldLID, r : RecordLID) { l.transaction { }; nil },
    }.each do |write, act|
        it "refuses #{write} with its reason, and nothing on the write side moves" do
            l, table, field, record = open_store.call
            window = l.context.read_only_clone(reason)
            before = {l.version, l.meta_version, l.save}
            l.with_context(window) do
                expect_raises(ConditionsNotMet, reason) { act.call(l, table, field, record) }
            end
            {l.version, l.meta_version, l.save}.should eq(before)
            window.current_commit.should eq(l.context.current_commit)
        end
    end

    # A refused commit leaves the open commit open: the next write elsewhere lands on it.
    it "leaves the open commit open after a refused commit" do
        l, _table, field, record = open_store.call
        open = l.context.current_commit
        l.with_context(l.context.read_only_clone(reason)) do
            expect_raises(ConditionsNotMet, reason) { l.close_and_add_commit }
        end
        l.set_value(field, record, "c")
        l.context.current_commit.should eq(open)
    end

    it "is read-only in a dup, and writable in a clone and a writable_dup - the dup and the writable_dup keep its version" do
        l, _table, field, record = open_store.call
        window = l.context.read_only_clone(reason)
        window.current_commit = window.current_commit # its version moves past 0
        window.dup.read_only_reason.should eq(reason)
        window.dup.version.should eq(window.version)
        window.clone.read_only_reason.should be_nil
        window.clone.version.should eq(0)
        window.writable_dup.read_only_reason.should be_nil
        window.writable_dup.version.should eq(window.version)
        l.with_context(window.writable_dup) { l.set_value(field, record, "c") }
        l.with_context(window.clone) { l.get_value(field, record) }.should eq("c")
    end
end
