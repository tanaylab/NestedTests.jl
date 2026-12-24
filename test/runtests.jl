using Random
using Test

using NestedTests

lines::Vector{String} = String[]

function all_tests()::Nothing
    nested_test("top") do
        top_v = 1
        push!(lines, "---")
        push!(lines, "$(test_name()) top_v: $(top_v)")

        nested_test("mid_1") do
            mid_v = 1

            push!(lines, "$(test_name()) top_v: $(top_v)")
            push!(lines, "$(test_name()) mid_v: $(mid_v)")

            @test true == false

            @assert false  # untested
        end

        nested_test("mid_2") do
            mid_v = 1
            push!(lines, "$(test_name()) top_v: $(top_v)")
            push!(lines, "$(test_name()) mid_v: $(mid_v)")

            for deep in 1:2
                nested_test("deep_$(deep)") do
                    deep_v = 1

                    push!(lines, "$(test_name()) top_v: $(top_v)")
                    push!(lines, "$(test_name()) mid_v: $(mid_v)")
                    push!(lines, "$(test_name()) deep_v: $(deep_v)")

                    top_v += 1
                    mid_v += 1
                    deep_v += 1

                    return nothing
                end
            end

            return nothing
        end

        return nothing
    end

    return nothing
end

all_tests()
@test isempty(lines)

@test_throws "top/... : 1 failed out of 5 test cases" begin
    println("Ignore the test failure:")
    run_nested_tests()
end

@test lines == [
    "---",
    "top top_v: 1",
    "top/mid_1 top_v: 1",
    "top/mid_1 mid_v: 1",
    "---",
    "top top_v: 1",
    "top/mid_2 top_v: 1",
    "top/mid_2 mid_v: 1",
    "top/mid_2/deep_1 top_v: 1",
    "top/mid_2/deep_1 mid_v: 1",
    "top/mid_2/deep_1 deep_v: 1",
    "---",
    "top top_v: 1",
    "top/mid_2 top_v: 1",
    "top/mid_2 mid_v: 1",
    "top/mid_2/deep_2 top_v: 1",
    "top/mid_2/deep_2 mid_v: 1",
    "top/mid_2/deep_2 deep_v: 1",
    "---",
    "top top_v: 1",
    "top/mid_2 top_v: 1",
    "top/mid_2 mid_v: 1",
    "---",
    "top top_v: 1",
]

empty!(lines)

@test_throws "top/... : 1 failed out of 1 test cases" begin
    println("Ignore the test failure:")
    abort_on_first_failure(true)
    all_tests()
    run_nested_tests()
end
abort_on_first_failure(false)

@test lines == ["---", "top top_v: 1", "top/mid_1 top_v: 1", "top/mid_1 mid_v: 1"]

empty!(lines)

test_prefixes(["other"])
@test_throws "The prefixes that matched no test: other" begin
    all_tests()
    run_nested_tests()
end
@test isempty(lines)

test_prefixes(["top/mid_2/deep_1", "top/mid_2/deep_1/missing"])
@test_throws "The prefixes that matched no test: top/mid_2/deep_1/missing" begin
    all_tests()
    run_nested_tests()
end
empty!(lines)

test_prefixes(["top/mid_2"])
println("\nExpect no test failures:")
all_tests()
run_nested_tests()

@test lines == [
    "---",
    "top top_v: 1",
    "---",
    "top top_v: 1",
    "top/mid_2 top_v: 1",
    "top/mid_2 mid_v: 1",
    "top/mid_2/deep_1 top_v: 1",
    "top/mid_2/deep_1 mid_v: 1",
    "top/mid_2/deep_1 deep_v: 1",
    "---",
    "top top_v: 1",
    "top/mid_2 top_v: 1",
    "top/mid_2 mid_v: 1",
    "top/mid_2/deep_2 top_v: 1",
    "top/mid_2/deep_2 mid_v: 1",
    "top/mid_2/deep_2 deep_v: 1",
    "---",
    "top top_v: 1",
    "top/mid_2 top_v: 1",
    "top/mid_2 mid_v: 1",
    "---",
    "top top_v: 1",
]

empty!(lines)

test_prefixes(["top/mid_1"])

@test_throws "top/... : 1 failed out of 2 test cases" begin
    println("Ignore the test failure:")
    all_tests()
    run_nested_tests()
end

test_prefixes(String[])

@test abort_on_first_failure(true) == false
@test abort_on_first_failure(false) == true

function failing_and_passing_tests()::Nothing
    nested_test("failing_1") do
        @test true == false
    end

    nested_test("passing") do
        push!(lines, test_name())
        return nothing
    end

    nested_test("failing_2") do
        @test true == false
    end

    return nothing
end

empty!(lines)

failing_and_passing_tests()
@test_throws Test.FallbackTestSetException(
    "failing_1/... : 1 failed out of 1 test cases\nfailing_2/... : 1 failed out of 1 test cases",
) begin
    println("Ignore the test failures:")
    run_nested_tests()
end
@test lines == ["passing"]

empty!(lines)

failing_and_passing_tests()
@test_throws Test.FallbackTestSetException("failing_1/... : 1 failed out of 1 test cases") begin
    println("Ignore the test failure:")
    abort_on_first_failure(true)
    run_nested_tests()
end
abort_on_first_failure(false)
@test isempty(lines)

seen_names::Vector{String} = String[]

nested_test("parent") do
    nested_test("first") do
        return nothing
    end
    push!(seen_names, test_name())
    nested_test("second") do
        return nothing
    end
    push!(seen_names, test_name())
    return nothing
end

run_nested_tests()
@test seen_names == ["parent", "parent", "parent"]

# Calls `test_prefixes`, and returns what it printed.
function printed_by_test_prefixes(arguments::Vector{String})::String
    path, io = mktemp()
    try
        redirect_stdout(io) do
            return test_prefixes(arguments)
        end
    finally
        close(io)
    end
    return read(path, String)
end

