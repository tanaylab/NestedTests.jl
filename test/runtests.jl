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
    @test NestedTests.RUN_DIRECTORY == ""

    @test_throws "too many arguments" test_prefixes(["a/b", "--", "-c/d"])

    @test_throws "unrecognized option -x" test_prefixes(["-x"])
    @test_throws "--continue requires --run" test_prefixes(["-c", base_directory])

    run_directory = joinpath(base_directory, "runs", "first")
    @test printed_by_test_prefixes(["-r", run_directory, "a/b"]) == "NestedTests run directory: $(run_directory)\n"
    @test NestedTests.RUN_DIRECTORY == run_directory
    @test NestedTests.CONTINUE_DIRECTORY == ""
    @test read(joinpath(run_directory, "prefixes"), String) == "a/b\n"
    @test !ispath(joinpath(run_directory, "continue"))
    @test readdir(run_directory) == ["prefixes"]

    test_prefixes(["--run", run_directory])
    @test NestedTests.RUN_PREFIXES == [["a", "b"]]

    test_prefixes(["--run=$(run_directory)", "a/b"])
    @test NestedTests.RUN_PREFIXES == [["a", "b"]]

    @test_throws "has the prefixes: a/b" test_prefixes(["-r", run_directory, "a/c"])

    cd(base_directory) do
        @test printed_by_test_prefixes(["-r", "relative"]) == "NestedTests run directory: $(pwd())/relative\n"
        @test isfile(joinpath(pwd(), "relative", "prefixes"))
        @test read(joinpath(pwd(), "relative", "prefixes"), String) == ""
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
    @test_throws "the run $(run_directory) continues: \n" test_prefixes(["-r", run_directory, "-c", continued_directory])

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
    @test NestedTests.RUN_DIRECTORY == ""
    @test isempty(NestedTests.RUN_PREFIXES)
    return nothing
end

arguments_tests()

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
        is_success, output = run_script("using NestedTests; nested_test(() -> nothing, \"top\"); error(\"script error\")")
        @test !is_success
        @test occursin("ERROR: script error", output)
        @test !occursin("never ran", output)
    end
end

run_nested_tests()
