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
all_tests()
run_nested_tests()
@test isempty(lines)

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

    test_prefixes(["--run", run_directory])
    @test NestedTests.RUN_PREFIXES == [["a", "b"]]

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

    write(joinpath(run_directory, "status"), "passed\n")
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

# The children and the end marker of a node.
function claimed_state(names::Vector{String})::Tuple{Vector{String}, String}
    state = NestedTests.node_state(names)
    return (sort(state.children), state.end_marker)
end

# The claims are internal, so these call them directly, in a run directory that no runner uses.
function claims_tests()::Nothing
    test_prefixes(["-r", joinpath(mktempdir(), "run")])

    @test NestedTests.claim_node(["top"])
    @test !NestedTests.claim_node(["top"])
    @test NestedTests.claim_node(["top", "child"])
    @test claimed_state(String[]) == (["top"], "")

    touch(joinpath(NestedTests.claim_path(["top"]), ".nfs0123"))
    @test claimed_state(["top"]) == (["child"], "")

    NestedTests.end_node(["top", "child"], ".success")
    @test claimed_state(["top", "child"]) == (String[], ".success")

    NestedTests.end_node(["top"], ".complete")
    @test claimed_state(["top"]) == (["child"], ".complete")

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

# Creates a run directory for one runner in this process, with some claims of other runners.
function prepared_run(claims::Vector{String}; ended::Vector{String} = String[])::String
    run_directory = joinpath(mktempdir(), "run")
    test_prefixes(["-r", run_directory])
    for claim in claims
        mkpath(joinpath(run_directory, "claims", claim))
    end
    for claim in ended
        touch(joinpath(run_directory, "claims", claim, ".success"))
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
    @test NestedTests.CLAIMED_CASES == Dict("top" => 2)
    @test !ispath(joinpath(NestedTests.RUN_DIRECTORY, "claims"))
    @test read(joinpath(NestedTests.RUN_DIRECTORY, "status"), String) == "passed\n"

    run_directory = prepared_run(["top/a"])
    ender = @async begin
        sleep(1.0)
        touch(joinpath(run_directory, "claims", "top", "a", ".success"))
        return nothing
    end
    register_tree()
    run_nested_tests()
    wait(ender)
    @test ran_names == ["top/b", "top/c"]

    empty!(ran_names)
    test_prefixes(["-r", joinpath(mktempdir(), "run"), "top/b"])
    register_tree()
    run_nested_tests()
    @test ran_names == ["top/b"]
    @test NestedTests.CLAIMED_CASES == Dict("top" => 2)

    # A claim the code never reaches, such as one copied from an older run, is stale: skipped, not an error.
    prepared_run(["top/ghost/child"])
    register_tree()
    run_nested_tests()
    @test ran_names == ["top/a", "top/b", "top/c"]

    prepared_run(String[])
    nested_test("failing") do
        nested_test("first") do
            return nothing
        end
        @test true == false
        nested_test("second") do  # untested
            return nothing
        end
    end
    @test_throws "failing/... : 1 failed out of 2 test cases" begin
        println("Ignore the test failure:")
        run_nested_tests()
    end
    @test claimed_state(["failing"]) == (["first"], ".fail")

    test_prefixes(String[])
    return nothing
end

pass_tests()

# The lines of a runner's timing file, split into their columns.
function timing_lines(run_directory::String, runner::String)::Vector{Vector{String}}
    return [String.(split(line, "\t")) for line in readlines(joinpath(run_directory, "runners", runner, "timings.tsv"))]
end