# These change the prefixes, so they can't run inside a `nested_test`.
function arguments_tests()::Nothing
    base_directory = mktempdir()

    test_prefixes(["--", "a/b", "-c/d"])
    @test NestedTests.RUN_PREFIXES == [["a", "b"], ["-c", "d"]]
    @test isempty(NestedTests.RUN_DIRECTORY)

    @test_throws "too many arguments" test_prefixes(["a/b", "--", "-c/d"])

    @test_throws "unrecognized option -x" test_prefixes(["-x"])
    @test_throws "--continue requires --run" test_prefixes(["-c", base_directory])

    run_directory = joinpath(base_directory, "runs", "first")
    @test printed_by_test_prefixes(["-r", run_directory, "a/b"]) == "NestedTests run directory: $(run_directory)\n"
    @test NestedTests.RUN_DIRECTORY == run_directory
    @test isempty(NestedTests.CONTINUE_DIRECTORY)
    @test read(joinpath(run_directory, "prefixes"), String) == "a/b\n"
    @test !ispath(joinpath(run_directory, "continue"))
    @test readdir(run_directory) == ["claims", "prefixes", "runners"]

    # A runner that joins the run doesn't print its directory again.
    @test isempty(printed_by_test_prefixes(["--run", run_directory]))
    @test NestedTests.RUN_PREFIXES == [["a", "b"]]
    @test NestedTests.SPREAD_FRACTION == 0

    test_prefixes(["--run", run_directory, "-s", "0.25"])
    @test NestedTests.SPREAD_FRACTION == 0.25
    @test_throws "--spread requires --run" test_prefixes(["--spread", "0.25"])
    @test_throws "--spread must be at least 0 and less than 1: 1.0" test_prefixes(["-r", run_directory, "-s", "1"])
    @test_throws "--spread must be at least 0 and less than 1: -0.5" test_prefixes([
        "-r",
        run_directory,
        "--spread=-0.5",
    ])

    test_prefixes(["--run=$(run_directory)", "a/b"])
    @test NestedTests.RUN_PREFIXES == [["a", "b"]]

    @test_throws "has the prefixes: a/b" test_prefixes(["-r", run_directory, "a/c"])

    cd(base_directory) do
        @test printed_by_test_prefixes(["-r", "relative"]) == "NestedTests run directory: $(pwd())/relative\n"
        @test isfile(joinpath(pwd(), "relative", "prefixes"))
        @test isempty(read(joinpath(pwd(), "relative", "prefixes"), String))
        test_prefixes(["-r", "relative"])
        @test isempty(NestedTests.RUN_PREFIXES)
        return nothing
    end

    continued_directory = joinpath(base_directory, "runs", "continued")
    test_prefixes(["-r", continued_directory, "-c", run_directory])
    @test NestedTests.RUN_PREFIXES == [["a", "b"]]
    @test NestedTests.CONTINUE_DIRECTORY == run_directory
    @test read(joinpath(continued_directory, "continue"), String) == "$(run_directory)\n"
    @test read(joinpath(continued_directory, "prefixes"), String) == "a/b\n"

    test_prefixes(["-r", continued_directory])
    @test NestedTests.CONTINUE_DIRECTORY == run_directory
    @test_throws "continues: $(run_directory)" test_prefixes(["-r", continued_directory, "-c", continued_directory])
    @test_throws "the run $(run_directory) continues: \n" test_prefixes([
        "-r",
        run_directory,
        "-c",
        continued_directory,
    ])

    test_prefixes(["-r", joinpath(base_directory, "runs", "inside"), "-c", run_directory, "a/b/c"])
    @test NestedTests.RUN_PREFIXES == [["a", "b", "c"]]

    @test_throws "the prefix a is not inside the prefixes of the continued run" test_prefixes([
        "-r",
        joinpath(base_directory, "runs", "outside"),
        "-c",
        run_directory,
        "a",
    ])
    @test !ispath(joinpath(base_directory, "runs", "outside"))

    @test_throws "not a run directory: $(base_directory)" test_prefixes([
        "-r",
        joinpath(base_directory, "runs", "not_continued"),
        "-c",
        base_directory,
    ])

    waiting_directory = joinpath(base_directory, "runs", "waiting")
    mkdir(waiting_directory)
    mkdir(joinpath(waiting_directory, "runners"))
    writer = @async begin
        sleep(0.5)
        write(joinpath(waiting_directory, "prefixes"), "late\n")
        return nothing
    end
    test_prefixes(["-r", waiting_directory])
    wait(writer)
    @test NestedTests.RUN_PREFIXES == [["late"]]

    # A runner which joins a run that already passed has nothing to run. One that failed can't be joined.
    write(joinpath(run_directory, "status"), "passed\n")
    printed = printed_by_test_prefixes(["-r", run_directory])
    @test occursin("NestedTests: the run $(run_directory) already passed, so this runner has nothing to run", printed)
    @test NestedTests.HAS_RUN_PASSED
    @test isempty(NestedTests.RUNNER_DIRECTORY)
    nested_test("unran") do
        return nothing
    end
    run_nested_tests()
    @test isempty(NestedTests.REGISTERED_TESTS)
    write(joinpath(run_directory, "status"), "failed\n")
    @test_throws "has ended; use a new run directory" test_prefixes(["-r", run_directory])

    test_prefixes(String[])
    @test isempty(NestedTests.RUN_DIRECTORY)
    @test isempty(NestedTests.RUN_PREFIXES)
    return nothing
end

arguments_tests()

for name in ["", ".hidden", "a/b", "a\tb", "a\nb"]
    @test_throws "NestedTests: invalid test name: $(repr(name))" nested_test(() -> nothing, name)
end

nested_test("-allowed !names ~with (odd) [characters]?") do
    nested_test("invalid") do
        nested_test("a/b") do
            return nothing
        end
    end
end
@test_throws "NestedTests: invalid test name: \"a/b\" in: -allowed !names ~with (odd) [characters]?/invalid" begin
    run_nested_tests()
end

# The names joined by a tab: 200 bytes are allowed, 201 are too long.
nested_test("p"^100) do
    nested_test("c"^99) do
        return nothing
    end
    nested_test("c"^100) do
        return nothing
    end
end
@test_throws "NestedTests: too long test name: \"$("c"^100)\" in: $("p"^100)" run_nested_tests()

nested_test("duplicate") do
    return nothing
end
@test_throws "NestedTests: two top-level tests have the same name: duplicate" nested_test(() -> nothing, "duplicate")
run_nested_tests()

nested_test("siblings") do
    nested_test("same") do
        return nothing
    end
    nested_test("other") do
        return nothing
    end
    nested_test("same") do
        return nothing
    end
end
@test_throws "NestedTests: two sibling tests have the same name: siblings/same" run_nested_tests()

# The entries of the run's claims, with `/` for the tabs between names, sorted.
function claimed_entries()::Vector{String}
    return sort!([replace(entry, '\t' => '/') for entry in readdir(joinpath(NestedTests.RUN_DIRECTORY, "claims"))])
end

# The claims are internal, so these call them directly, in a run directory that no runner uses.
function claims_tests()::Nothing
    test_prefixes(["-r", joinpath(mktempdir(), "run")])
    NestedTests.reset_runner_state!()

    @test NestedTests.claim_node(["top"])
    @test !NestedTests.claim_node(["top"])
    @test NestedTests.claim_node(["top", "child"])
    @test claimed_entries() == ["top", "top/child"]

    @test !NestedTests.read_children(["top"])
    NestedTests.write_children(["top"], ["child", "other"])
    empty!(NestedTests.CHILDREN_NAMES)
    @test NestedTests.read_children(["top"])
    @test NestedTests.CHILDREN_NAMES == Dict("top" => ["child", "other"])
    @test read(joinpath(NestedTests.RUN_DIRECTORY, "claims", "top.listed"), String) == "child\nother\n"

    @test !NestedTests.is_ended(["top", "child"])
    NestedTests.end_node(["top", "child"], true)
    NestedTests.end_node(["top", "child"], true)
    empty!(NestedTests.ENDED_PATHS)
    @test NestedTests.is_ended(["top", "child"])
    @test NestedTests.ENDED_PATHS == Set(["top/child"])
    @test claimed_entries() == ["top", "top.listed", "top/child", "top/child.ended", "top/child.failed"]

    @test_throws "NestedTests: the file system rejected the claim of the test: top/$("x" ^ 300)" begin
        NestedTests.claim_node(["top", "x"^300])
    end

    test_prefixes(String[])
    return nothing
