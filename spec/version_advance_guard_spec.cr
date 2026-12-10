require "spec"
require "compiler/crystal/syntax"

# EVERY MOVE OF THE STORE'S VERSION GOES THROUGH ONE METHOD, `advance` - so the write log knows each one: a value
# write appends its entry, every other move raises the log's floor. Read from the source, as Crystal's own parser
# reads it: an assignment whose TARGETS include the store's `@version` - `@version =`, `@version +=`, or `@version`
# among the targets of a multiple assignment - is allowed only inside `advance` and the clone constructor
# (`initialize(other : self)`). Not counted: `@version` read on a right-hand side; its typed declaration
# (`@version : Int32 = 0`, a declaration and no assignment); the Context's own `@version` (another class).
#
# Limits - what this cannot see: a move through `replace` (it copies every instance variable; its call sites, the
# rollback and the load, are pinned by the write log's rows in persistency_spec), or one in another file.

private STORE = "#{__DIR__}/../src/persistency.cr"

private class VersionMoves < Crystal::Visitor
    getter sites = [] of String
    @classes = [] of String
    @def : Crystal::Def? = nil

    def visit(node : Crystal::ClassDef | Crystal::ModuleDef) : Bool
        @classes << node.name.to_s
        node.body.accept(self)
        @classes.pop
        false
    end

    def visit(node : Crystal::Def) : Bool
        @def = node
        node.body.accept(self)
        @def = nil
        false
    end

    def visit(node : Crystal::Assign | Crystal::OpAssign) : Bool
        note(node, [node.target])
        true
    end

    def visit(node : Crystal::MultiAssign) : Bool
        note(node, node.targets)
        true
    end

    def visit(node : Crystal::ASTNode) : Bool
        true
    end

    private def note(node : Crystal::ASTNode, targets : Array(Crystal::ASTNode)) : Nil
        return unless targets.any? { |t| t.is_a?(Crystal::InstanceVar) && t.name == "@version" }
        return if @classes.last? == "Context"
        return if allowed?(@def)
        sites << "line #{node.location.try(&.line_number)} (#{@classes.last? || "top level"}##{@def.try(&.name) || "body"})"
    end

    # `advance`, and the clone constructor: an `initialize` whose one argument is restricted to `self`
    private def allowed?(d : Crystal::Def?) : Bool
        return false unless d
        return true if d.name == "advance"
        d.name == "initialize" && d.args.size == 1 && d.args[0].restriction.is_a?(Crystal::Self)
    end
end

private def moves(source : String) : Array(String)
    visitor = VersionMoves.new
    Crystal::Parser.parse(source).accept(visitor)
    visitor.sites
end

describe "the store's version" do
    it "moves only inside advance and the clone constructor (persistency.cr)" do
        moves(File.read(STORE)).should eq([] of String)
    end

    # The instrument: each planted move is found, each allowed form is not.
    {
        "a plain increment"                       => "class S; def set; @version += 1; end; end",
        "a multiple assignment, first"            => "class S; def undo; @version, @meta = version + 1, meta + 1; end; end",
        "a multiple assignment, second"           => "class S; def undo; @meta_version, @version = 1, 2; end; end",
        "an untyped declaration (an assignment)"  => "module B; @version = 0; end",
        "an assignment in another constructor"    => "class S; def initialize(v : Int32); @version = v; end; end",
    }.each do |what, source|
        it "finds #{what}" do
            moves(source).size.should eq(1)
        end
    end

    {
        "the Context's own version"           => "class Context; def current_commit=(c); @version += 1; end; end",
        "a read on the right-hand side"       => "class S; def x; v = @version + 1; @seen = @version; end; end",
        "the typed declaration"               => "module B; @version : Int32 = 0; end",
        "advance's body"                      => "class S; private def advance(to = @version + 1); @version = to; end; end",
        "the clone constructor"               => "class S; protected def initialize(other : self); @version = other.@version; end; end",
    }.each do |what, source|
        it "allows #{what}" do
            moves(source).should eq([] of String)
        end
    end
end