function timing_tests()::Nothing
    run_directory = prepared_run(String[])
    register_tree()
    run_nested_tests()
    @test readdir(joinpath(run_directory, "runners")) == ["1"]

    lines = timing_lines(run_directory, "1")
    @test lines[1][1] == "start"
    @test lines[end][[1, 3]] == ["exit", "passed"]

    passes = [line for line in lines if line[1] == "pass"]
    @test [(pass[4], pass[5], pass[6], pass[10], pass[11]) for pass in passes] == [
        ("claim", "", "likely", "top/a", "success"),
        ("claim", "top", "unlikely", "top/b", "success"),
        ("claim", "top", "unlikely", "top/c", "success"),
        ("fruitless", "top", "unlikely", "top", "complete"),
    ]
    @test all(!isempty(pass[9]) for pass in passes if pass[4] == "claim")
    @test all(isempty(pass[9]) for pass in passes if pass[4] == "fruitless")

    befores = [line for line in lines if line[1] == "before"]
    @test Dict(before[2] => before[3] for before in befores) ==
          Dict("top" => "1", "top/a" => "1", "top/b" => "2", "top/c" => "3")
    @test [before[5] for before in befores if before[2] == "top/a"] == ["cold", "hot", "hot", "hot"]

    selfs = [(line[2], line[4]) for line in lines if line[1] == "self"]
    @test selfs == [("top/a", "cold"), ("top/b", "cold"), ("top/c", "cold")]
    @test [line[2] for line in lines if line[1] == "after"] == ["top"]
    @test !any(line[1] == "sleep" for line in lines)

    run_directory = prepared_run(["top/a"])
    ender = @async begin
        sleep(1.0)
        touch(joinpath(run_directory, "claims", "top", "a", ".success"))
        return nothing
    end
    register_tree()
    run_nested_tests()
    wait(ender)
    @test any(line[1] == "sleep" for line in timing_lines(run_directory, "1"))

    test_prefixes(String[])
    return nothing
end

timing_tests()

# The measurements of a segment, as a tuple to compare.
function segment_times(
    segments::Dict{String, NestedTests.SegmentTimes},
    path::String,
)::Tuple{Float64, Int, Float64, Int}
    segment = segments[path]
    return (segment.cold_seconds, segment.cold_count, segment.hot_seconds, segment.hot_count)
end

# Writes an older run, with the timing lines of each of its runners.
function write_older_run(run_directory::String, runners_lines::Vector{Vector{String}})::Nothing
    write(joinpath(mkpath(run_directory), "prefixes"), "")
    for (number, lines) in enumerate(runners_lines)
        write(joinpath(mkpath(joinpath(run_directory, "runners", string(number))), "timings.tsv"), join(lines .* "\n"))
    end
    return nothing
end

function reading_tests()::Nothing
    parent_directory = mktempdir()
    write_older_run(
        joinpath(parent_directory, "old"),
        [["before\ttop/a\t1\t1.0\tcold", "self\ttop/a\t5.0\tcold", "before\ttop/z\t4\t2.0\tcold"]],
    )
    sleep(0.1)
    write_older_run(
        joinpath(parent_directory, "new"),
        [
            ["start\t1.0\t2.0", "before\ttop/a\t1\t3.0\tcold", "before\ttop/a\t1\t1.0\thot"],
            ["before\ttop/a\t1\t2.0\tcold", "after\ttop\t0.5\tcold", "exit\t3.0\tpassed"],
        ],
    )
    mkdir(joinpath(parent_directory, "not_a_run"))
    write(joinpath(parent_directory, ".gitignore"), "*\n")

    run_directory = joinpath(parent_directory, "current")
    test_prefixes(["-r", run_directory])
    NestedTests.load_prior_timings!()
    prior = NestedTests.PRIOR_TIMINGS
    @test segment_times(prior.befores, "top/a") == (5.0, 2, 1.0, 1)
    @test segment_times(prior.befores, "top/z") == (2.0, 1, 0.0, 0)
    @test segment_times(prior.selfs, "top/a") == (5.0, 1, 0.0, 0)
    @test segment_times(prior.afters, "top") == (0.5, 1, 0.0, 0)
    @test prior.positions == Dict("top/a" => 1, "top/z" => 4)

    current = NestedTests.RUN_TIMINGS
    for segments in (current.befores, current.afters, current.selfs)
        empty!(segments)
    end
    empty!(current.positions)
    empty!(NestedTests.TIMING_OFFSETS)

    timings_path = joinpath(mkpath(joinpath(run_directory, "runners", "2")), "timings.tsv")
    write(timings_path, "before\ttop/b\t2\t1.5\tcold\nself\ttop/b\t0.2")
    NestedTests.refresh_run_timings!()
    @test segment_times(current.befores, "top/b") == (1.5, 1, 0.0, 0)
    @test isempty(current.selfs)

    open(timings_path, "a") do io
        return print(io, "\tcold\n")
    end
    NestedTests.refresh_run_timings!()
    @test segment_times(current.befores, "top/b") == (1.5, 1, 0.0, 0)
    @test segment_times(current.selfs, "top/b") == (0.2, 1, 0.0, 0)
    @test current.positions == Dict("top/b" => 2)

    @test_throws "NestedTests: malformed timing line" NestedTests.add_timing_line!(current, "before\tx\t1\t2.0")
    @test_throws "NestedTests: malformed timing line" NestedTests.add_timing_line!(current, "self\tx\t1.0\twarm")

    test_prefixes(String[])
    return nothing
