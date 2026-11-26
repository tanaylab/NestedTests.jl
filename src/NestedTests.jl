"""
Run tests in nested environments.
"""
module NestedTests

export nested_test
export run_nested_tests
export test_name
export test_prefixes
export abort_on_first_failure

using Printf
using Test

ABORT_ON_FIRST_FAILURE::Bool = false

"""
    abort_on_first_failure(abort::Bool)::Bool

Specify whether to abort the execution when encountering a test failure (by default, `false`). Returns the previous
setting.
"""
function abort_on_first_failure(abort::Bool)::Bool
    global ABORT_ON_FIRST_FAILURE
    previous = ABORT_ON_FIRST_FAILURE
    ABORT_ON_FIRST_FAILURE = abort
    return previous
end

RUN_PREFIXES::Vector{Vector{SubString{String}}} = Vector{SubString{String}}[]
FULL_NAME::String = ""
const TEST_NAMES = String[]
const THIS_TEST = Int[]
NEXT_TEST::Vector{Int} = Int[]
DEPTH::Int = 0
CASES::Int = 0
ERRORS::Int = 0

# Thrown when a node ends, to end the pass. A node that `test_prefixes` filtered out doesn't count as a test case.
struct DoneNestedTestException <: Exception
    is_case::Bool
end

"""
    test_prefixes(prefixes::Vector{String})::Nothing

Specify prefixes for the tests to run. Only tests whose [`test_name`](@ref) matches any of these prefixes will be run.
If the vector is empty (the default), all the tests will be run.
"""
function test_prefixes(prefixes::Vector{String})::Nothing
    global RUN_PREFIXES
    RUN_PREFIXES = Vector{SubString{String}}[split(prefix, "/") for prefix in prefixes]
    return nothing
end

"""
    test_name()::String

Return the full name of the current test, with `/` separating the nested test names.
"""
function test_name()::String
    return FULL_NAME
end

function matches_prefix(test_names::Vector{String}, prefix_names::Vector{SubString{String}})::Bool
    for (test_name, prefix_name) in zip(test_names, prefix_names)
        if test_name != prefix_name
            return false
        end
    end
    return true
end

function matches_prefixes(test_names::Vector{String})::Bool
    if isempty(RUN_PREFIXES)
        return true
    end
    for prefix in RUN_PREFIXES
        if matches_prefix(test_names, prefix)
            return true
        end
    end
    return false
end

# The registered top-level tests, in order, that `run_nested_tests` hasn't run yet.
const REGISTERED_TESTS = Pair{String, Function}[]

"""
    nested_test(name::String) do ... end

Run tests in a nested environment. The test can use any of the variables defined in its parent test(s). Any changes made
to these variables will be isolated from other sibling nested tests in this level, but will be visible to descendant
nested tests.

A top-level `nested_test` doesn't run its test. It registers it, and [`run_nested_tests`](@ref) runs it later.
"""
function nested_test(code::Function, name::AbstractString)::Nothing
    if DEPTH == 0
        push!(REGISTERED_TESTS, String(name) => code)
    else
        deep_nested_test(code, name)
    end
    return nothing
end

"""
    run_nested_tests()::Nothing

Run all the registered top-level [`nested_test`](@ref)s, in the order they were registered. Call it once, at the end of
`test/runtests.jl`. A process that exits normally while some top-level tests never ran fails, with an error that says
so.

A failed top-level test doesn't stop the ones after it, unless [`abort_on_first_failure`](@ref) is set. The error at the
end lists every failed top-level test.
"""
function run_nested_tests()::Nothing
    failures = String[]
    try
        for (name, code) in REGISTERED_TESTS
            try
                top_nested_test(code, name)
            catch exception
                if !(exception isa Test.FallbackTestSetException) || ABORT_ON_FIRST_FAILURE
                    rethrow(exception)
                end
                push!(failures, exception.msg)
            end
        end
    finally
        empty!(REGISTERED_TESTS)
    end
    if !isempty(failures)
        throw(Test.FallbackTestSetException(join(failures, "\n")))
    end
    return nothing
end

function __init__()::Nothing
    atexit(fail_unran_tests)
    return nothing
