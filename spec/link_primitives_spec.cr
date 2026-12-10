require "spec"
require "../spec/spec_helper"
require "../src/global"
require "../src/persistency"

include Persistency

# The persistency primitives for linking records across tables:
# compatible_ref_target?, find_link_tables and bulk_link_records!'s guard.
# Every reference here is field-targeted (on main RefersTo holds FieldLIDs only).
# Ported from core-feature's spec/cross_shape_link_spec.cr (its rank-target and
# annotation cases stay there); the cases marked "main" are new.

describe "Persistency#compatible_ref_target?" do
    it "returns false for a value field (no RefersTo)" do
        l = Persistency::Default.new
        t = l.add_table("T")
        f = l.add_field(t, "f") # value field
        l.compatible_ref_target?(f, t).should be_false
    end

    it "field-target ref: true iff RefersTo target's owning table matches" do
        l = Persistency::Default.new
        cities = l.add_table("cities")
        city = l.add_field(cities, "city")
        persons = l.add_table("persons")
        livesin = l.add_field(persons, "livesin", refers_to_field_lid: city)
        # livesin → city (a field of cities). A record from cities is
        # compatible; one from persons is not.
        l.compatible_ref_target?(livesin, cities).should be_true
        l.compatible_ref_target?(livesin, persons).should be_false
    end

    it "false when target table doesn't match" do
        l = Persistency::Default.new
        a = l.add_table("a")
        af = l.add_field(a, "af")
        b = l.add_table("b")
        c = l.add_table("c") # unrelated
        bref = l.add_field(b, "bref", refers_to_field_lid: af)
        l.compatible_ref_target?(bref, c).should be_false
    end
end

describe "Persistency#find_link_tables" do
    # Schema-level identification of m:n link tables between two user
    # tables. A "link table" is any user table that carries at least one
    # reference to each side (or — for self-links where a == b — at
    # least two references to that single table). Order-independent.

    it "returns the single canonical link table for a:b" do
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        b = l.add_table("b"); bn = l.add_field(b, "name")
        link = l.add_table("a_b"); l.add_field(link, "a_ref", refers_to_field_lid: an); l.add_field(link, "b_ref", refers_to_field_lid: bn)
        l.find_link_tables(a, b).should eq([link])
    end

    it "is order-independent (find(a,b) == find(b,a))" do
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        b = l.add_table("b"); bn = l.add_field(b, "name")
        link = l.add_table("link"); l.add_field(link, "ra", refers_to_field_lid: an); l.add_field(link, "rb", refers_to_field_lid: bn)
        l.find_link_tables(a, b).should eq([link])
        l.find_link_tables(a, b).should eq(l.find_link_tables(b, a))
    end

    it "returns [] when no table refs both sides" do
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        b = l.add_table("b"); l.add_field(b, "name")
        # A table that refs only one side — not a link table.
        only_a = l.add_table("only_a"); l.add_field(only_a, "ra", refers_to_field_lid: an)
        l.find_link_tables(a, b).should be_empty
    end

    it "returns all candidates when multiple link tables exist (disambiguation case)" do
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        b = l.add_table("b"); bn = l.add_field(b, "name")
        l1 = l.add_table("l1"); l.add_field(l1, "ra", refers_to_field_lid: an); l.add_field(l1, "rb", refers_to_field_lid: bn)
        l2 = l.add_table("l2"); l.add_field(l2, "ra", refers_to_field_lid: an); l.add_field(l2, "rb", refers_to_field_lid: bn)
        l.find_link_tables(a, b).to_set.should eq(Set{l1, l2})
    end

    it "ignores value columns and unrelated ref columns on an otherwise-link table" do
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        b = l.add_table("b"); bn = l.add_field(b, "name")
        c = l.add_table("c"); cn = l.add_field(c, "name") # noise
        link = l.add_table("link")
        l.add_field(link, "weight")                              # value column — fine
        l.add_field(link, "ra", refers_to_field_lid: an)
        l.add_field(link, "rc", refers_to_field_lid: cn)         # noise ref — doesn't help nor hurt
        l.add_field(link, "rb", refers_to_field_lid: bn)
        l.find_link_tables(a, b).should eq([link])
    end

    it "accepts ends referring to different fields of the same table" do # main
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        b = l.add_table("b"); l.add_field(b, "name"); bcode = l.add_field(b, "code")
        link = l.add_table("link"); l.add_field(link, "ra", refers_to_field_lid: an); l.add_field(link, "rb", refers_to_field_lid: bcode)
        l.find_link_tables(a, b).should eq([link])
    end

    it "does not count a column referring to a field of another table" do # main
        # The column's target FIELD is not what counts but the table that field
        # belongs to: a ref to c's field resolves to c, never to b.
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        b = l.add_table("b"); l.add_field(b, "name")
        c = l.add_table("c"); cn = l.add_field(c, "name")
        not_link = l.add_table("not_link"); l.add_field(not_link, "ra", refers_to_field_lid: an); l.add_field(not_link, "rc", refers_to_field_lid: cn)
        l.find_link_tables(a, b).should be_empty
        l.find_link_tables(a, c).should eq([not_link]) # positive control: the same table links a and c
    end

    it "self-link (a == b) requires at least two distinct ref columns to a" do
        l = Persistency::Default.new
        persons = l.add_table("persons"); name = l.add_field(persons, "name")
        # Only one self-ref → not a self-link table.
        boss_only = l.add_table("boss_only"); l.add_field(boss_only, "p", refers_to_field_lid: name)
        # Two self-refs → IS a self-link table (friendship-style).
        friendship = l.add_table("friendship")
        l.add_field(friendship, "a", refers_to_field_lid: name)
        l.add_field(friendship, "b", refers_to_field_lid: name)
        l.find_link_tables(persons, persons).should eq([friendship])
    end

    it "self-link (a == b): two columns to different fields of a count, one to a and one elsewhere does not" do # main
        l = Persistency::Default.new
        persons = l.add_table("persons"); name = l.add_field(persons, "name"); nick = l.add_field(persons, "nick")
        others = l.add_table("others"); oname = l.add_field(others, "name")
        mixed = l.add_table("mixed"); l.add_field(mixed, "p", refers_to_field_lid: name); l.add_field(mixed, "o", refers_to_field_lid: oname)
        l.add_field(mixed, "weight")
        pair = l.add_table("pair"); l.add_field(pair, "a", refers_to_field_lid: name); l.add_field(pair, "b", refers_to_field_lid: nick)
        l.find_link_tables(persons, persons).should eq([pair])
    end

    it "self-link (a == b): the table itself is no self-link even with two columns referring to itself" do # main
        # A tree-shaped table (mother, father → name) refers to itself twice; it is an
        # endpoint, not a link table between persons and persons.
        l = Persistency::Default.new
        persons = l.add_table("persons"); name = l.add_field(persons, "name")
        l.add_field(persons, "mother", refers_to_field_lid: name)
        l.add_field(persons, "father", refers_to_field_lid: name)
        l.find_link_tables(persons, persons).should be_empty
    end

    it "excludes the linked tables themselves (a table can't be its own link)" do
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        # `a` itself has a ref to b — but `a` isn't a link table; it's an endpoint.
        b = l.add_table("b"); bn = l.add_field(b, "name")
        l.add_field(a, "rb", refers_to_field_lid: bn)
        # Add a real link table so we have a positive control.
        link = l.add_table("link"); l.add_field(link, "ra", refers_to_field_lid: an); l.add_field(link, "rb", refers_to_field_lid: bn)
        l.find_link_tables(a, b).should eq([link])
    end

    it "does not list a removed link table" do # main
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        b = l.add_table("b"); bn = l.add_field(b, "name")
        link = l.add_table("link"); l.add_field(link, "ra", refers_to_field_lid: an); l.add_field(link, "rb", refers_to_field_lid: bn)
        l.find_link_tables(a, b).should eq([link])
        l.remove_table(link)
        l.find_link_tables(a, b).should be_empty
    end