end

reading_tests()

function register_choice_tree()::Nothing
    nested_test("x") do
        for child in ("a", "b")
            nested_test(child) do
                push!(ran_names, test_name())
                return nothing
            end
        end
        return nothing
    end
    nested_test("y") do
        push!(ran_names, test_name())
        return nothing
    end
    return nothing
end

# Runs one runner on the choice tree, after an older run with the given timing lines. Another runner already ran
# `x/a`. So the candidates are the root (its next free child is `y`) and `x` (the prior names `x/b`). Returns the
# pass lines.
function run_choice(prior_lines::Vector{String})::Vector{Vector{String}}
    parent_directory = mktempdir()
    write_older_run(joinpath(parent_directory, "old"), [prior_lines])
    run_directory = joinpath(parent_directory, "current")
    test_prefixes(["-r", run_directory])
    mkpath(joinpath(run_directory, "claims", "x", "a"))
    touch(joinpath(run_directory, "claims", "x", "a", ".success"))
    empty!(ran_names)
    register_choice_tree()
    run_nested_tests()
    test_prefixes(String[])
    return [line for line in timing_lines(run_directory, "1") if line[1] == "pass"]
end

function choice_tests()::Nothing
    # The prior also names a top test `gone`, which the run doesn't register, so it's never expected.
    befores = [
        "before\tx\t1\t1.0\tcold",
        "before\ty\t2\t1.0\tcold",
        "before\tx/b\t2\t0.5\tcold",
        "before\tgone\t3\t1.0\tcold",
    ]

    # The root costs the `before` of `x` and `y`, 2 seconds. `x` costs its own `before`, then the `before` of `x/a`
    # and `x/b`: 11.5 seconds.
    passes = run_choice(vcat(befores, ["before\tx/a\t1\t10.0\tcold"]))
    @test ran_names == ["y", "x/b"]
    @test passes[1][[5, 6, 7, 8]] == ["", "likely", "2.000000", "0.000000"]

    # Now `x` costs 1.6 seconds, less than the root.
    passes = run_choice(vcat(befores, ["before\tx/a\t1\t0.1\tcold"]))
    @test ran_names == ["x/b", "y"]
    @test passes[1][[5, 6, 7, 8]] == ["x", "likely", "1.600000", "0.000000"]

    # A long leaf `y` lowers the root's score to 2 - 5 = -3, so it starts first.
    passes = run_choice(vcat(befores, ["before\tx/a\t1\t0.1\tcold", "self\ty\t5.0\tcold"]))
    @test ran_names == ["y", "x/b"]
    @test passes[1][[5, 6, 7, 8]] == ["", "likely", "2.000000", "5.000000"]

    return nothing
end

choice_tests()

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
    kill(holder)
    wait(holder)
    @test NestedTests.is_runner_dead(runner_directory)

    run_directory = prepared_run(["top/a"])
    write_dead_runner(joinpath(run_directory, "runners", "7"))
    register_tree()
    @test_throws "The run was aborted: the runner 7 died" run_nested_tests()
    @test ran_names == ["top/b", "top/c"]
    @test readchomp(joinpath(run_directory, "abort")) == "the runner 7 died"
    @test timing_lines(run_directory, "1")[end][[1, 3]] == ["exit", "aborted"]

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
        nested_test("b") do  # untested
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