end

claims_tests()

ran_names::Vector{String} = String[]

function register_tree()::Nothing
    nested_test("top") do
        for child in ("a", "b", "c")
            nested_test(child) do
                push!(ran_names, test_name())
                return nothing
            end
        end
        return nothing
    end
    return nothing
end

# The lines of a runner's results, without the counters, the compiles and the trace, which vary from run to run.
function fixed_results(run_directory::String, runner::String)::Vector{String}
    lines = readlines(joinpath(run_directory, "runners", runner, "results"))
    varying_kinds = ("counter", "compile", "trace", "pass", "window")
    return [line for line in lines if !any(kind -> startswith(line, "$(kind)\t"), varying_kinds)]
end

# The claim of a node, given its path.
function claim_of(path::String)::String
    return NestedTests.claim_path(String.(split(path, "/")))
end

# Creates a run directory for one runner in this process, with some claims of other runners, and some of them ended.
function prepared_run(
    claims::Vector{String};
    ended::Vector{String} = String[],
    arguments::Vector{String} = String[],
)::String
    run_directory = joinpath(mktempdir(), "run")
    test_prefixes(vcat(["-r", run_directory], arguments))
    for path in claims
        mkdir(claim_of(path))
    end
    for path in ended
        mkdir("$(claim_of(path)).ended")
    end
    empty!(ran_names)
    return run_directory
end

# One runner in this process, so these call the internals directly. Claims made before the run stand in for other
# runners.
function pass_tests()::Nothing
    prepared_run(["top/a"]; ended = ["top/a"])
    register_tree()
    run_nested_tests()
    @test ran_names == ["top/b", "top/c"]
    @test NestedTests.CLAIMED_CASES == Dict("top" => 3)
    @test timedwait(() -> readdir(joinpath(NestedTests.RUN_DIRECTORY, "claims")) == [".passed"], 10.0) == :ok
    @test read(joinpath(NestedTests.RUN_DIRECTORY, "status"), String) == "passed\n"

    # Another runner holds `top/a`, and ends it later.
    prepared_run(["top/a"])
    ender = @async begin
        sleep(1.0)
        mkdir("$(claim_of("top/a")).ended")
        return nothing
    end
    register_tree()
    run_nested_tests()
    wait(ender)
    @test ran_names == ["top/b", "top/c"]

    prepared_run(String[]; arguments = ["top/b"])
    register_tree()
    run_nested_tests()
    @test ran_names == ["top/b"]
    @test NestedTests.CLAIMED_CASES == Dict("top" => 2)

    # The leaf `top/b` runs for `top/b/x`, but doesn't lie inside it.
    prepared_run(String[]; arguments = ["top/b", "top/b/x", "other"])
    register_tree()
    @test_throws "The prefixes that matched no test: top/b/x other" run_nested_tests()
    @test ran_names == ["top/b"]

    # A claim the code never reaches, such as one copied from an older run, is ignored.
    prepared_run(["top/ghost/child"])
    register_tree()
    run_nested_tests()
    @test ran_names == ["top/a", "top/b", "top/c"]

    # The spread starts in the middle of the children, then wraps around.
    prepared_run(String[]; arguments = ["--spread", "0.5"])
    register_tree()
    run_nested_tests()
    @test ran_names == ["top/b", "top/c", "top/a"]

    # Other runners hold the children from the spread on, so the runner looks from the beginning, and runs `top/a`.
    prepared_run(["top/b", "top/c"]; arguments = ["--spread", "0.5"])
    ender = @async begin
        sleep(1.0)
        mkdir("$(claim_of("top/b")).ended")
        mkdir("$(claim_of("top/c")).ended")
        return nothing
    end
    register_tree()
    run_nested_tests()
    wait(ender)
    @test ran_names == ["top/a"]

    # The same among the top-level tests: another runner holds `second`, so the runner runs `first`.
    prepared_run(["second"]; arguments = ["--spread", "0.5"])
    ender = @async begin
        sleep(1.0)
        mkdir("$(claim_of("second")).ended")
        return nothing
    end
    for name in ("first", "second")
        nested_test(name) do
            push!(ran_names, test_name())
            return nothing
        end
    end
    run_nested_tests()
    wait(ender)
    @test ran_names == ["first"]

    # With the spread, the runner starts at `two/b`, and goes on to `three` at its own fraction of `three`. Then it
    # looks from the beginning, at `one`, and at the rest of `two`.
    prepared_run(String[]; arguments = ["--spread", "0.5"])
    for (top, leaves) in (("one", ("a", "b")), ("two", ("a", "b")), ("three", ("p", "q", "r", "s")))
        nested_test(top) do
            for leaf in leaves
                nested_test(leaf) do
                    push!(ran_names, test_name())
                    return nothing
                end
            end
        end
    end
    run_nested_tests()
    @test ran_names == ["two/b", "three/r", "three/s", "three/p", "three/q", "one/b", "one/a", "two/a"]

    # Another runner listed `deep/mid`, and holds both its children, so `deep` is blocked until they end. The search
    # sees this without running any code, so the runner runs the code of `deep` only to list it. Once both children end,
    # the search ends `mid` and `deep`.
    prepared_run(["deep/mid", "deep/mid/p", "deep/mid/q"])
    write("$(claim_of("deep/mid")).listed", "p\nq\n")
    ender = @async begin
        sleep(1.0)
        mkdir("$(claim_of("deep/mid/p")).ended")
        mkdir("$(claim_of("deep/mid/q")).ended")
        return nothing
    end
    nested_test("deep") do
        push!(ran_names, test_name())
        nested_test("mid") do
            for leaf in ("p", "q")
                nested_test(leaf) do
                    push!(ran_names, test_name())
                    return nothing
                end
            end
        end
    end
    run_nested_tests()
    wait(ender)
    @test ran_names == ["deep"]
    @test NestedTests.CLAIMED_CASES == Dict("deep" => 1)

    # The search finds `outer/m` blocked, and claims `outer/n`. Later searches skip `outer/m` without looking inside it,
    # until another runner ends `outer/m/p`.
    prepared_run(["outer/m", "outer/m/p"])
    write("$(claim_of("outer/m")).listed", "p\n")
    ender = @async begin
        sleep(1.0)
        mkdir("$(claim_of("outer/m/p")).ended")
        return nothing
    end
    nested_test("outer") do
        nested_test("m") do
            nested_test("p") do
                push!(ran_names, test_name())
                return nothing
            end
        end
        nested_test("n") do
            push!(ran_names, test_name())
            return nothing
        end
    end
    run_nested_tests()
    wait(ender)
    @test ran_names == ["outer/n"]

    # The code of `fickle` calls `x` only when it is listed, so the pass to `fickle/x` can't get there.
    prepared_run(String[])
    nested_test("fickle") do
        push!(ran_names, test_name())
        if length(ran_names) == 1
            nested_test("x") do
                return nothing
            end
        end
    end
    @test_throws "NestedTests: the code of the test fickle didn't call the test: fickle/x" run_nested_tests()

    # `shaky` fails on the way to `shaky/x`, which the runner claimed. So `shaky` ends, failed, and `x` never runs.
    prepared_run(String[])
    nested_test("shaky") do
        push!(ran_names, test_name())
        @test length(ran_names) == 1
        nested_test("x") do
            return nothing
        end
    end
    @test_throws "shaky/... : 1 failed" begin
        println("Ignore the test failure:")
        run_nested_tests()
    end
    @test ran_names == ["shaky", "shaky"]
    @test claimed_entries() == ["shaky", "shaky.ended", "shaky.failed", "shaky.listed", "shaky/x"]

    # A parent that fails while its children are listed ends, and its children never run, so their count is unknown.
    run_directory = prepared_run(String[])
    nested_test("failing") do
        nested_test("first") do
            return nothing
        end
        @test true == false
        nested_test("second") do  # untested
            return nothing
        end
    end
    @test_throws "failing/... : 1 failed out of ? test cases" begin
        println("Ignore the test failure:")
        run_nested_tests()
    end
    @test claimed_entries() == ["failing", "failing.ended", "failing.failed"]
    @test fixed_results(run_directory, "1") ==
          ["status\tfailed", "cases\tfailing\t1", "fail\tfailing", "unran\tfailing"]

    test_prefixes(String[])
    return nothing