end

describe "Persistency#bulk_link_records!" do
    # The basic write-N-pairs behaviour and re-running it are covered in
    # spec/persistency_spec.cr.

    it "raises ConditionsNotMet when a passed ref-field isn't a reference column (defensive via refers_to_kind)" do
        # A non-ref column whose values happen to be Int64 (numeric columns)
        # must not be accepted as if they were RecordLIDs — false-positive
        # dedup or missing pairs.
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        b = l.add_table("b")
        link = l.add_table("link")
        ra = l.add_field(link, "ra", refers_to_field_lid: an)
        junk = l.add_field(link, "junk") # plain value column, NOT a reference
        ar = l.add_record(a); br = l.add_record(b)

        expect_raises(ConditionsNotMet, /reference/i) do
            l.bulk_link_records!(link, ra, ar, junk, [br])
        end
        expect_raises(ConditionsNotMet, /reference/i) do
            l.bulk_link_records!(link, junk, ar, ra, [br])
        end
        l.get_record_lids(link).should be_empty # refused before any write
    end

    it "is idempotent against link rows not written by it, and against a b repeated in one call" do # main
        l = Persistency::Default.new
        a = l.add_table("a"); an = l.add_field(a, "name")
        b = l.add_table("b"); bn = l.add_field(b, "name")
        link = l.add_table("link")
        ra = l.add_field(link, "ra", refers_to_field_lid: an)
        rb = l.add_field(link, "rb", refers_to_field_lid: bn)
        ar = l.add_record(a)
        br1 = l.add_record(b); br2 = l.add_record(b)
        # A pair linked by hand (as a user's own record would be).
        manual = l.add_record(link); l.set_value(ra, manual, ar); l.set_value(rb, manual, br1)
        # A half-filled link row (no b yet) links nothing.
        half = l.add_record(link); l.set_value(ra, half, ar)

        created = l.bulk_link_records!(link, ra, ar, rb, [br1, br2, br2])
        created.size.should eq(1)
        l.get_value(rb, created.first).should eq(br2)
        l.get_record_lids(link).should eq([manual, half, created.first])
        # Re-run: nothing new, the store untouched.
        version = l.version
        l.bulk_link_records!(link, ra, ar, rb, [br1, br2]).should eq([] of RecordLID)
        l.version.should eq(version)
        l.get_record_lids(link).size.should eq(3)
    end
end