end

# Fails a process that exits normally while some registered top-level tests never ran. This catches a missing call to
# `run_nested_tests`.
function fail_unran_tests(exit_code::Integer)::Nothing
    if exit_code == 0 && !isempty(REGISTERED_TESTS)
        println(
            stderr,
            "NestedTests: $(length(REGISTERED_TESTS)) top-level nested_test calls were registered, but never ran. " *
            "Add a call to run_nested_tests() at the end of test/runtests.jl.",
        )
        exit(1)
    end
    return nothing
end

function top_nested_test(code::Function, name::AbstractString)::Nothing
    global FULL_NAME
    global DEPTH
    global CASES
    global ERRORS

    @assert isempty(FULL_NAME)
    @assert isempty(TEST_NAMES)
    @assert isempty(NEXT_TEST)
    @assert isempty(THIS_TEST)
    @assert DEPTH == 0
    @assert CASES == 0
    @assert ERRORS == 0

    if !matches_prefixes([name])
        return nothing
    end

    try
        start_time_ns = time_ns()
        push!(THIS_TEST, 0)
        push!(NEXT_TEST, 1)
        DEPTH = 1

        while NEXT_TEST[1] < 2 && (!ABORT_ON_FIRST_FAILURE || ERRORS == 0)
            @debug "Look for next test..."
            THIS_TEST[1] = 0
            try
                deep_nested_test(code, name)
            catch exception
                if !(exception isa DoneNestedTestException)
                    rethrow(exception)  # untested
                end
                if exception.is_case
                    CASES += 1
                end
            end
            @assert length(THIS_TEST) == 1
        end

        @assert isempty(TEST_NAMES)
        if ERRORS > 0
            throw(Test.FallbackTestSetException("$(name)/... : $(ERRORS) failed out of $(CASES) test cases"))
        end

        elapsed_time_s = (time_ns() - start_time_ns) / 1e9
        printstyled(
            "$(name)/... : all $(CASES) test cases passed in $(@sprintf("%.2f", elapsed_time_s)) seconds\n";
            color = :green,
        )
        return nothing

    finally
        FULL_NAME = ""  # NOLINT
        empty!(TEST_NAMES)
        empty!(NEXT_TEST)
        empty!(THIS_TEST)
        DEPTH = 0
        CASES = 0  # NOLINT
        ERRORS = 0  # NOLINT
    end
end

function deep_nested_test(code::Function, name::AbstractString)::Nothing
    global FULL_NAME
    global NEXT_TEST
    global DEPTH
    global ERRORS

    @assert length(THIS_TEST) == DEPTH
    THIS_TEST[DEPTH] += 1

    if length(NEXT_TEST) < DEPTH
        push!(NEXT_TEST, 1)
    end
    @assert length(NEXT_TEST) >= DEPTH

    push!(TEST_NAMES, name)
    FULL_NAME = join(TEST_NAMES, "/")

    if THIS_TEST < NEXT_TEST[1:DEPTH]
        @debug "Skip $(FULL_NAME)..."
        pop!(TEST_NAMES)
        FULL_NAME = join(TEST_NAMES, "/")
        return nothing
    end

    if length(NEXT_TEST) == DEPTH
        NEXT_TEST = copy(NEXT_TEST)
        @info "Test $(FULL_NAME)..."
    end

    DEPTH += 1
    push!(THIS_TEST, 0)

    is_done = false
    is_case = true
    try
        if matches_prefixes(TEST_NAMES)
            code()
        else
            @debug "Filter $(FULL_NAME)..."
            is_case = false
        end
        is_done = true
    catch exception
        if exception isa Test.FallbackTestSetException
            is_done = true
            ERRORS += 1
        else
            rethrow(exception)
        end
    finally
        pop!(TEST_NAMES)
        pop!(THIS_TEST)
        DEPTH -= 1

        if is_done
            if length(THIS_TEST) < length(NEXT_TEST)
                pop!(NEXT_TEST)
            end
            if length(THIS_TEST) == length(NEXT_TEST)
                NEXT_TEST[end] += 1
            end
        end
    end

    return throw(DoneNestedTestException(is_case))
end

end # module