end

pass_tests()

# The counters in a runner's results, by name.
function counter_values(run_directory::String, runner::String)::Dict{String, Float64}
    values = Dict{String, Float64}()
    for line in readlines(joinpath(run_directory, "runners", runner, "results"))
        columns = split(line, '\t')
        if columns[1] == "counter"
            values[columns[2]] = parse(Float64, columns[3])
        end
    end
    return values
end

function counters_tests()::Nothing
    run_directory = prepared_run(String[])
    register_tree()
    run_nested_tests()
    @test readdir(joinpath(run_directory, "runners")) == ["1"]
    @test fixed_results(run_directory, "1") == ["status\tpassed", "cases\ttop\t4"]
    counters = counter_values(run_directory, "1")
    @test sort!(collect(keys(counters))) == sort!(String.(collect(fieldnames(NestedTests.RunnerCounters))))
    @test counters["claim_seconds"] > 0
    @test counters["sleep_seconds"] == 0
    @test 0 < counters["start_time"] <= counters["end_time"]

    # Another runner holds `top/a`, so the passes it blocks run no case, and the runner sleeps between them.
    run_directory = prepared_run(["top/a"])
    ender = @async begin
        sleep(1.0)
        mkdir("$(claim_of("top/a")).ended")
        return nothing
    end
    register_tree()
    run_nested_tests()
    wait(ender)
    counters = counter_values(run_directory, "1")
    @test counters["other_seconds"] > 0
    @test counters["sleep_seconds"] > 0

    # Without --trace-compile, a runner has no trace.
    @test Base.JLOptions().trace_compile != C_NULL || isempty(NestedTests.timed_trace_path())

    test_prefixes(String[])
    return nothing
end

# A pass of a runner's trace, as a test writes it: the node it reached, its static compiles, and its other compiles.
struct WrittenPass
    node_path::String
    static_lines::Vector{String}
    dynamic_lines::Vector{String}
end

# Writes a runner's trace, from compiles before its first pass, and its passes. Returns the trace as its results
# describe it.
function written_trace(before::Vector{String}, passes::Vector{WrittenPass})::NestedTests.RunnerTrace
    path, io = mktemp()
    print(io, join(before .* "\n"))
    trace = NestedTests.RunnerTrace(path, position(io))
    for pass in passes
        if !isempty(pass.static_lines)
            window_start = position(io)
            print(io, join(pass.static_lines .* "\n"))
            push!(trace.static_windows, (window_start, position(io)))
        end
        print(io, join(pass.dynamic_lines .* "\n"))
        push!(trace.pass_ends, position(io))
        push!(trace.is_claim_passes, true)
        push!(trace.pass_node_paths, pass.node_path)
    end
    print(io, "#=    7.0 ms =# precompile(Tuple{typeof(after)})\n")
    close(io)
    return trace
end

# In each trace, the static compiles, and those before the first pass and after the last one, don't count. Of the rest,
# a signature counts once, whatever threads waited on it, and a recompile counts once per pass.
function traces_tests()::Nothing
    first_runner_trace = written_trace(
        ["#=    1.0 ms =# precompile(Tuple{typeof(loading)})"],
        [
            WrittenPass(
                "top/a",
                ["#=   50.0 ms =# precompile(Tuple{typeof(closure)})"],
                [
                    "#=   10.0 ms =# precompile(Tuple{typeof(f), Int64})",
                    "#=   11.0 ms =# precompile(Tuple{typeof(f), Int64})",
                ],
            ),
            WrittenPass(
                "top",
                String[],
                [
                    "#=    5.0 ms =# precompile(Tuple{typeof(g)}) # recompile",
                    "#=    5.0 ms =# precompile(Tuple{typeof(g)}) # recompile",
                    "not a compile",
                ],
            ),
            WrittenPass(
                "top/b",
                String[],
                [
                    "#=    5.0 ms =# precompile(Tuple{typeof(g)}) # recompile",
                    "#=    2.0 ms =# precompile(Tuple{typeof(h)})",
                ],
            ),
        ],
    )
    second_runner_trace = written_trace(
        String[],
        [WrittenPass("top/c", String[], ["#=   12.0 ms =# precompile(Tuple{typeof(f), Int64})"])],
    )
    # A runner that ran no pass adds nothing.
    idle_runner_trace = written_trace(["#=    3.0 ms =# precompile(Tuple{typeof(loading)})"], WrittenPass[])
    compiles = NestedTests.merge_dynamic_compiles([first_runner_trace, idle_runner_trace, second_runner_trace])
    @test sort!(collect(keys(compiles))) ==
          ["precompile(Tuple{typeof(f), Int64})", "precompile(Tuple{typeof(g)})", "precompile(Tuple{typeof(h)})"]
    f_compile = compiles["precompile(Tuple{typeof(f), Int64})"]
    @test (f_compile.longest_seconds, f_compile.runners, f_compile.node_path) == (0.012, 2, "top/c")
    @test isapprox(f_compile.total_seconds, 0.022)
    g_compile = compiles["precompile(Tuple{typeof(g)})"]
    @test (g_compile.longest_seconds, g_compile.runners, g_compile.node_path) == (0.0, 0, "")
    @test isapprox(g_compile.total_seconds, 0.010)
    h_compile = compiles["precompile(Tuple{typeof(h)})"]
    @test (h_compile.longest_seconds, h_compile.total_seconds, h_compile.runners, h_compile.node_path) ==
          (0.002, 0.002, 1, "top/b")

    # The costliest signature first.
    Base.setglobal!(NestedTests, :RUN_DIRECTORY, mktempdir())
    NestedTests.write_dynamic_compiles(compiles)
    @test readlines(joinpath(NestedTests.RUN_DIRECTORY, "compiles.tsv")) == [
        "once_seconds\trepeated_seconds\trunners\tnode\tsignature",
        "0.012000\t0.010000\t2\ttop/c\tprecompile(Tuple{typeof(f), Int64})",
        "0.000000\t0.010000\t0\t\tprecompile(Tuple{typeof(g)})",
        "0.002000\t0.000000\t1\ttop/b\tprecompile(Tuple{typeof(h)})",
    ]
    Base.setglobal!(NestedTests, :RUN_DIRECTORY, "")
    return nothing