# Writes an older run with prefixes and end markers, as `"path" => ".marker"` pairs.
function write_claimed_run(
    run_directory::String,
    prefixes::Vector{String},
    markers::Vector{Pair{String, String}},
)::Nothing
    write(joinpath(mkpath(run_directory), "prefixes"), join(prefixes .* "\n"))
    for (path, marker) in markers
        touch(joinpath(mkpath(joinpath(run_directory, "claims", path)), marker))
    end
    return nothing
end

function continue_tests()::Nothing
    base_directory = mktempdir()
    older_directory = joinpath(base_directory, "older")
    write_claimed_run(
        older_directory,
        String[],
        [
            "top" => ".complete",
            "top/a" => ".success",
            "top/b" => ".fail",
            "top/gone/leaf" => ".success",
            "other/x" => ".success",
        ],
    )

    run_directory = joinpath(base_directory, "continued")
    test_prefixes(["-r", run_directory, "-c", older_directory])
    @test claimed_state(String[]) == (["other", "top"], "")
    @test claimed_state(["top"]) == (["a", "gone"], "")
    @test claimed_state(["top", "a"]) == (String[], ".success")

    empty!(ran_names)
    register_tree()
    run_nested_tests()
    @test ran_names == ["top/b", "top/c"]
    @test NestedTests.CLAIMED_CASES == Dict("top" => 2)
    @test readdir(base_directory) == [".gitignore", "continued", "older"]

    test_prefixes(["-r", joinpath(base_directory, "filtered"), "-c", older_directory, "top"])
    @test claimed_state(String[]) == (["top"], "")

    partial_directory = joinpath(base_directory, "partial")
    write_claimed_run(partial_directory, ["top/a"], ["top/a" => ".success"])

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
    write(joinpath(other_directory, "timings.tsv"), "exit\t1.0\tpassed\n")
    register_tree()
    printed = printed_by(run_nested_tests)

    runner_directory = joinpath(run_directory, "runners", "1")
    @test occursin(
        "NestedTests runner 1: 2 claimed test cases, 0 failed; log: $(joinpath(runner_directory, "log"))\n",
        printed,
    )
    @test occursin("top/... : all 4 test cases passed\n", printed)
    @test occursin("NestedTests run: all 4 test cases passed in ", printed)
    @test ran_names == ["top/b", "top/c"]
    @test read(joinpath(runner_directory, "results"), String) == "status\tpassed\ncases\ttop\t2\n"
    @test occursin("Test top/b...", read(joinpath(runner_directory, "log"), String))
    @test read(joinpath(run_directory, "status"), String) == "passed\n"

    test_prefixes(String[])
    return nothing
end

finish_tests()

function prune_tests()::Nothing
    parent_directory = mktempdir()
    write_claimed_run(joinpath(parent_directory, "covered"), ["top/a"], ["top/a" => ".success"])
    write(joinpath(parent_directory, "covered", "status"), "passed\n")
    write_claimed_run(joinpath(parent_directory, "full"), String[], ["top/a" => ".fail"])
    write(joinpath(parent_directory, "full", "status"), "failed\n")
    write_claimed_run(joinpath(parent_directory, "other"), ["other"], Pair{String, String}[])
    write_claimed_run(joinpath(parent_directory, "going"), ["top/b"], Pair{String, String}[])
    touch(joinpath(mkpath(joinpath(parent_directory, "going", "runners", "1")), "lock"))
    write_claimed_run(joinpath(parent_directory, "dead"), ["top/c"], Pair{String, String}[])
    write_dead_runner(joinpath(parent_directory, "dead", "runners", "1"))
    write_claimed_run(joinpath(parent_directory, "bare"), ["top/d"], Pair{String, String}[])
    sleep(0.1)

    run_directory = joinpath(parent_directory, "current")
    test_prefixes(["-r", run_directory, "top"])
    @test read(joinpath(parent_directory, ".gitignore"), String) == "*\n"
    empty!(ran_names)
    register_tree()
    run_nested_tests()
    @test readdir(parent_directory) == [".gitignore", "current", "full", "going", "other"]
    @test readdir(run_directory) == ["prefixes", "runners", "status"]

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
    @test readdir(parent_directory) == [".gitignore", "current", "failed", "full", "going", "other"]
    @test readdir(failed_directory) == ["claims", "prefixes", "runners", "status"]

    test_prefixes(String[])
    return nothing
