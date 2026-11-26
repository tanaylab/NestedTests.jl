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