end

traces_tests()

counters_tests()

# Writes a lock file of a runner that took its lock and died.
function write_dead_runner(runner_directory::String)::Nothing
    write(joinpath(mkpath(runner_directory), "lock"), "host 1\n")
    return nothing
end

function dead_runner_tests()::Nothing
    runner_directory = mktempdir()
    @test !NestedTests.is_runner_dead(runner_directory)
    touch(joinpath(runner_directory, "lock"))
    @test !NestedTests.is_runner_dead(runner_directory)

    script = "using NestedTests; NestedTests.lock_runner_directory($(repr(runner_directory))); sleep(60)"
    command = `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $(script)`
    holder = run(pipeline(command; stdout = devnull, stderr = devnull); wait = false)
    while filesize(joinpath(runner_directory, "lock")) == 0
        sleep(0.1)
    end
    @test !NestedTests.is_runner_dead(runner_directory)
    # The child doesn't always exit on SIGTERM.
    kill(holder, Base.SIGKILL)
    wait(holder)
    @test NestedTests.is_runner_dead(runner_directory)

    run_directory = prepared_run(["top/a"])
    write_dead_runner(joinpath(run_directory, "runners", "7"))
    register_tree()
    @test_throws "The run was aborted: the runner 7 died" run_nested_tests()
    @test ran_names == ["top/b", "top/c"]
    @test readchomp(joinpath(run_directory, "abort")) == "the runner 7 died"
    @test fixed_results(run_directory, "1")[1] == "status\taborted"

    run_directory = prepared_run(String[])
    write(joinpath(run_directory, "abort"), "another reason\n")
    register_tree()
    @test_throws "The run was aborted: another reason" run_nested_tests()
    @test isempty(ran_names)

    run_directory = prepared_run(String[])
    nested_test("top") do
        nested_test("a") do
            @test true == false
        end
        nested_test("b") do
            push!(ran_names, test_name())
            return nothing
        end
    end
    @test_throws "top/... : 1 failed out of 2 test cases" begin
        println("Ignore the test failure:")
        abort_on_first_failure(true)
        run_nested_tests()
    end
    abort_on_first_failure(false)
    @test isempty(ran_names)
    @test readchomp(joinpath(run_directory, "abort")) == "the test top/a failed"

    run_directory = joinpath(mktempdir(), "run")
    write_dead_runner(joinpath(run_directory, "runners", "1"))
    @test_throws "died before writing its prefixes" test_prefixes(["-r", run_directory])

    run_directory = mktempdir()
    write(joinpath(run_directory, "notes.txt"), "")
    @test_throws "NestedTests: not a run directory: $(run_directory)" test_prefixes(["-r", run_directory])

    test_prefixes(String[])
    return nothing
end

dead_runner_tests()

# Writes an older run with prefixes and claims entries, with `/` for the tabs between names. A `.listed` entry is a
# file, and the others are directories.
function write_claimed_run(run_directory::String, prefixes::Vector{String}, entries::Vector{String})::Nothing
    write(joinpath(mkpath(run_directory), "prefixes"), join(prefixes .* "\n"))
    claims_directory = mkpath(joinpath(run_directory, "claims"))
    for entry in entries
        path = joinpath(claims_directory, replace(entry, '/' => '\t'))
        if endswith(entry, ".listed")
            write(path, "")
        else
            mkdir(path)
        end
    end
    return nothing
end

function continue_tests()::Nothing
    base_directory = mktempdir()
    older_directory = joinpath(base_directory, "older")
    older_entries = [
        "top",
        "top.listed",
        "top.ended",
        "top/a",
        "top/a.ended",
        "top/b",
        "top/b.ended",
        "top/b.failed",
        "top/c",
        "top/gone/leaf",
        "top/gone/leaf.ended",
        "other/x",
        "other/x.ended",
    ]
    write_claimed_run(older_directory, String[], older_entries)

    # Only the leaves that passed are copied: not the failed `top/b`, the unended `top/c`, or the listed `top`.
    run_directory = joinpath(base_directory, "continued")
    test_prefixes(["-r", run_directory, "-c", older_directory])
    @test claimed_entries() ==
          ["other/x", "other/x.ended", "top/a", "top/a.ended", "top/gone/leaf", "top/gone/leaf.ended"]

    # The continued run passed, so it covers the older run, and deletes it.
    empty!(ran_names)
    register_tree()
    run_nested_tests()
    @test ran_names == ["top/b", "top/c"]
    @test NestedTests.CLAIMED_CASES == Dict("top" => 3)
    @test readdir(base_directory) == [".deleted", ".gitignore", "continued"]

    write_claimed_run(older_directory, String[], older_entries)

    test_prefixes(["-r", joinpath(base_directory, "filtered"), "-c", older_directory, "top"])
    @test claimed_entries() == ["top/a", "top/a.ended", "top/gone/leaf", "top/gone/leaf.ended"]

    partial_directory = joinpath(base_directory, "partial")
    write_claimed_run(partial_directory, ["top/a"], ["top/a", "top/a.ended"])

    expanded_directory = joinpath(base_directory, "expanded")
    arguments = ["-r", expanded_directory, "-c", partial_directory, "-e", "top/b", "top/a"]
    test_prefixes(arguments)
    @test read(joinpath(expanded_directory, "prefixes"), String) == "top/a\ntop/b\n"
    test_prefixes(arguments)
    @test NestedTests.RUN_PREFIXES == [["top", "a"], ["top", "b"]]
    @test_throws "This runner requested: top/a top/c" test_prefixes([
        "-r",
        expanded_directory,
        "-c",
        partial_directory,
        "--expand",
        "top/c",
    ])

    full_directory = joinpath(base_directory, "full")
    test_prefixes(["-r", full_directory, "-c", partial_directory, "--expand"])
    @test isempty(read(joinpath(full_directory, "prefixes"), String))

    test_prefixes(["-r", joinpath(base_directory, "unprefixed"), "-c", older_directory, "-e", "top/b"])
    @test isempty(NestedTests.RUN_PREFIXES)

    @test_throws "NestedTests: --expand requires --continue" test_prefixes(["-r", joinpath(base_directory, "no"), "-e"])

    # The leaf `top/a` passed in the older run, so it doesn't run again, but it still matches the prefix.
    passed_directory = joinpath(base_directory, "passed")
    write_claimed_run(passed_directory, ["top/a"], ["top/a", "top/a.ended"])
    test_prefixes(["-r", joinpath(base_directory, "repeated"), "-c", passed_directory, "top/a"])
    empty!(ran_names)
    register_tree()
    run_nested_tests()
    @test isempty(ran_names)

    test_prefixes(String[])
    return nothing