end

prune_tests()

function status_tests()::Nothing
    parent_directory = mktempdir()
    write_older_run(
        joinpath(parent_directory, "old"),
        [[
            "before\ttop\t1\t1.0\tcold",
            "before\ttop/a\t1\t60.0\tcold",
            "self\ttop/a\t120.0\tcold",
            "before\ttop/b\t2\t1.0\tcold",
            "self\ttop/b\t1.0\tcold",
        ]],
    )
    run_directory = joinpath(parent_directory, "current")
    test_prefixes(["-r", run_directory])
    other_directory = mkpath(joinpath(run_directory, "runners", "2"))
    write(joinpath(other_directory, "timings.tsv"), "pass\t1.0\t2.0\tclaim\t\tlikely\t0\t0\t0.1\ttop/a\tfail\n")
    progress_path = joinpath(run_directory, "progress")

    # Each call prints to the terminal it captures, after reading the run's timings again.
    function printed_status(times::Int)::String
        return printed_by() do
            NestedTests.reset_runner_state!()
            NestedTests.load_prior_timings!()
            NestedTests.refresh_run_timings!()
            for _ in 1:times
                NestedTests.print_status_if_due()
            end
            return nothing
        end
    end

    # The prior estimates 2 leaves, and `top/a` failed. `top/b` is left: 2 seconds for 2 running runners.
    printed = printed_status(2)
    @test count("Failed: top/a", printed) == 1
    @test count(r"0 passed, 1 failed, 2 running, of ~2 estimated, \d+s elapsed, ETA 1s", printed) == 1
    @test readlines(progress_path) == ["top/a"]

    Base.setglobal!(NestedTests, :STATUS_INTERVAL_SECONDS, 0.0)
    mkdir(joinpath(run_directory, "progress.lock"))
    @test isempty(printed_status(1))
    rm(joinpath(run_directory, "progress.lock"))
    printed = printed_status(1)
    @test !occursin("Failed: top/a", printed)
    @test occursin("0 passed, 1 failed", printed)
    Base.setglobal!(NestedTests, :STATUS_INTERVAL_SECONDS, 10.0)

    test_prefixes(String[])
    return nothing
end

status_tests()

function report_tests()::Nothing
    run_directory = joinpath(mktempdir(), "run")
    test_prefixes(["-r", run_directory])
    write(
        joinpath(run_directory, "runners", "1", "timings.tsv"),
        join(
            [
                "start\t0.0\t1.0",
                "before\tx\t1\t2.0\tcold",
                "before\tx/a\t1\t1.0\tcold",
                "self\tx/a\t5.0\tcold",
                "pass\t0.0\t9.0\tclaim\t\tlikely\t3.0\t0\t2.5\tx/a\tsuccess",
                "before\tx\t1\t1.0\thot",
                "before\tx/a\t1\t0.5\thot",
                "before\tx/b\t2\t0.5\tcold",
                "self\tx/b\t3.0\tcold",
                "pass\t9.0\t14.5\tclaim\tx\tunlikely\t2.0\t0\t2.0\tx/b\tsuccess",
                "before\tx\t1\t1.0\thot",
                "before\tx/a\t1\t0.5\thot",
                "before\tx/b\t2\t0.5\thot",
                "after\tx\t1.0\tcold",
                "pass\t14.5\t17.5\tfruitless\tx\tunlikely\t2.0\t0\t\tx\tcomplete",
                "sleep\t17.5\t18.5",
                "exit\t19.0\tpassed",
            ] .* "\n",
        ),
    )
    write(
        joinpath(mkpath(joinpath(run_directory, "runners", "2")), "timings.tsv"),
        join(
            [
                "start\t0.0\t1.0",
                "before\tx\t1\t2.0\tcold",
                "before\tx/a\t1\t1.0\tcold",
                "before\tx/b\t2\t0.5\tcold",
                "after\tx\t1.0\tcold",
                "pass\t14.0\t18.5\tfruitless\tx\tunlikely\t1.0\t0\t\tx\tcomplete",
                "exit\t19.0\tpassed",
            ] .* "\n",
        ),
    )

    # Runner 2's end-proof pass of `x` ends after runner 1's, so it's waste. The hot means are 1.0 for `x` and 0.5 for
    # `x/a` and `x/b`; `after` of `x` was never hot, so it has no warmup. The serial estimate counts the warmup of `x`
    # (1.0) and `x/a` (0.5) once, though both runners paid it.
    @test NestedTests.report_lines(5, 20.0) == [
        "NestedTests report: 2 runners, 5 cases, 20.0s wall",
        "  summed over the runners' wall clocks:",
        "  work 16.0s: setup 8.0s (warmup 1.5s, hot 6.5s), tests 8.0s",
        "  waste 7.0s: setup 4.5s (warmup 1.5s, hot 3.0s), overhead 1.5s, sleeps 1.0s",
        "  tail: 1.0s, last x",
        "  setup actual/predicted: median 0.92 over 2 passes",
        "  speedup 0.8x over an estimated serial 16.0s (40% of the ideal 2x)",
    ]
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
        else
            @test random_values == [first_draw, second_draw, first_draw, second_draw, first_draw]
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
            return nothing  # untested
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

    # A runner that lost the race for the last top test ends the root in a fruitless pass.
    prepared_run(["top"])
    register_tree()
    NestedTests.reset_runner_state!()
    NestedTests.run_pass(NestedTests.Candidate(String[], true), 0.0, 0.0)
    @test claimed_state(String[]) == (["top"], ".complete")
    empty!(NestedTests.REGISTERED_TESTS)

    test_prefixes(String[])
    return nothing