end

continue_tests()

# Calls a function, and returns what it printed.
function printed_by(action::Function)::String
    path, io = mktemp()
    try
        redirect_stdout(io) do
            return action()
        end
    finally
        close(io)
    end
    return read(path, String)
end

function finish_tests()::Nothing
    run_directory = prepared_run(["top/a"]; ended = ["top/a"])
    other_directory = mkpath(joinpath(run_directory, "runners", "2"))
    write(joinpath(other_directory, "results"), "status\tpassed\ncases\ttop\t2\n")
    register_tree()
    printed = printed_by(run_nested_tests)

    runner_directory = joinpath(run_directory, "runners", "1")
    @test occursin(
        "NestedTests runner 1: ran 3 test cases, 0 failed; log: $(joinpath(runner_directory, "log"))\n",
        printed,
    )
    @test occursin("top/... : all 5 test cases passed\n", printed)
    @test occursin("NestedTests run: all 5 test cases passed in ", printed)
    @test ran_names == ["top/b", "top/c"]
    @test fixed_results(run_directory, "1") == ["status\tpassed", "cases\ttop\t3"]

    # The claims are emptied in the background. Their directory stays, with only the marker that the run passed.
    claims_directory = realpath(joinpath(run_directory, "claims"))
    @test occursin("NestedTests: emptying $(claims_directory) in the background, except for .passed", printed)
    @test timedwait(() -> readdir(claims_directory) == [".passed"], 10.0) == :ok
    @test occursin("Test top/b...", read(joinpath(runner_directory, "log"), String))
    @test read(joinpath(run_directory, "status"), String) == "passed\n"

    # A runner which finds that marker, since it started after the run passed, stops before its first pass.
    run_directory = prepared_run(String[])
    touch(joinpath(run_directory, "claims", ".passed"))
    register_tree()
    run_nested_tests()
    @test isempty(ran_names)

    # The creator waits for another runner that still runs, until that one writes its results.
    run_directory = prepared_run(String[])
    other_directory = mkpath(joinpath(run_directory, "runners", "2"))
    other_results_path = joinpath(other_directory, "results")
    script =
        "using NestedTests; NestedTests.lock_runner_directory($(repr(other_directory))); sleep(3); " *
        "write($(repr(other_results_path)), \"status\\tpassed\\n\")"
    command = `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $(script)`
    other_runner = run(pipeline(command; stdout = devnull, stderr = devnull); wait = false)
    @test timedwait(() -> filesize(joinpath(other_directory, "lock")) > 0, 60.0) == :ok
    register_tree()
    run_nested_tests()
    wait(other_runner)
    @test ran_names == ["top/a", "top/b", "top/c"]
    @test isfile(other_results_path)

    test_prefixes(String[])
    return nothing
end

finish_tests()

# The entries of the directory of a run which finished. A run in a process with a timed trace also writes its compiles.
function finished_run_entries()::Vector{String}
    if isempty(NestedTests.timed_trace_path())
        return ["claims", "prefixes", "runners", "status"]
    else
        return ["claims", "compiles.tsv", "prefixes", "runners", "status"]  # FLAKY TESTED
    end
end

function prune_tests()::Nothing
    parent_directory = mktempdir()
    write_claimed_run(joinpath(parent_directory, "covered"), ["top/a"], ["top/a", "top/a.ended"])
    write(joinpath(parent_directory, "covered", "status"), "passed\n")
    write_claimed_run(joinpath(parent_directory, "full"), String[], ["top/a", "top/a.ended", "top/a.failed"])
    write(joinpath(parent_directory, "full", "status"), "failed\n")
    write_claimed_run(joinpath(parent_directory, "other"), ["other"], String[])
    write_claimed_run(joinpath(parent_directory, "going"), ["top/b"], String[])
    touch(joinpath(mkpath(joinpath(parent_directory, "going", "runners", "1")), "lock"))
    write_claimed_run(joinpath(parent_directory, "dead"), ["top/c"], String[])
    write_dead_runner(joinpath(parent_directory, "dead", "runners", "1"))
    write_claimed_run(joinpath(parent_directory, "bare"), ["top/d"], String[])
    sleep(0.1)

    run_directory = joinpath(parent_directory, "current")
    test_prefixes(["-r", run_directory, "top"])
    @test read(joinpath(parent_directory, ".gitignore"), String) == "*\n"
    empty!(ran_names)
    register_tree()
    run_nested_tests()
    @test readdir(parent_directory) == [".deleted", ".gitignore", "current", "full", "going", "other"]
    @test readdir(run_directory) == finished_run_entries()

    write(joinpath(parent_directory, ".gitignore"), "kept\n")
    failed_directory = joinpath(parent_directory, "failed")
    test_prefixes(["-r", failed_directory])
    @test read(joinpath(parent_directory, ".gitignore"), String) == "kept\n"
    nested_test("top") do
        @test true == false
    end
    @test_throws "top/... : 1 failed out of 1 test cases" begin
        println("Ignore the test failure:")
        run_nested_tests()
    end
    @test readdir(parent_directory) == [".deleted", ".gitignore", "current", "failed", "full", "going", "other"]
    @test readdir(failed_directory) == finished_run_entries()

    test_prefixes(String[])
    return nothing
end

prune_tests()

function local_claims_tests()::Nothing
    base_directory = mktempdir()
    claims_root = mktempdir()
    @test_throws "NestedTests: --claims requires --run" test_prefixes(["--claims", joinpath(claims_root, "none")])

    # The claims are in the given directory, which the run creates if needed, and links to. A passed run empties it,
    # including anything else in it, such as a runner's compile trace, but keeps it, and its link to it.
    passed_directory = joinpath(base_directory, "passed")
    passed_claims_directory = joinpath(claims_root, "passed")
    test_prefixes(["-r", passed_directory, "--claims", passed_claims_directory * "/"])
    claims_path = joinpath(passed_directory, "claims")
    @test readlink(claims_path) == passed_claims_directory
    write(joinpath(passed_claims_directory, "trace.1.jl"), "")
    empty!(ran_names)
    register_tree()
    printed = printed_by(run_nested_tests)
    @test ran_names == ["top/a", "top/b", "top/c"]
    @test occursin("NestedTests: emptying $(realpath(passed_claims_directory)) in the background", printed)
    @test readlink(claims_path) == passed_claims_directory
    @test timedwait(() -> readdir(passed_claims_directory) == [".passed"], 10.0) == :ok

    # Once a later run deleted its claims, the passed run can't be continued.
    rm(passed_claims_directory; recursive = true)
    @test_throws "NestedTests: the continued run has no claims: $(passed_directory)" test_prefixes([
        "-r",
        joinpath(base_directory, "continued"),
        "-c",
        passed_directory,
    ])

    # A joiner gives the same --claims, or none.
    joined_directory = joinpath(base_directory, "joined")
    joined_claims_directory = joinpath(claims_root, "joined")
    test_prefixes(["-r", joined_directory, "--claims", joined_claims_directory])
    @test_throws "keeps its claims in: $(joined_claims_directory)" test_prefixes([
        "-r",
        joined_directory,
        "--claims",
        base_directory,
    ])
    test_prefixes(["-r", joined_directory, "--claims", joined_claims_directory])
    @test basename(NestedTests.RUNNER_DIRECTORY) == "2"
    test_prefixes(["-r", joined_directory])
    @test basename(NestedTests.RUNNER_DIRECTORY) == "3"

    # A failed run keeps its claims, until a later run that covers it prunes it.
    failed_directory = joinpath(base_directory, "failed")
    test_prefixes(["-r", failed_directory, "--claims", joinpath(claims_root, "failed")])
    failed_claims_directory = readlink(joinpath(failed_directory, "claims"))
    nested_test("top") do
        @test true == false
    end
    @test_throws "top/... : 1 failed out of 1 test cases" begin
        println("Ignore the test failure:")
        run_nested_tests()
    end
    @test isdir(failed_claims_directory)
    sleep(0.1)
    test_prefixes(["-r", joinpath(base_directory, "later")])
    empty!(ran_names)
    register_tree()
    run_nested_tests()
    @test !ispath(failed_directory)
    @test timedwait(() -> !ispath(failed_claims_directory), 10.0) == :ok

    test_prefixes(String[])
    return nothing
end

local_claims_tests()

function status_tests()::Nothing
    # `top/a` and `top/c` passed, `top/b` failed, and `top/d` is running. The listed `top` ended, but isn't a leaf.
    # Runner 2 exited, and this runner is running.
    run_directory =
        prepared_run(["top", "top/a", "top/b", "top/c", "top/d"]; ended = ["top", "top/a", "top/b", "top/c"])
    write("$(claim_of("top")).listed", "a\nb\nc\nd\n")
    mkdir("$(claim_of("top/b")).failed")
    write(joinpath(mkpath(joinpath(run_directory, "runners", "2")), "results"), "status\tpassed\n")
    progress_path = joinpath(run_directory, "progress")

    # Each call prints to the terminal it captures.
    function printed_status(times::Int)::String
        return printed_by() do
            NestedTests.reset_runner_state!()
            for _ in 1:times
                NestedTests.print_status_if_due()
            end
            return nothing
        end
    end

    printed = printed_status(2)
    @test count("Failed: top/b", printed) == 1
    @test count(r"2 passed, 1 failed, 1 running, \d+s elapsed", printed) == 1
    @test readlines(progress_path) == ["top/b"]

    Base.setglobal!(NestedTests, :STATUS_INTERVAL_SECONDS, 0.0)
    mkdir(joinpath(run_directory, "progress.lock"))
    @test isempty(printed_status(1))
    rm(joinpath(run_directory, "progress.lock"))
    printed = printed_status(1)
    @test !occursin("Failed: top/b", printed)
    @test occursin(r"^2 passed, 1 failed, 1 running, \d+s elapsed\n$", printed)

    # On an interactive terminal, the status line replaces the one before it, and other lines replace it.
    printed = printed_by() do
        NestedTests.reset_runner_state!()
        Base.setglobal!(NestedTests, :IS_TERMINAL_INTERACTIVE, true)
        NestedTests.print_status_if_due()
        NestedTests.print_terminal_line("a line")
        NestedTests.clear_status_line()
        return nothing
    end
    @test occursin(r"^\r2 passed, 1 failed, 1 running, \d+s elapsed +\ra line +\n\r +\r$", printed)
    Base.setglobal!(NestedTests, :IS_TERMINAL_INTERACTIVE, false)
    Base.setglobal!(NestedTests, :STATUS_INTERVAL_SECONDS, 10.0)

    test_prefixes(String[])
    return nothing
end

status_tests()

function report_tests()::Nothing
    # Runner 3 has no counters, as if its results were written by hand, so it adds no time.
    runners_counters = [
        NestedTests.RunnerCounters(50.0, 20.0, 10.0, 4.0, 5.0, 100.0, 170.0),
        NestedTests.RunnerCounters(40.0, 15.0, 6.0, 2.0, 2.0, 101.0, 168.0),
        NestedTests.RunnerCounters(),
    ]
    dynamic_compiles = Dict(
        "precompile(Tuple{typeof(f)})" => NestedTests.DynamicCompile(3.0, 5.0, 2, "top"),
        "precompile(Tuple{typeof(g)})" => NestedTests.DynamicCompile(1.0, 1.0, 1, "top/a"),
    )

    # The test cases take 30 + 25 seconds, and the setup that ran no case 6 + 4. The static compile is 41 seconds, 17 of
    # them once. The overhead is 70 - 65 + 67 - 48 seconds, and 1 more of the creator reading the results and the
    # traces. The serial estimate is 55 + 17 seconds, against 90 seconds wall.
    @test NestedTests.report_lines(runners_counters, 17.0, dynamic_compiles, 1.0, 5, 190.0) == [
        "NestedTests report: 3 runners, 5 cases, 1m30s wall",
        "  summed over the runners' wall clocks:",
        "  work 1m12s: test cases 55.0s, compile once 17.0s",
        "  waste 1m06s: repeated compile 24.0s, setup that ran no case 10.0s, sleeps 7.0s, overhead 25.0s",
        "  compile while the tests ran, summed over threads: once 4.0s, repeated 2.0s (see compiles.tsv)",
        "  speedup 0.8x over an estimated serial 1m12s (27% of the ideal 3x)",
    ]

    # Without traces, only the compile while the tests ran is unknown.
    @test NestedTests.report_lines(runners_counters, 17.0, nothing, 1.0, 5, 190.0)[5] ==
          "  compile while the tests ran: not traced; run the runners with " *
          "--trace-compile=<file> --trace-compile-timing (Julia 1.12 or later)"
    @test NestedTests.report_duration(125.0) == "2m05s"
    @test NestedTests.report_duration(479.6) == "8m00s"
    @test NestedTests.report_duration(59.96) == "1m00s"

    test_prefixes(String[])
    return nothing
end

report_tests()

random_values::Vector{Float64} = Float64[]

function register_random_tree()::Nothing
    nested_test("random") do
        push!(random_values, rand())
        for leaf in ("a", "b")
            nested_test(leaf) do
                push!(random_values, rand())
                return nothing
            end
        end
        return nothing
    end
    return nothing
end

# Every pass starts from the random state of the final call, in serial, prefix and parallel runs alike.
function random_tests()::Nothing
    Random.seed!(7)
    first_draw = rand()
    second_draw = rand()

    for arguments in (String[], ["random/b"], ["-r", joinpath(mktempdir(), "run")])
        test_prefixes(arguments)
        Random.seed!(7)
        empty!(random_values)
        register_random_tree()
        run_nested_tests()
        if arguments == ["random/b"]
            # The filtered leaf `a` ends the first pass without drawing.
            @test random_values == [first_draw, first_draw, second_draw, first_draw]
        elseif isempty(arguments)
            @test random_values == [first_draw, second_draw, first_draw, second_draw, first_draw]
        else
            # The first pass only lists the leaves, and the last leaf's pass ends `random`.
            @test random_values == [first_draw, first_draw, second_draw, first_draw, second_draw]
        end
    end

    test_prefixes(String[])
    return nothing