end

edge_case_tests()

# Starts several runners of one run in child processes, and returns whether each succeeded, and its output.
function run_runners(script::String, count::Int)::Vector{Tuple{Bool, String}}
    script_path, script_io = mktemp()
    write(script_io, script)
    close(script_io)
    command = `$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) $(script_path)`
    outputs = [IOBuffer() for _ in 1:count]
    processes =
        [run(pipeline(ignorestatus(command); stdout = output, stderr = output); wait = false) for output in outputs]
    for process in processes
        wait(process)
    end
    return [(success(process), String(take!(output))) for (process, output) in zip(processes, outputs)]
end

nested_test("runners") do
    base_directory = mktempdir()
    run_directory = joinpath(base_directory, "run")
    log_path = joinpath(base_directory, "leaves.log")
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
                                open($(repr(log_path)), "a") do io
                                    return println(io, test_name())
                                end
                            end
                        end
                    end
                end
            end
        end
        run_nested_tests()
        """
    results = run_runners(script, 3)
    for (is_success, output) in results
        @test is_success
        if !is_success
            println(output)
        end
    end

    expected_leaves = [
        "$(top)/$(middle)/$(leaf)" for top in ("x", "y", "z") for middle in ("1", "2", "3") for leaf in ("p", "q", "r")
    ]
    @test sort(readlines(log_path)) == expected_leaves
    if sort(readlines(log_path)) != expected_leaves
        println("The leaves log: ", repr(read(log_path, String)))
        for (_, output) in results
            println("A runner's output: ", repr(output))
        end
    end

    cases = 0
    for (_, output) in results
        found = match(r"NestedTests runner \d+: (\d+) claimed test cases, 0 failed", output)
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
    @test read(joinpath(run_directory, "status"), String) == "passed\n"

    @test !ispath(joinpath(run_directory, "claims"))
    ended_paths = Set{String}()
    for runner in ("1", "2", "3")
        for line in timing_lines(run_directory, runner)
            if line[1] == "pass"
                @test line[11] in ("success", "complete")
                push!(ended_paths, line[10])
            end
        end
    end
    # A runner that lost the race for the last top test ends the root in a fruitless pass.
    delete!(ended_paths, "")
    @test ended_paths == Set(
        vcat(
            ["$(top)" for top in ("x", "y", "z")],
            ["$(top)/$(middle)" for top in ("x", "y", "z") for middle in ("1", "2", "3")],
            [
                "$(top)/$(middle)/$(leaf)" for top in ("x", "y", "z") for middle in ("1", "2", "3") for
                leaf in ("p", "q", "r")
            ],
        ),
    )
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