end

random_tests()

function edge_case_tests()::Nothing
    # A run directory name the file system rejects.
    @test_throws Base.IOError test_prefixes(["-r", joinpath(mktempdir(), "x"^300)])

    # A runner whose test throws an error that isn't a test failure aborts the run, and the creator's status is failed.
    run_directory = prepared_run(String[])
    nested_test("crashing") do
        return error("a crash")
    end
    @test_throws "a crash" run_nested_tests()
    @test startswith(readchomp(joinpath(run_directory, "abort")), "the runner 1 failed: a crash")
    @test read(joinpath(run_directory, "status"), String) == "failed\n"

    # Two siblings with the same name, in a parallel run.
    prepared_run(String[])
    nested_test("siblings") do
        nested_test("same") do
            return nothing
        end
        nested_test("other") do
            return nothing
        end
        nested_test("same") do
            return nothing
        end
    end
    @test_throws "two sibling tests have the same name: siblings/same" run_nested_tests()

    # A runner that didn't create the run fails on its own failures.
    run_directory = prepared_run(String[])
    test_prefixes(["-r", run_directory])
    nested_test("failing") do
        @test true == false
    end
    @test_throws "NestedTests runner 2: failed" begin
        println("Ignore the test failure:")
        run_nested_tests()
    end

    # A claim no longer blocks once its node is listed, as it does once its node ended.
    prepared_run(["top"])
    @test !NestedTests.is_freed(claim_of("top"))
    write("$(claim_of("top")).listed", "a\n")
    @test NestedTests.is_freed(claim_of("top"))

    test_prefixes(String[])
    return nothing
end

edge_case_tests()

# Starts several runners of one run in child processes, and returns whether each succeeded, and its output. On Julia
# 1.12 and later, each runner traces its compiles into a file in the directory.
function run_runners(script::String, count::Int, trace_directory::String)::Vector{Tuple{Bool, String}}
    script_path, script_io = mktemp()
    write(script_io, script)
    close(script_io)
    outputs = [IOBuffer() for _ in 1:count]
    processes = map(enumerate(outputs)) do (index, output)
        # Julia 1.10 has no --trace-compile-timing, so its runners aren't traced.
        trace_path = joinpath(trace_directory, "trace.$(index).jl")
        flags = VERSION >= v"1.12" ? `--trace-compile=$(trace_path) --trace-compile-timing` : ``
        command = `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) $(flags) $(script_path)`
        return run(pipeline(ignorestatus(command); stdout = output, stderr = output); wait = false)
    end
    for process in processes
        wait(process)
    end
    return [(success(process), String(take!(output))) for (process, output) in zip(processes, outputs)]
end

nested_test("runners") do
    base_directory = mktempdir()
    run_directory = joinpath(base_directory, "run")
    # Each leaf that runs creates a file named by its path and its runner's process, so a leaf that ran twice shows. A
    # shared log would lose lines: Julia opens a file for appending by seeking to its end, so two runners which open it
    # at once write at the same offset.
    leaves_directory = mkdir(joinpath(base_directory, "leaves"))
    script = """
        using NestedTests
        test_prefixes(["-r", $(repr(run_directory))])
        for top in ("x", "y", "z")
            nested_test(top) do
                for middle in ("1", "2", "3")
                    nested_test(middle) do
                        for leaf in ("p", "q", "r")
                            nested_test(leaf) do
                                sleep(0.05)
                                leaf_name = replace(test_name(), "/" => ".")
                                return touch(joinpath($(repr(leaves_directory)), "\$(leaf_name).\$(getpid())"))
                            end
                        end
                    end
                end
            end
        end
        run_nested_tests()
        """
    results = run_runners(script, 3, base_directory)
    for (is_success, output) in results
        if !is_success
            println(output)
        end
        @test is_success
    end

    expected_leaves = [
        "$(top)/$(middle)/$(leaf)" for top in ("x", "y", "z") for middle in ("1", "2", "3") for leaf in ("p", "q", "r")
    ]
    # The files are listed once, so what is printed on a mismatch is what the test saw.
    leaf_files = readdir(leaves_directory)
    ran_leaves = sort!([join(split(leaf_file, ".")[1:3], "/") for leaf_file in leaf_files])
    if ran_leaves != expected_leaves
        println("Missing leaves: ", setdiff(expected_leaves, ran_leaves))
        println("The leaves' files: ", join(leaf_files, " "))
        for (_, output) in results
            println("A runner's output: ", repr(output))
        end
    end
    @test ran_leaves == expected_leaves

    cases = 0
    for (_, output) in results
        found = match(r"NestedTests runner \d+: ran (\d+) test cases, 0 failed", output)
        @test found !== nothing
        if found !== nothing
            cases += parse(Int, found[1])
        end
    end
    @test cases == 3 + 9 + 27
    @test readdir(joinpath(run_directory, "runners")) == ["1", "2", "3"]
    @test count(result -> occursin("NestedTests run: all 39 test cases passed", result[2]), results) == 1
    @test count(result -> occursin("x/... : all 13 test cases passed", result[2]), results) == 1
    @test count(result -> occursin("NestedTests report: 3 runners, 39 cases, ", result[2]), results) == 1
    is_traced = VERSION >= v"1.12"
    dynamic_line = if is_traced
        "  compile while the tests ran, summed over threads: "
    else
        "  compile while the tests ran: not traced"
    end
    @test count(result -> occursin(dynamic_line, result[2]), results) == 1
    @test isfile(joinpath(run_directory, "compiles.tsv")) == is_traced
    @test read(joinpath(run_directory, "status"), String) == "passed\n"

    @test timedwait(() -> readdir(joinpath(run_directory, "claims")) == [".passed"], 10.0) == :ok
end

# Runs a script in a fresh Julia process, and returns whether it succeeded, and its output.
function run_script(script::String)::Tuple{Bool, String}
    output = IOBuffer()
    command = `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $(script)`
    process = run(pipeline(ignorestatus(command); stdout = output, stderr = output))
    return (success(process), String(take!(output)))
end

nested_test("exit") do
    nested_test("unran") do
        is_success, output = run_script("using NestedTests; nested_test(() -> nothing, \"top\")")
        @test !is_success
        @test occursin(
            "NestedTests: 1 top-level nested_test calls were registered, but never ran. " *
            "Add a call to run_nested_tests() at the end of test/runtests.jl.",
            output,
        )
    end

    nested_test("ran") do
        is_success, output = run_script("using NestedTests; nested_test(() -> nothing, \"top\"); run_nested_tests()")
        @test is_success
        @test !occursin("never ran", output)
    end

    nested_test("failed") do
        is_success, output =
            run_script("using NestedTests; nested_test(() -> nothing, \"top\"); error(\"script error\")")
        @test !is_success
        @test occursin("ERROR: script error", output)
        @test !occursin("never ran", output)
    end
end

run_nested_tests()
