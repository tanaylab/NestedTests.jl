"""
Run tests in nested environments.
"""
module NestedTests

export nested_test
export run_nested_tests
export test_name
export test_prefixes
export abort_on_first_failure

using ArgParse
using Logging
using Printf
using Random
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

# The prefixes that a test of a serial run lies inside.
const MATCHED_PREFIXES = Set{Vector{SubString{String}}}()

# The state of the global random number generator when the tests started to run. Every pass starts from it, so a test
# sees the same random values in a full run, a prefix run and a parallel run.
SAVED_RNG::Xoshiro = Xoshiro(0)
FULL_NAME::String = ""
const TEST_NAMES = String[]
const THIS_TEST = Int[]
NEXT_TEST::Vector{Int} = Int[]
DEPTH::Int = 0
CASES::Int = 0
ERRORS::Int = 0

# The names of the siblings seen at each depth in the current pass, to catch two siblings with the same name.
const SIBLINGS_NAMES = Set{String}[]

# Thrown when a node ends, to end the pass. A node that `test_prefixes` filtered out doesn't count as a test case.
struct DoneNestedTestException <: Exception
    is_case::Bool
end

# The most bytes in the names of a test and its parents, joined by tabs. A claim's file name is this joined name and a
# suffix, and a file name can have at most 255 bytes.
const MAX_JOINED_NAME_BYTES = 200

# Fails unless the name can be part of a claim's file name. A name can't be empty, start with `.`, or contain `/`, a tab
# or a newline. The names of the test and its parents, joined by tabs, can't be longer than `MAX_JOINED_NAME_BYTES`.
# This applies in serial runs too, so a test can't pass serially and then fail in parallel.
function check_test_name(name::AbstractString, parent_names::Vector{String})::Nothing
    if isempty(name) || startswith(name, ".") || any(character -> character in ('/', '\t', '\n'), name)
        error(
            "NestedTests: invalid test name: $(repr(name))$(name_location(parent_names))\n" *
            "A test name can't be empty, start with `.`, or contain `/`, a tab or a newline",
        )
    end
    if sum(sizeof, parent_names; init = 0) + length(parent_names) + sizeof(name) > MAX_JOINED_NAME_BYTES
        error(
            "NestedTests: too long test name: $(repr(name))$(name_location(parent_names))\n" *
            "The names of a test and its parents, joined by tabs, can't be longer than $(MAX_JOINED_NAME_BYTES) bytes",
        )
    end
    return nothing
end

# Where a test is, for an error message: its parents' path, or empty for a top-level test.
function name_location(parent_names::Vector{String})::String
    return isempty(parent_names) ? "" : " in: $(join(parent_names, "/"))"
end

# The absolute path of the parallel run directory, or empty for a serial run.
RUN_DIRECTORY::String = ""

# The absolute path of the older run directory that this run continues, or empty.
CONTINUE_DIRECTORY::String = ""

# This runner's directory in the run, `runners/<number>`, or empty for a serial run.
RUNNER_DIRECTORY::String = ""

# Whether this runner created the run. The creator also ends it.
IS_CREATOR::Bool = false

# Whether the run this runner joined had already passed, so it has nothing to run.
HAS_RUN_PASSED::Bool = false

# Where this runner starts in each list of sibling tests, as a fraction of the list.
SPREAD_FRACTION::Float64 = 0.0

"""
    test_prefixes(arguments::Vector{String})::Nothing

Specify the arguments of the run, usually `ARGS`. Each plain argument is a prefix of the tests to run. Only tests whose
[`test_name`](@ref) matches any of these prefixes will be run. If there are no prefixes (the default), all the tests
will be run. A prefix that matches no test fails a run that passed otherwise.

The flags are:

  - `-r <dir>` or `--run <dir>`: create the parallel run directory `<dir>`, or join it if it already exists. Without
    it, the tests run serially, in this process.
  - `-c <dir>` or `--continue <dir>`: when creating the run, continue the older run in `<dir>`. The tests that passed
    in it don't run again. With no prefixes, the run inherits the older run's prefixes. Otherwise, each prefix must lie
    inside one of the older run's prefixes.
  - `-e` or `--expand`: with `--continue`, grow the older run's tests. The run covers the union of the older run's
    prefixes and the given ones, or all the tests if there are none.
  - `-s <fraction>` or `--spread <fraction>`: with `--run`, where this runner starts in each list of sibling tests, as
    a fraction of the list, from 0 (the default) up to but not including 1. Spreading the runners, such as giving
    runner `k` of `n` the fraction `(k - 1) / n`, makes them start on different tests.
  - `--claims <dir>`: when creating the run, keep its claims in `<dir>`, creating it if needed, and link to it from the
    run directory. Each run needs its own `<dir>`. The claims take most of a run's file operations, so a `<dir>` on the
    local disk makes a run on one machine faster than a run directory on a network file system. A passed run empties
    `<dir>`, and a later run deletes it when it prunes the passed one. A later `--continue` of the run works only while
    `<dir>` still exists.
  - `--`: ends the flags. Every argument after it is a prefix, even if it starts with `-`.

An unknown flag is an error. The prefixes must be given together, either before the flags or after them. A relative
directory is resolved against the current directory. The runner that creates a run prints its absolute directory.

A runner that joins an existing run inherits its prefixes, its `--continue` directory and its `--claims` directory. If
it gives them too, they must be the same.
"""
function test_prefixes(arguments::Vector{String})::Nothing
    global RUN_PREFIXES
    global RUN_DIRECTORY
    global CONTINUE_DIRECTORY
    global RUNNER_DIRECTORY
    global IS_CREATOR
    global HAS_RUN_PASSED
    global SPREAD_FRACTION

    parsed_arguments = parse_args(arguments, arguments_settings())
    prefixes = parsed_arguments["prefixes"]::Vector{String}
    run_directory = parsed_arguments["run"]::Union{String, Nothing}
    continue_directory = parsed_arguments["continue"]::Union{String, Nothing}
    is_expanded = parsed_arguments["expand"]::Bool
    spread_fraction = parsed_arguments["spread"]::Union{Float64, Nothing}
    claims_directory = parsed_arguments["claims"]::Union{String, Nothing}

    unlock_runner_directory()
    RUN_DIRECTORY = ""
    CONTINUE_DIRECTORY = ""
    RUNNER_DIRECTORY = ""
    IS_CREATOR = false
    HAS_RUN_PASSED = false
    SPREAD_FRACTION = something(spread_fraction, 0.0)

    if is_expanded && continue_directory === nothing
        error("NestedTests: --expand requires --continue")
    end
    if !(0 <= SPREAD_FRACTION < 1)
        error("NestedTests: --spread must be at least 0 and less than 1: $(SPREAD_FRACTION)")
    end
    if run_directory === nothing
        if continue_directory !== nothing
            error("NestedTests: --continue requires --run")
        end
        if spread_fraction !== nothing
            error("NestedTests: --spread requires --run")
        end
        if claims_directory !== nothing
            error("NestedTests: --claims requires --run")
        end
    else
        RUN_DIRECTORY = abspath(run_directory)
        prefixes, CONTINUE_DIRECTORY = create_or_join_run(
            RUN_DIRECTORY,
            continue_directory === nothing ? "" : abspath(continue_directory),
            claims_directory === nothing ? "" : String(rstrip(abspath(claims_directory), '/')),
            prefixes,
            is_expanded,
        )
        # Only the creator prints the run directory. Runners that resolved different directories create different runs,
        # so each of them still prints its own.
        if IS_CREATOR
            println("NestedTests run directory: $(RUN_DIRECTORY)")
        end
    end

    RUN_PREFIXES = Vector{SubString{String}}[split(prefix, "/") for prefix in prefixes]
    return nothing
end

function arguments_settings()::ArgParseSettings
    settings = ArgParseSettings(; prog = "runtests.jl", exc_handler = ArgParse.debug_handler)
    add_arg_table!(
        settings,
        ["--run", "-r"],
        Dict(:arg_type => String, :help => "create the parallel run directory, or join it if it already exists"),
        ["--continue", "-c"],
        Dict(:arg_type => String, :help => "when creating the run, continue the older run in this directory"),
        ["--expand", "-e"],
        Dict(
            :action => :store_true,
            :help => "with --continue, run the union of the older run's prefixes and these, or all with none",
        ),
        ["--spread", "-s"],
        Dict(
            :arg_type => Float64,
            :help => "with --run, where to start in each list of sibling tests, as a fraction from 0 up to 1",
        ),
        ["--claims"],
        Dict(:arg_type => String, :help => "when creating the run, keep its claims in this directory"),
        "prefixes",
        Dict(:arg_type => String, :nargs => '*', :help => "the prefixes of the tests to run"),
    )
    return settings
end

# Creates the run directory, or joins it if another runner created it first. Returns the run's prefixes and its
# `--continue` directory.
function create_or_join_run(
    run_directory::String,
    continue_directory::String,
    claims_directory::String,
    prefixes::Vector{String},
    is_expanded::Bool,
)::Tuple{Vector{String}, String}
    global RUNNER_DIRECTORY
    global IS_CREATOR

    # The prefixes the arguments require the run to have, or `nothing` if they let a joiner inherit the run's.
    requested_prefixes = isempty(prefixes) ? nothing : prefixes
    run_prefixes = prefixes
    if !isempty(continue_directory)
        older_prefixes = read_run_prefixes(continue_directory)
        if !isdir(joinpath(continue_directory, "claims"))
            error(
                "NestedTests: the continued run has no claims: $(continue_directory)\n" *
                "It passed, or its claims were on a local disk that doesn't have them",
            )
        end
        if is_expanded
            is_full = isempty(prefixes) || isempty(older_prefixes)
            requested_prefixes = is_full ? String[] : unique(vcat(older_prefixes, prefixes))
            run_prefixes = requested_prefixes
        elseif isempty(prefixes)
            run_prefixes = older_prefixes
        else
            check_continued_prefixes(continue_directory, older_prefixes, prefixes)
        end
    end

    mkpath(dirname(run_directory))
    try
        mkdir(run_directory)
    catch exception
        if exception isa Base.IOError && exception.code == Base.UV_EEXIST
            return join_run(run_directory, continue_directory, claims_directory, requested_prefixes)
        end
        rethrow(exception)
    end

    # The parent of the runs ignores itself, so a package's own `.gitignore` never needs to change.
    gitignore_path = joinpath(dirname(run_directory), ".gitignore")
    if !ispath(gitignore_path)
        write(gitignore_path, "*\n")
    end

    if isempty(claims_directory)
        mkdir(joinpath(run_directory, "claims"))
    else
        symlink(mkpath(claims_directory), joinpath(run_directory, "claims"))
    end
    mkdir(joinpath(run_directory, "runners"))
    RUNNER_DIRECTORY = claim_runner_directory()
    IS_CREATOR = true
    if !isempty(continue_directory)
        copy_passed_leaves(continue_directory, run_prefixes)
        write(joinpath(run_directory, "continue"), continue_directory * "\n")
    end
    temporary_path, temporary_io = mktemp(RUNNER_DIRECTORY)
    write(temporary_io, join(String[prefix * "\n" for prefix in run_prefixes]))
    close(temporary_io)
    mv(temporary_path, joinpath(run_directory, "prefixes"))

    return (run_prefixes, continue_directory)
end

# Joins a run another runner created. Waits until its creator has written its prefixes. Fails if the creator died
# first, or if the directory holds anything a run being created doesn't. A run that already passed leaves this runner
# nothing to run, and one that failed is an error. Otherwise claims a runner directory.
function join_run(
    run_directory::String,
    continue_directory::String,
    claims_directory::String,
    requested_prefixes::Union{Vector{String}, Nothing},
)::Tuple{Vector{String}, String}
    global RUNNER_DIRECTORY
    global HAS_RUN_PASSED

    prefixes_path = joinpath(run_directory, "prefixes")
    while !isfile(prefixes_path)
        if !isempty(setdiff(readdir(run_directory), ("claims", "runners", "continue", "prefixes")))
            error("NestedTests: not a run directory: $(run_directory)")
        end
        if is_runner_dead(joinpath(run_directory, "runners", "1"))
            error("NestedTests: the creator of the run $(run_directory) died before writing its prefixes")
        end
        sleep(0.1)
    end

    status_path = joinpath(run_directory, "status")
    if isfile(status_path)
        if readchomp(status_path) != "passed"
            error("NestedTests: the run $(run_directory) has ended; use a new run directory")
        end
        HAS_RUN_PASSED = true
        println("NestedTests: the run $(run_directory) already passed, so this runner has nothing to run")
        return (read_run_prefixes(run_directory), "")
    end

    run_prefixes = read_run_prefixes(run_directory)
    if requested_prefixes !== nothing && requested_prefixes != run_prefixes
        error(
            "NestedTests: the run $(run_directory) has the prefixes: $(join(run_prefixes, " "))\n" *
            "This runner requested: $(join(requested_prefixes, " "))\n" *
            "Give the same prefixes, or none",
        )
    end

    continue_path = joinpath(run_directory, "continue")
    run_continue_directory = isfile(continue_path) ? readchomp(continue_path) : ""
    if !isempty(continue_directory) && continue_directory != run_continue_directory
        error(
            "NestedTests: the run $(run_directory) continues: $(run_continue_directory)\n" *
            "Give the same --continue, or none",
        )
    end

    claims_path = joinpath(run_directory, "claims")
    run_claims_directory = islink(claims_path) ? readlink(claims_path) : ""
    if !isempty(claims_directory) && claims_directory != run_claims_directory
        error(
            "NestedTests: the run $(run_directory) keeps its claims in: $(run_claims_directory)\n" *
            "Give the same --claims, or none",
        )
    end

    RUNNER_DIRECTORY = claim_runner_directory()
    return (run_prefixes, run_continue_directory)
end

function read_run_prefixes(run_directory::String)::Vector{String}
    prefixes_path = joinpath(run_directory, "prefixes")
    if !isfile(prefixes_path)
        error("NestedTests: not a run directory: $(run_directory)")
    end
    return readlines(prefixes_path)
end

# Fails unless each of the prefixes lies inside one of the prefixes of the older run. An older run with no prefixes ran
# everything.
function check_continued_prefixes(
    continue_directory::String,
    older_prefixes::Vector{String},
    prefixes::Vector{String},
)::Nothing
    if isempty(older_prefixes)
        return nothing
    end
    older_prefixes_names = Vector{SubString{String}}[split(older_prefix, "/") for older_prefix in older_prefixes]
    for prefix in prefixes
        prefix_names = String.(split(prefix, "/"))
        if !any(
            length(prefix_names) >= length(older_prefix_names) && matches_prefix(prefix_names, older_prefix_names) for
            older_prefix_names in older_prefixes_names
        )
            error(
                "NestedTests: the prefix $(prefix) is not inside the prefixes of the continued run " *
                "$(continue_directory): $(join(older_prefixes, " "))",
            )
        end
    end
    return nothing
end

# Copies each leaf that passed in the older run, and that the run's prefixes cover, into the new claims: its claim and
# its `.ended`. A leaf passed if it ended, and has no `.failed` and no `.listed`. The runners skip a copied leaf, as any
# ended node. Nobody claimed the copies, so they don't count as test cases.
function copy_passed_leaves(continue_directory::String, run_prefixes::Vector{String})::Nothing
    prefixes_names = Vector{SubString{String}}[split(prefix, "/") for prefix in run_prefixes]
    older_entries = Set(readdir(joinpath(continue_directory, "claims")))
    for entry in older_entries
        if endswith(entry, ".ended")
            claim_name = chopsuffix(entry, ".ended")
            if !("$(claim_name).failed" in older_entries) && !("$(claim_name).listed" in older_entries)
                names = String.(split(claim_name, '\t'))
                if isempty(prefixes_names) ||
                   any(matches_prefix(names, prefix_names) for prefix_names in prefixes_names)
                    mkdir(claim_path(names))
                    mkdir("$(claim_path(names)).ended")
                end
            end
        end
    end
    return nothing
end

# The claims of a run are flat. A node's claim is a directory named by the names on its path, joined by tabs. The runner
# that creates it runs the node first. It is never removed. The other files of a node add a suffix to its claim: an
# ended node has a `.ended` directory, and a failed node also has a `.failed` one, created before it. The `.listed` file
# of a parent holds the names of its children, in the order its code calls them.

# The claim of a node, given the names on its path.
function claim_path(names::Vector{String})::String
    return joinpath(RUN_DIRECTORY, "claims", join(names, '\t'))
end

# Claims a node by creating its directory. Returns whether this runner got the claim. It doesn't if another runner
# claimed the node first. Any other failure of the file system is an error.
function claim_node(names::Vector{String})::Bool
    try
        mkdir(claim_path(names))
        return true
    catch exception
        if !(exception isa Base.IOError)
            rethrow(exception)  # untested
        end
        if exception.code == Base.UV_EEXIST
            return false
        end
        error(
            "NestedTests: the file system rejected the claim of the test: $(join(names, "/"))\n" *
            sprint(showerror, exception),
        )
    end
end

# Creates a marker directory, unless it exists. Several runners may end the same parent.
function make_marker(path::String)::Nothing
    try
        mkdir(path)
    catch exception
        if !(exception isa Base.IOError && exception.code == Base.UV_EEXIST)
            rethrow(exception)  # untested
        end
    end
    return nothing
end

# Ends a node, failed or not.
function end_node(names::Vector{String}, is_failed::Bool)::Nothing
    path = claim_path(names)
    if is_failed
        make_marker("$(path).failed")
    end
    make_marker("$(path).ended")
    push!(ENDED_PATHS, join(names, "/"))
    return nothing
end

# Whether a node ended. Remembers the nodes that did, since they never change.
function is_ended(names::Vector{String})::Bool
    path = join(names, "/")
    if path in ENDED_PATHS
        return true
    end
    if isdir("$(claim_path(names)).ended")
        push!(ENDED_PATHS, path)
        return true
    end
    return false
end

# Whether a node may have work: the prefixes select it, and it didn't end.
function is_open(names::Vector{String})::Bool
    return matches_prefixes(names) && !is_ended(names)
end

# Reads the children of a parent another runner listed. Returns whether it was listed.
function read_children(names::Vector{String})::Bool
    listed_path = "$(claim_path(names)).listed"
    if !isfile(listed_path)
        return false
    end
    CHILDREN_NAMES[join(names, "/")] = readlines(listed_path)
    return true
end

# Lists the children of a parent. Writes a temporary file, then renames it, so other runners never read a partial list.
function write_children(names::Vector{String}, children_names::Vector{String})::Nothing
    listed_path = "$(claim_path(names)).listed"
    temporary_path = "$(listed_path).$(getpid())"
    write(temporary_path, join(String[child_name * "\n" for child_name in children_names]))
    Base.Filesystem.rename(temporary_path, listed_path)
    CHILDREN_NAMES[join(names, "/")] = children_names
    return nothing
end

# Whether any of some children of a parent is open.
function has_open_child(parent_names::Vector{String}, children_names::AbstractVector{String})::Bool
    for child_name in children_names
        if is_open(vcat(parent_names, [child_name]))
            return true
        end
    end
    return false
end

# Ends the ancestors of an ended node, from its parent up, while all the children of each ended. Stops at an ancestor
# that ended already, or whose children this runner doesn't know.
function end_ancestors(names::Vector{String})::Nothing
    parent_names = names[1:(end - 1)]
    while !isempty(parent_names)
        children_names = get(CHILDREN_NAMES, join(parent_names, "/"), nothing)
        if children_names === nothing || !is_open(parent_names) || has_open_child(parent_names, children_names)
            return nothing
        end
        end_node(parent_names, false)
        parent_names = parent_names[1:(end - 1)]
    end
    return nothing
end

# Whether a claim no longer blocks: its node ended, or was listed so other runners can enter it.
function is_freed(claim::String)::Bool
    return isdir("$(claim).ended") || isfile("$(claim).listed")
end

# Forgets the nodes a freed claim blocked, so the next pass enters them again.
function forget_freed_claim(claim::String)::Nothing
    filter!(blocked -> !(claim in blocked.second), BLOCKED_PATHS)
    delete!(BLOCKER_TIMES, claim)
    return nothing
end

# Finds the next node for this runner, and claims it. Runs no test code. The leaves are on a ring, and each runner scans
# it from its own start point: the child at its spread fraction, at each level. The scan goes from the start point to
# the end of the tree, then from its beginning. Inside a node off the start path, it starts at the runner's fraction
# among the node's children, and wraps around them, so runners that meet in a subtree start far apart in it. Returns the
# claimed node's names, or `nothing` if no node is left to claim. Then the claims in `held_claims` hold the open nodes.
function find_target(held_claims::Set{String})::Union{Vector{String}, Nothing}
    if SPREAD_FRACTION > 0
        target = find_target_under(String[], true, held_claims)
        if target !== nothing
            return target
        end
    end
    return find_target_under(String[], false, held_claims)
end

# Finds and claims the next node under a listed node. With `is_from_start_point`, the node is on the runner's start
# path, and the scan skips its children before the start point. Otherwise it looks at all of them. Then, if it finds no
# node to claim, it ends the node if all under it ended, or else blocks it on the claims that hold its open nodes, so
# the next searches skip it until one of these claims is freed. A node is held while it is claimed and not listed:
# another runner runs it, or lists its children.
function find_target_under(
    names::Vector{String},
    is_from_start_point::Bool,
    held_claims::Set{String},
)::Union{Vector{String}, Nothing}
    path = join(names, "/")
    children_names = CHILDREN_NAMES[path]
    children_count = length(children_names)
    start_index = floor(Int, SPREAD_FRACTION * children_count) + 1
    if is_from_start_point
        indices = start_index:children_count
    elseif isempty(names)
        indices = 1:children_count
    else
        indices = vcat(start_index:children_count, 1:(start_index - 1))
    end

    node_held_claims = Set{String}()
    for index in indices
        child_names = vcat(names, [children_names[index]])
        if !is_open(child_names)
            continue
        end
        child_path = join(child_names, "/")
        child_blockers = get(BLOCKED_PATHS, child_path, nothing)
        if child_blockers !== nothing
            union!(node_held_claims, child_blockers)
            continue
        end
        claim = claim_path(child_names)
        if !isdir(claim) && claim_node(child_names)
            return child_names
        end
        if haskey(CHILDREN_NAMES, child_path) || read_children(child_names)
            target = find_target_under(child_names, is_from_start_point && index == start_index, node_held_claims)
            if target !== nothing
                return target
            end
        else
            push!(node_held_claims, claim)
            get!(BLOCKER_TIMES, claim, time())
        end
    end

    if !is_from_start_point && !isempty(names)
        if isempty(node_held_claims)
            end_node(names, false)
            end_ancestors(names)
        else
            BLOCKED_PATHS[path] = node_held_claims
        end
    end
    union!(held_claims, node_held_claims)
    return nothing
end

# What this runner knows of the claims, by the path of each node: the nodes that ended, and the children of each listed
# parent, in the order its code calls them. The root's are the registered tests.
const ENDED_PATHS = Set{String}()
const CHILDREN_NAMES = Dict{String, Vector{String}}()

# The nodes whose work this runner found blocked, with the claims that block each. The search skips a blocked node, and
# its claims block the pass, until one of them is freed.
const BLOCKED_PATHS = Dict{String, Set{String}}()

# The names of the node the current pass claimed, and walks to.
const TARGET_NAMES = String[]

# When this runner first saw each blocking claim. A blocked runner checks the oldest first.
const BLOCKER_TIMES = Dict{String, Float64}()

# The claims that blocked the last pass.
ROOT_BLOCKERS::Set{String} = Set{String}()

# How long a blocked runner sleeps before it checks the blocking claims again. It doubles each time, up to the maximum.
const MIN_BACKOFF_SECONDS = 0.05
const MAX_BACKOFF_SECONDS = 1.0

# For each node the current pass entered: the names of the children its code called, and whether the pass only lists
# them.
const CALLED_NAMES = Vector{String}[]
const IS_LISTING = Bool[]

# The number of nodes this runner claimed, per top-level test.
const CLAIMED_CASES = Dict{String, Int}()

# The paths of the nodes this runner failed.
const FAILED_PATHS = String[]

# The paths of the parents this runner failed while listing their children, so their children didn't run.
const UNRAN_PATHS = String[]

# When the current pass started, and whether it claimed a node.
PASS_START_TIME::Float64 = 0.0
IS_CLAIM_PASS::Bool = false

# What a runner counts, for the final report: the time of the passes that claimed a node and of the other passes, the
# static compile within each, the sleeps, and when its first pass started and its last one ended. The static compile
# is the wall time of compiling each test's code just before calling it.
mutable struct RunnerCounters
    claim_seconds::Float64
    claim_compile_seconds::Float64
    other_seconds::Float64
    other_compile_seconds::Float64
    sleep_seconds::Float64
    start_time::Float64
    end_time::Float64
end

RunnerCounters() = RunnerCounters(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0)

# This runner's counters.
COUNTERS::RunnerCounters = RunnerCounters()

# The static compile of the current pass, and the path of the deepest node it entered.
PASS_COMPILE_SECONDS::Float64 = 0.0
PASS_NODE_PATH::String = ""

# The static compile of each node in this runner, by its path. A runner compiles a node's code the first time it
# enters it.
const NODE_COMPILE_SECONDS = Dict{String, Float64}()

# The compile trace of this runner's process, if it runs with `--trace-compile` to a file and with
# `--trace-compile-timing`, or empty. Each line of the trace is a compile, with its milliseconds and its signature.
TRACE_PATH::String = ""

# The size of the trace when this runner's first pass started. For each pass, the size when it ended, whether it claimed
# a node, and the path of the deepest node it entered. And the sizes before and after each static compile that wrote to
# the trace. A line inside such a window is static, and any other line is a compile while a test's code ran.
TRACE_START::Int = 0
const PASS_TRACE_ENDS = Int[]
const IS_CLAIM_PASSES = Bool[]
const PASS_NODE_PATHS = String[]
const STATIC_WINDOWS = Tuple{Int, Int}[]

# The trace of a runner, as its results describe it. See `TRACE_START`.
struct RunnerTrace
    path::String
    start::Int
    pass_ends::Vector{Int}
    is_claim_passes::Vector{Bool}
    pass_node_paths::Vector{String}
    static_windows::Vector{Tuple{Int, Int}}
    function RunnerTrace(path::String, start::Int)
        return new(path, start, Int[], Bool[], String[], Tuple{Int, Int}[])
    end
end

# The compiles of one signature while the tests' code ran, over all the runners: its longest time in one runner, its
# time in all of them, how many runners compiled it, and the node whose pass took the longest time.
mutable struct DynamicCompile
    longest_seconds::Float64
    total_seconds::Float64
    runners::Int
    node_path::String
end

DynamicCompile() = DynamicCompile(0.0, 0.0, 0, "")

# A line of a timed compile trace: its milliseconds, its signature, and whether it recompiled what was compiled before.
const TRACE_LINE = r"^#=\s*([0-9.]+) ms =# (precompile\(.*\))( # recompile)?$"

# The compile trace of this process, if it runs with `--trace-compile` to a file and with `--trace-compile-timing`,
# otherwise empty. Julia 1.10 has no `--trace-compile-timing`, so its trace is never used.
function timed_trace_path()::String
    options = Base.JLOptions()
    if options.trace_compile == C_NULL ||
       !hasfield(Base.JLOptions, :trace_compile_timing) ||
       options.trace_compile_timing == 0
        return ""
    end
    path = unsafe_string(options.trace_compile)
    return path in ("stderr", "stdout") ? "" : path
end

# Reads the trace of each runner once, from its start to the end of its last pass, and gathers its dynamic compiles by
# signature: the lines outside the static windows. A process writes a compile once for each thread that waited on it,
# with about the same time. So in each trace, a signature counts once, at its first line, and a recompile counts once
# per pass, as repeated compile.
function merge_dynamic_compiles(runners_traces::Vector{RunnerTrace})::Dict{String, DynamicCompile}
    compiles = Dict{String, DynamicCompile}()
    for trace in runners_traces
        if isempty(trace.pass_ends)
            continue
        end
        text = open(trace.path) do io
            seek(io, trace.start)
            return String(read(io, trace.pass_ends[end] - trace.start))
        end
        seen_signatures = Set{String}()
        recompiled_signatures = Set{Tuple{Int, String}}()
        line_end = trace.start
        pass_index = 1
        window_index = 1
        for line in eachsplit(text, '\n')
            line_end += sizeof(line) + 1
            while pass_index < length(trace.pass_ends) && line_end > trace.pass_ends[pass_index]
                pass_index += 1
            end
            while window_index <= length(trace.static_windows) && line_end > trace.static_windows[window_index][2]
                window_index += 1
            end
            if window_index <= length(trace.static_windows) && line_end > trace.static_windows[window_index][1]
                continue
            end
            found = match(TRACE_LINE, line)
            if found === nothing
                continue
            end
            seconds = parse(Float64, found[1]::SubString{String}) / 1000
            signature = String(found[2]::SubString{String})
            compile = get!(DynamicCompile, compiles, signature)
            if found[3] !== nothing
                if (pass_index, signature) in recompiled_signatures
                    continue
                end
                push!(recompiled_signatures, (pass_index, signature))
            elseif signature in seen_signatures
                continue
            else
                push!(seen_signatures, signature)
                compile.runners += 1
                if seconds > compile.longest_seconds
                    compile.longest_seconds = seconds
                    compile.node_path = trace.pass_node_paths[pass_index]
                end
            end
            compile.total_seconds += seconds
        end
    end
    return compiles
end

# Writes the dynamic compiles to `compiles.tsv` in the run directory, the costliest first: for each signature, its
# longest time in one runner, its repeated time (the rest of its time in all of them), how many runners compiled it,
# and the node whose pass took the longest time.
function write_dynamic_compiles(compiles::Dict{String, DynamicCompile})::Nothing
    open(joinpath(RUN_DIRECTORY, "compiles.tsv"), "w") do io
        println(io, "once_seconds\trepeated_seconds\trunners\tnode\tsignature")
        for (signature, compile) in sort!(collect(compiles); by = entry -> -entry.second.total_seconds)
            once = @sprintf("%.6f", compile.longest_seconds)
            repeated = @sprintf("%.6f", compile.total_seconds - compile.longest_seconds)
            println(io, "$(once)\t$(repeated)\t$(compile.runners)\t$(compile.node_path)\t$(signature)")
        end
        return nothing
    end
    return nothing
end

# The operations of `flock`.
const LOCK_EXCLUSIVE = Cint(2)
const LOCK_NON_BLOCKING = Cint(4)

# The open lock file of this runner, which holds its lock while the runner lives.
RUNNER_LOCK_IO::Union{IOStream, Nothing} = nothing

# Tries to take the exclusive lock of an open file, without waiting. Returns whether it got the lock.
function try_lock(io::IOStream)::Bool
    return ccall(:flock, Cint, (Cint, Cint), Base.cconvert(Cint, fd(io)), LOCK_EXCLUSIVE | LOCK_NON_BLOCKING) == 0
end

# Takes the runner's lock for its whole life, then writes its host and process id into the lock file. So a lock file
# that has content had its lock taken.
function lock_runner_directory(runner_directory::String)::Nothing
    global RUNNER_LOCK_IO
    io = open(joinpath(runner_directory, "lock"), "a")
    if !try_lock(io)
        error("NestedTests: can't lock the new runner directory: $(runner_directory)")  # untested
    end
    println(io, "$(gethostname()) $(getpid())")
    flush(io)
    RUNNER_LOCK_IO = io
    return nothing
end

# Releases this runner's lock, if it holds one.
function unlock_runner_directory()::Nothing
    global RUNNER_LOCK_IO
    lock_io = RUNNER_LOCK_IO
    if lock_io !== nothing
        close(lock_io)
        RUNNER_LOCK_IO = nothing
    end
    return nothing
end

# Whether another runner is dead: its lock file has content, but its lock can be taken. A missing or empty lock file
# belongs to a runner that is still starting. A runner never asks this of itself: over NFS, a process would get its
# own lock.
function is_runner_dead(runner_directory::String)::Bool
    lock_path = joinpath(runner_directory, "lock")
    if !isfile(lock_path) || filesize(lock_path) == 0
        return false
    end
    return open(lock_path, "r+") do io
        return try_lock(io)
    end
end

# Takes the first free runner number in the run, by creating its directory, and locks it.
function claim_runner_directory()::String
    number = 1
    while true
        runner_directory = joinpath(RUN_DIRECTORY, "runners", string(number))
        is_claimed = false
        try
            mkdir(runner_directory)
            is_claimed = true
        catch exception
            if !(exception isa Base.IOError && exception.code == Base.UV_EEXIST)
                rethrow(exception)  # untested
            end
        end
        if is_claimed
            lock_runner_directory(runner_directory)
            return runner_directory
        end
        number += 1
    end
end

# The terminal this runner started with. During its passes, its stdout goes to its log.
TERMINAL::IO = devnull

# Whether the terminal is interactive. Only then each status line replaces the one before it. Otherwise, as when the
# output goes to a file, each status line is a line of its own.
IS_TERMINAL_INTERACTIVE::Bool = false

# How often a runner prints the status line, and its width.
STATUS_INTERVAL_SECONDS::Float64 = 10.0
const STATUS_WIDTH = 79

# Whether a runner of this run exited: it wrote its `results`. A runner releases its lock only after writing them.
function has_runner_exited(runner_directory::String)::Bool
    return isfile(joinpath(runner_directory, "results"))
end

# Returns the name of another runner of this run that died, or `nothing`. A runner that wrote its `results`, then
# released its lock, isn't dead. So a free lock counts only if the `results` are still missing after it.
function find_dead_runner()::Union{String, Nothing}
    runners_directory = joinpath(RUN_DIRECTORY, "runners")
    for runner in readdir(runners_directory)
        runner_directory = joinpath(runners_directory, runner)
        if runner_directory != RUNNER_DIRECTORY &&
           !has_runner_exited(runner_directory) &&
           is_runner_dead(runner_directory) &&
           !has_runner_exited(runner_directory)
            return runner
        end
    end
    return nothing
end

# Aborts the run: every runner stops before its next pass. The first reason stays.
function abort_run(reason::String)::Nothing
    abort_path = joinpath(RUN_DIRECTORY, "abort")
    if !isfile(abort_path)
        write(abort_path, reason * "\n")
    end
    return nothing
end

# Clears the status line, if the terminal is interactive.
function clear_status_line()::Nothing
    if IS_TERMINAL_INTERACTIVE
        print(TERMINAL, "\r", " "^STATUS_WIDTH, "\r")
    end
    return nothing
end

# Prints a line on the terminal, over the status line if it's interactive.
function print_terminal_line(text::String)::Nothing
    if IS_TERMINAL_INTERACTIVE
        println(TERMINAL, "\r", rpad(text, STATUS_WIDTH))
    else
        println(TERMINAL, text)
    end
    return nothing
end

# Whether a file was touched within the status interval.
function is_recent(path::String)::Bool
    return isfile(path) && time() - mtime(path) < STATUS_INTERVAL_SECONDS
end

# Prints the status line if it's due, and the failed paths no runner printed yet. Any runner may print it, between its
# passes. The `progress` file's time says when it was last printed, and the file lists the failed paths printed so far.
# Whoever creates `progress.lock` prints, after checking the time again, so two runners don't both print.
function print_status_if_due()::Nothing
    progress_path = joinpath(RUN_DIRECTORY, "progress")
    if is_recent(progress_path)
        return nothing
    end

    lock_path = joinpath(RUN_DIRECTORY, "progress.lock")
    try
        mkdir(lock_path)
    catch exception
        if exception isa Base.IOError && exception.code == Base.UV_EEXIST
            return nothing
        end
        rethrow(exception)  # untested
    end

    try
        if is_recent(progress_path)
            return nothing  # untested
        end
        passed_count, failed_paths = read_claimed_results()
        printed_paths = isfile(progress_path) ? Set(readlines(progress_path)) : Set{String}()
        new_failed_paths = sort!(String[path for path in failed_paths if !(path in printed_paths)])
        open(progress_path, "a") do io
            for path in new_failed_paths
                print_terminal_line("Failed: $(path)")
                println(io, path)
            end
            return nothing
        end
        touch(progress_path)
        text = status_text(passed_count, length(failed_paths))
        if IS_TERMINAL_INTERACTIVE
            print(TERMINAL, "\r", rpad(text, STATUS_WIDTH))
        else
            println(TERMINAL, text)
        end
        flush(TERMINAL)
    finally
        rm(lock_path)
    end
    return nothing
end

# Reads the claims of the run. Returns how many leaves passed (ended, not failed, and not listed), and the paths of the
# nodes that failed. The leaves a continued run copied count as passed.
function read_claimed_results()::Tuple{Int, Vector{String}}
    entries = Set(readdir(joinpath(RUN_DIRECTORY, "claims")))
    passed_count = 0
    failed_paths = String[]
    for entry in entries
        if endswith(entry, ".failed")
            push!(failed_paths, replace(chopsuffix(entry, ".failed"), '\t' => '/'))
        elseif endswith(entry, ".ended")
            claim_name = chopsuffix(entry, ".ended")
            if !("$(claim_name).failed" in entries) && !("$(claim_name).listed" in entries)
                passed_count += 1
            end
        end
    end
    return (passed_count, failed_paths)
end

# The status line: the leaves that passed, the nodes that failed, the runners still running, and the time since the
# run was created.
function status_text(passed_count::Int, failed_count::Int)::String
    running = count(readdir(joinpath(RUN_DIRECTORY, "runners"))) do runner
        return !has_runner_exited(joinpath(RUN_DIRECTORY, "runners", runner))
    end
    elapsed_seconds = time() - stat(joinpath(RUN_DIRECTORY, "prefixes")).ctime
    return "$(passed_count) passed, $(failed_count) failed, $(running) running, " *
           "$(duration_text(elapsed_seconds)) elapsed"
end

# A duration in whole seconds under a minute, otherwise in whole minutes.
function duration_text(seconds::Float64)::String
    return seconds < 60 ? "$(round(Int, seconds))s" : "$(round(Int, seconds / 60))m"
end

# Resets what a runner knows and counts, for a new run.
function reset_runner_state!()::Nothing
    global COUNTERS
    global TERMINAL
    global IS_TERMINAL_INTERACTIVE
    empty!(ENDED_PATHS)
    empty!(CHILDREN_NAMES)
    empty!(BLOCKED_PATHS)
    empty!(BLOCKER_TIMES)
    empty!(CLAIMED_CASES)
    empty!(FAILED_PATHS)
    empty!(UNRAN_PATHS)
    empty!(NODE_COMPILE_SECONDS)
    empty!(PASS_TRACE_ENDS)
    empty!(IS_CLAIM_PASSES)
    empty!(PASS_NODE_PATHS)
    empty!(STATIC_WINDOWS)
    COUNTERS = RunnerCounters()
    TERMINAL = stdout
    IS_TERMINAL_INTERACTIVE = stdout isa Base.TTY
    return nothing
end

# Runs this runner's passes, with its test output going to its log, and prints its own line. The creator then also
# ends the run.
function run_parallel_tests()::Nothing
    reset_runner_state!()
    start_time_ns = time_ns()
    CHILDREN_NAMES[""] = String[name for (name, _) in REGISTERED_TESTS]

    runner_name = basename(RUNNER_DIRECTORY)
    log_path = joinpath(RUNNER_DIRECTORY, "log")
    status = "error"
    try
        status = open(log_path, "a") do log_io
            return redirect_stdout(log_io) do
                return redirect_stderr(log_io) do
                    return with_logger(run_passes, ConsoleLogger(log_io))
                end
            end
        end
    catch exception
        abort_run("the runner $(runner_name) failed: $(sprint(showerror, exception))")
        rethrow(exception)
    finally
        write_results(status)
        if !IS_CREATOR || status == "error"
            unlock_runner_directory()
        end
        if IS_CREATOR && status == "error"
            write(joinpath(RUN_DIRECTORY, "status"), "failed\n")
        end
    end

    cases = sum(values(CLAIMED_CASES); init = 0)
    print_terminal_line(
        "NestedTests runner $(runner_name): ran $(cases) test cases, $(length(FAILED_PATHS)) failed; " *
        "log: $(log_path)",
    )
    if IS_CREATOR
        try
            finish_run(start_time_ns)
        finally
            unlock_runner_directory()
        end
    elseif status != "passed"
        throw(Test.FallbackTestSetException("NestedTests runner $(runner_name): $(status); log: $(log_path)"))
    end
    return nothing
end

# Runs passes until all the tests ended, or the run is aborted, or it passed. While other runners' claims block all the
# work, checks them, the oldest first, and sleeps between the checks. Returns the runner's status: passed, failed or
# aborted.
function run_passes()::String
    global TRACE_PATH
    global TRACE_START

    abort_path = joinpath(RUN_DIRECTORY, "abort")
    passed_path = joinpath(RUN_DIRECTORY, "claims", PASSED_MARKER)
    backoff_seconds = MIN_BACKOFF_SECONDS
    next_status_time = 0.0
    TRACE_PATH = timed_trace_path()
    TRACE_START = isempty(TRACE_PATH) ? 0 : filesize(TRACE_PATH)
    COUNTERS.start_time = time()
    # A runner which started late may find the run passed, and its claims being deleted, so it stops.
    while !isfile(abort_path) && !isfile(passed_path)
        if time() >= next_status_time
            next_status_time = time() + STATUS_INTERVAL_SECONDS
            print_status_if_due()
        end

        failures_count = length(FAILED_PATHS)
        result = run_pass()
        if ABORT_ON_FIRST_FAILURE && length(FAILED_PATHS) > failures_count
            abort_run("the test $(FAILED_PATHS[end]) failed")
        end

        if result == :finished
            break
        elseif result == :worked
            backoff_seconds = MIN_BACKOFF_SECONDS
            continue
        end

        @assert result == :blocked
        freed_claim = nothing
        for claim in sort!(collect(ROOT_BLOCKERS); by = claim -> BLOCKER_TIMES[claim])
            if is_freed(claim)
                freed_claim = claim
                break
            end
        end
        if freed_claim !== nothing
            forget_freed_claim(freed_claim)
            backoff_seconds = MIN_BACKOFF_SECONDS
            continue
        end

        dead_runner = find_dead_runner()
        if dead_runner !== nothing
            abort_run("the runner $(dead_runner) died")
            break
        end
        sleep_start_time = time()
        sleep(backoff_seconds)
        backoff_seconds = min(2 * backoff_seconds, MAX_BACKOFF_SECONDS)
        COUNTERS.sleep_seconds += time() - sleep_start_time
    end
    return isfile(abort_path) ? "aborted" : isempty(FAILED_PATHS) ? "passed" : "failed"
end

# Writes this runner's results: its status, the cases it claimed per top-level test, the paths it failed, the failed
# parents whose children didn't run, its counters, the static compile of each node, and if it was traced, its trace as
# `TRACE_START` describes it. Writes a temporary file, then renames it, so the results exist only once they are
# complete.
function write_results(status::String)::Nothing
    results_path = joinpath(RUNNER_DIRECTORY, "results")
    temporary_path = "$(results_path).$(getpid())"
    open(temporary_path, "w") do io
        println(io, "status\t$(status)")
        for (top_name, cases) in CLAIMED_CASES
            println(io, "cases\t$(top_name)\t$(cases)")
        end
        for path in FAILED_PATHS
            println(io, "fail\t$(path)")
        end
        for path in UNRAN_PATHS
            println(io, "unran\t$(path)")
        end
        for field in fieldnames(RunnerCounters)
            println(io, "counter\t$(field)\t$(@sprintf("%.6f", getfield(COUNTERS, field)))")
        end
        for (path, seconds) in NODE_COMPILE_SECONDS
            println(io, "compile\t$(@sprintf("%.6f", seconds))\t$(path)")
        end
        if !isempty(TRACE_PATH)
            println(io, "trace\t$(TRACE_START)\t$(TRACE_PATH)")
            for (pass_end, is_claim_pass, node_path) in zip(PASS_TRACE_ENDS, IS_CLAIM_PASSES, PASS_NODE_PATHS)
                println(io, "pass\t$(pass_end)\t$(is_claim_pass)\t$(node_path)")
            end
            for (window_start, window_end) in STATIC_WINDOWS
                println(io, "window\t$(window_start)\t$(window_end)")
            end
        end
        return nothing
    end
    Base.Filesystem.rename(temporary_path, results_path)
    return nothing
end

# Ends the run, in the creator. Waits until every other runner has exited or died. Then prints one line per top-level
# test, and the logs of the runners that didn't pass, writes the run's status, and throws if the run failed.
function finish_run(start_time_ns::UInt64)::Nothing
    runners_directory = joinpath(RUN_DIRECTORY, "runners")
    abort_path = joinpath(RUN_DIRECTORY, "abort")
    dead_runners = String[]
    while true
        print_status_if_due()
        is_waiting = false
        for runner in readdir(runners_directory)
            runner_directory = joinpath(runners_directory, runner)
            if runner_directory == RUNNER_DIRECTORY || has_runner_exited(runner_directory) || runner in dead_runners
                continue
            end
            if is_runner_dead(runner_directory)
                if !has_runner_exited(runner_directory)
                    push!(dead_runners, runner)
                    abort_run("the runner $(runner) died")
                end
            else
                is_waiting = true
            end
        end
        if !is_waiting
            break
        end
        sleep(0.5)
    end

    # The time the creator spends reading the results and the traces is overhead.
    reading_start_time = time()
    cases_per_top = Dict{String, Int}()
    failed_paths = Set{String}()
    unran_paths = Set{String}()
    failed_runners = copy(dead_runners)
    runners_counters = RunnerCounters[]
    longest_node_compile_seconds = Dict{String, Float64}()
    runners_traces = RunnerTrace[]
    is_traced = true
    for runner in readdir(runners_directory)
        results_path = joinpath(runners_directory, runner, "results")
        if !isfile(results_path)
            continue
        end
        counters = RunnerCounters()
        push!(runners_counters, counters)
        trace = nothing
        for line in readlines(results_path)
            columns = split(line, '\t'; limit = 4)
            if columns[1] == "status" && columns[2] != "passed"
                push!(failed_runners, runner)
            elseif columns[1] == "cases"
                cases_per_top[columns[2]] = get(cases_per_top, columns[2], 0) + parse(Int, columns[3])
            elseif columns[1] == "fail"
                push!(failed_paths, columns[2])
            elseif columns[1] == "unran"
                push!(unran_paths, columns[2])
            elseif columns[1] == "counter"
                setfield!(counters, Symbol(columns[2]), parse(Float64, columns[3]))
            elseif columns[1] == "compile"
                path = String(columns[3])
                seconds = parse(Float64, columns[2])
                longest_node_compile_seconds[path] = max(get(longest_node_compile_seconds, path, 0.0), seconds)
            elseif columns[1] == "trace"
                trace = RunnerTrace(String(columns[3]), parse(Int, columns[2]))
            elseif columns[1] == "pass" && trace !== nothing
                push!(trace.pass_ends, parse(Int, columns[2]))
                push!(trace.is_claim_passes, columns[3] == "true")
                push!(trace.pass_node_paths, String(columns[4]))
            elseif columns[1] == "window" && trace !== nothing
                push!(trace.static_windows, (parse(Int, columns[2]), parse(Int, columns[3])))
            end
        end
        if trace === nothing || !isfile(trace.path)
            is_traced = false
        else
            push!(runners_traces, trace)
        end
    end
    static_once_seconds = sum(values(longest_node_compile_seconds); init = 0.0)
    dynamic_compiles = is_traced ? merge_dynamic_compiles(runners_traces) : nothing
    if dynamic_compiles !== nothing
        write_dynamic_compiles(dynamic_compiles)
    end
    reading_seconds = time() - reading_start_time
    clear_status_line()

    # A failed parent whose children didn't run hides an unknown number of test cases.
    failed_lines = String[]
    for (top_name, _) in REGISTERED_TESTS
        if matches_prefixes([top_name])
            cases = get(cases_per_top, top_name, 0)
            is_in_top = path -> path == top_name || startswith(path, top_name * "/")
            failures = count(is_in_top, failed_paths)
            if failures == 0
                printstyled("$(top_name)/... : all $(cases) test cases passed\n"; color = :green)
            else
                cases_text = any(is_in_top, unran_paths) ? "?" : string(cases)
                push!(failed_lines, "$(top_name)/... : $(failures) failed out of $(cases_text) test cases")
                printstyled(failed_lines[end] * "\n"; color = :red)
            end
        end
    end
    unique!(sort!(failed_runners))
    for runner in failed_runners
        log_path = joinpath(runners_directory, runner, "log")
        println("NestedTests log of the runner $(runner):")
        print(isfile(log_path) ? read(log_path, String) : "(none)\n")
    end

    cases = sum(values(cases_per_top); init = 0)
    for line in report_lines(runners_counters, static_once_seconds, dynamic_compiles, reading_seconds, cases, time())
        println(line)
    end

    if isfile(abort_path)
        push!(failed_lines, "The run was aborted: $(readchomp(abort_path))")
    end
    if !isempty(failed_runners)
        push!(failed_lines, "The runners that didn't pass: $(join(failed_runners, " "))")
    end
    # A run that failed may have stopped before it reached the tests of some prefixes.
    if isempty(failed_lines)
        prefixes = unmatched_prefixes()
        if !isempty(prefixes)
            push!(failed_lines, "The prefixes that matched no test: $(join(prefixes, " "))")
        end
    end
    is_passed = isempty(failed_lines) && isempty(failed_runners)
    rm(joinpath(RUN_DIRECTORY, "progress"); force = true)
    write(joinpath(RUN_DIRECTORY, "status"), is_passed ? "passed\n" : "failed\n")
    if !is_passed
        throw(Test.FallbackTestSetException(join(failed_lines, "\n")))
    end
    empty_claims_in_background(RUN_DIRECTORY)
    prune_older_runs()

    elapsed_time_s = (time_ns() - start_time_ns) / 1e9
    printstyled(
        "NestedTests run: all $(sum(values(cases_per_top); init = 0)) test cases passed " *
        "in $(@sprintf("%.2f", elapsed_time_s)) seconds\n";
        color = :green,
    )
    return nothing
end

# A duration for the report: tenths of a second under a minute, otherwise minutes and seconds.
function report_duration(seconds::Float64)::String
    if round(seconds; digits = 1) < 60
        return @sprintf("%.1fs", seconds)
    end
    minutes, rest_seconds = divrem(round(Int, seconds), 60)
    return "$(minutes)m$(lpad(rest_seconds, 2, '0'))s"
end

# The lines of the final report, from the counters of the runners, the static compile once (each node's longest over
# the runners), the dynamic compiles from the traces (or `nothing` if some runner wasn't traced), and the time the
# creator spent reading them. All the times but the wall time are summed over the runners. Work is what a serial run
# would also spend: the passes that claimed a node, without their static compile, and each node's static compile once.
# Waste is what parallel adds: the rest of the static compile, the other passes without their static compile, the
# sleeps, and the overhead between passes and in reading. The dynamic compile happens while the tests' code runs, so it
# is inside the passes' time. Its times are summed over threads, so it is shown on its own line. The wall time starts
# at the first pass of the first runner, after loading the tests.
function report_lines(
    runners_counters::Vector{RunnerCounters},
    static_once_seconds::Float64,
    dynamic_compiles::Union{Dict{String, DynamicCompile}, Nothing},
    reading_seconds::Float64,
    cases::Int,
    end_time::Float64,
)::Vector{String}
    claim_seconds = other_seconds = static_seconds = sleep_seconds = 0.0
    overhead_seconds = reading_seconds
    start_time = end_time
    for counters in runners_counters
        claim_seconds += counters.claim_seconds - counters.claim_compile_seconds
        other_seconds += counters.other_seconds - counters.other_compile_seconds
        static_seconds += counters.claim_compile_seconds + counters.other_compile_seconds
        sleep_seconds += counters.sleep_seconds
        if counters.start_time > 0
            start_time = min(start_time, counters.start_time)
            passes_seconds = counters.claim_seconds + counters.other_seconds + counters.sleep_seconds
            overhead_seconds += max(counters.end_time - counters.start_time - passes_seconds, 0.0)
        end
    end

    static_repeated_seconds = max(static_seconds - static_once_seconds, 0.0)
    serial_seconds = claim_seconds + static_once_seconds
    waste_seconds = static_repeated_seconds + other_seconds + sleep_seconds + overhead_seconds
    wall_seconds = end_time - start_time
    speedup = wall_seconds > 0 ? serial_seconds / wall_seconds : 0.0
    runners = length(runners_counters)

    dynamic_line = if dynamic_compiles === nothing
        "  compile while the tests ran: not traced; run the runners with " *
        "--trace-compile=<file> --trace-compile-timing (Julia 1.12 or later)"
    else
        dynamic_once_seconds = sum((compile.longest_seconds for compile in values(dynamic_compiles)); init = 0.0)
        dynamic_seconds = sum((compile.total_seconds for compile in values(dynamic_compiles)); init = 0.0)
        "  compile while the tests ran, summed over threads: once $(report_duration(dynamic_once_seconds)), " *
        "repeated $(report_duration(dynamic_seconds - dynamic_once_seconds)) (see compiles.tsv)"
    end

    return [
        "NestedTests report: $(runners) runners, $(cases) cases, $(report_duration(wall_seconds)) wall",
        "  summed over the runners' wall clocks:",
        "  work $(report_duration(serial_seconds)): test cases $(report_duration(claim_seconds)), " *
        "compile once $(report_duration(static_once_seconds))",
        "  waste $(report_duration(waste_seconds)): repeated compile $(report_duration(static_repeated_seconds)), " *
        "setup that ran no case $(report_duration(other_seconds)), sleeps $(report_duration(sleep_seconds)), " *
        "overhead $(report_duration(overhead_seconds))",
        dynamic_line,
        "  speedup $(@sprintf("%.1f", speedup))x over an estimated serial $(report_duration(serial_seconds)) " *
        "($(round(Int, 100 * speedup / runners))% of the ideal $(runners)x)",
    ]
end

# The marker a passed run leaves in its claims. It starts with `.`, so no test's claim has its name.
const PASSED_MARKER = ".passed"

# Deletes the claims of a passed run in the background, but keeps their directory, with a marker that the run passed.
# A runner which starts late, after the run passed, may still write its compile trace there, and stops at the marker.
# A later run deletes the directory when it prunes this one.
function empty_claims_in_background(run_directory::String)::Nothing
    claims_directory = realpath(joinpath(run_directory, "claims"))
    touch(joinpath(claims_directory, PASSED_MARKER))
    empty_command = `find $(claims_directory) -mindepth 1 -not -name $(PASSED_MARKER) -delete`
    run(pipeline(detach(empty_command); stdout = devnull, stderr = devnull); wait = false)
    println("NestedTests: emptying $(claims_directory) in the background, except for $(PASSED_MARKER)")
    return nothing
end

# Deletes the claims of a run in the background. Claims kept in a `--claims` directory are deleted there, if they
# exist on this machine, and the run's link to them is removed.
function delete_claims_in_background(run_directory::String)::Nothing
    claims_path = joinpath(run_directory, "claims")
    if islink(claims_path)
        local_claims_directory = readlink(claims_path)
        if isdir(local_claims_directory)
            delete_in_background(local_claims_directory, dirname(local_claims_directory))
        end
        rm(claims_path)
    elseif isdir(claims_path)
        delete_in_background(claims_path, dirname(run_directory))
    end
    return nothing
end

# Deletes a directory in the background, since deleting many files over NFS takes minutes. Moves it into a new
# directory under `.deleted` in a parent directory, which no prune takes for a run, then starts a detached `rm -rf` of
# that, and says so. The parent must hold the directory, so the move stays on one file system.
function delete_in_background(path::String, parent_directory::String)::Nothing
    trash_directory = mktempdir(
        mkpath(joinpath(parent_directory, ".deleted"));
        prefix = replace(relpath(path, parent_directory), '/' => '-') * "-",
        cleanup = false,
    )
    Base.Filesystem.rename(path, joinpath(trash_directory, basename(path)))
    run(pipeline(detach(`rm -rf $(trash_directory)`); stdout = devnull, stderr = devnull); wait = false)
    println("NestedTests: deleting $(path) in the background: moved it to $(trash_directory), running rm -rf on it")
    return nothing
end

# Deletes the older runs beside this one that this run's prefixes cover. A run is older by the `ctime` of its
# `prefixes`. A run still going, with no `status` and a live runner, is kept.
function prune_older_runs()::Nothing
    parent_directory = dirname(RUN_DIRECTORY)
    run_prefixes = read_run_prefixes(RUN_DIRECTORY)
    run_time = stat(joinpath(RUN_DIRECTORY, "prefixes")).ctime
    for name in readdir(parent_directory)
        run_directory = joinpath(parent_directory, name)
        prefixes_path = joinpath(run_directory, "prefixes")
        if run_directory == RUN_DIRECTORY || !isfile(prefixes_path) || stat(prefixes_path).ctime >= run_time
            continue
        end
        if !does_cover(run_prefixes, readlines(prefixes_path))
            continue
        end
        if !isfile(joinpath(run_directory, "status")) && has_live_runner(run_directory)
            continue
        end
        delete_claims_in_background(run_directory)
        delete_in_background(run_directory, parent_directory)
    end
    return nothing
end

# Whether prefixes cover older prefixes: each older prefix lies inside one of them. No prefixes cover everything, and
# older prefixes of none are covered only by none.
function does_cover(prefixes::Vector{String}, older_prefixes::Vector{String})::Bool
    if isempty(prefixes)
        return true
    end
    if isempty(older_prefixes)
        return false
    end
    prefixes_names = Vector{SubString{String}}[split(prefix, "/") for prefix in prefixes]
    return all(older_prefixes) do older_prefix
        older_names = String.(split(older_prefix, "/"))
        return any(
            length(older_names) >= length(prefix_names) && matches_prefix(older_names, prefix_names) for
            prefix_names in prefixes_names
        )
    end
end

# The run's prefixes that no claimed test lies inside. The claims include the leaves copied from a continued run.
function unmatched_prefixes()::Vector{String}
    claims_names = Vector{String}[String.(split(entry, '\t')) for entry in readdir(joinpath(RUN_DIRECTORY, "claims"))]
    return filter(read_run_prefixes(RUN_DIRECTORY)) do prefix
        prefix_names = split(prefix, "/")
        return !any(
            length(names) >= length(prefix_names) && matches_prefix(names, prefix_names) for names in claims_names
        )
    end
end

# Whether a run has a runner that may still be live: one with a lock file that isn't dead.
function has_live_runner(run_directory::String)::Bool
    runners_directory = joinpath(run_directory, "runners")
    if !isdir(runners_directory)
        return false
    end
    return any(readdir(runners_directory)) do runner
        runner_directory = joinpath(runners_directory, runner)
        return isfile(joinpath(runner_directory, "lock")) && !is_runner_dead(runner_directory)
    end
end

# Runs one pass. It first finds and claims the next node, then walks to it from the root, whose code calls the
# registered top-level tests in order. Returns `:worked` if the pass claimed a node. Returns `:blocked` if other
# runners' claims block all the work, with the claims in `ROOT_BLOCKERS`. Returns `:finished` if all the tests ended.
function run_pass()::Symbol
    global DEPTH
    global FULL_NAME
    global PASS_START_TIME
    global IS_CLAIM_PASS
    global PASS_COMPILE_SECONDS
    global PASS_NODE_PATH
    global ROOT_BLOCKERS

    DEPTH = 1
    # Each test starts from the saved state of the global random generator.
    copy!(Random.default_rng(), SAVED_RNG)  # NOFLOSS
    PASS_START_TIME = time()
    IS_CLAIM_PASS = false
    PASS_COMPILE_SECONDS = 0.0
    PASS_NODE_PATH = ""
    push!(SIBLINGS_NAMES, Set{String}())
    push!(CALLED_NAMES, String[])
    push!(IS_LISTING, false)
    result = :worked
    try
        held_claims = Set{String}()
        target_names = find_target(held_claims)
        if target_names === nothing
            ROOT_BLOCKERS = held_claims
            result = isempty(ROOT_BLOCKERS) ? :finished : :blocked
        else
            append!(TARGET_NAMES, target_names)
            @assert any(registered -> registered.first == TARGET_NAMES[1], REGISTERED_TESTS)
            for (name, code) in REGISTERED_TESTS
                parallel_nested_test(code, name)
            end
        end
    catch exception
        if !(exception isa DoneNestedTestException)
            rethrow(exception)
        end
    finally
        empty!(TEST_NAMES)
        empty!(SIBLINGS_NAMES)
        empty!(CALLED_NAMES)
        empty!(IS_LISTING)
        empty!(TARGET_NAMES)
        FULL_NAME = ""  # NOLINT
        DEPTH = 0  # NOLINT
        count_pass()
    end
    return result
end

# Adds the time of the pass that just ended, and its static compile, to this runner's counters. If the runner is
# traced, records the trace's size and the deepest node the pass entered, so the creator knows which of the trace's
# compiles belong to the pass.
function count_pass()::Nothing
    COUNTERS.end_time = time()
    seconds = COUNTERS.end_time - PASS_START_TIME
    if IS_CLAIM_PASS
        COUNTERS.claim_seconds += seconds
        COUNTERS.claim_compile_seconds += PASS_COMPILE_SECONDS
    else
        COUNTERS.other_seconds += seconds
        COUNTERS.other_compile_seconds += PASS_COMPILE_SECONDS
    end
    if !isempty(TRACE_PATH)
        push!(PASS_TRACE_ENDS, filesize(TRACE_PATH))
        push!(IS_CLAIM_PASSES, IS_CLAIM_PASS)
        push!(PASS_NODE_PATHS, PASS_NODE_PATH)
    end
    return nothing
end

# Compiles a node's code just before it runs: its closure, and everything the closure calls statically. Adds the wall
# time to the pass's static compile and to the node's. Code compiled before takes almost no time. If the runner is
# traced, records the part of the trace this compile wrote, if any.
Base.@nospecializeinfer function compile_node_code(@nospecialize(code::Function), path::String)::Nothing
    global PASS_COMPILE_SECONDS
    trace_start = isempty(TRACE_PATH) ? 0 : filesize(TRACE_PATH)
    start_time = time()
    precompile(code, ())
    seconds = time() - start_time
    PASS_COMPILE_SECONDS += seconds
    NODE_COMPILE_SECONDS[path] = get(NODE_COMPILE_SECONDS, path, 0.0) + seconds
    if !isempty(TRACE_PATH)
        trace_end = filesize(TRACE_PATH)
        if trace_end > trace_start
            push!(STATIC_WINDOWS, (trace_start, trace_end))
        end
    end
    return nothing
end

# A node in a parallel pass. The pass enters only the nodes on the path to its target. The target runs with its
# children skipped, to list them, and that ends the pass. A leaf target ends then. A parent ends when all its children
# ended, or when it fails. A node on the path whose code doesn't call the next node of the path is an error.
Base.@nospecializeinfer function parallel_nested_test(@nospecialize(code::Function), name::AbstractString)::Nothing
    global FULL_NAME
    global DEPTH
    global PASS_NODE_PATH

    check_test_name(name, TEST_NAMES)
    if name in SIBLINGS_NAMES[DEPTH]
        error("NestedTests: two sibling tests have the same name: $(join(vcat(TEST_NAMES, [name]), "/"))")
    end
    push!(SIBLINGS_NAMES[DEPTH], String(name))
    push!(CALLED_NAMES[end], String(name))
    if IS_LISTING[end]
        return nothing
    end

    names = vcat(TEST_NAMES, [String(name)])
    entry = enter_parallel_node(names)
    if entry == :skip
        return nothing
    end

    push!(TEST_NAMES, name)
    FULL_NAME = join(TEST_NAMES, "/")
    DEPTH += 1
    push!(SIBLINGS_NAMES, Set{String}())
    called_names = String[]
    push!(CALLED_NAMES, called_names)
    push!(IS_LISTING, entry == :list)

    path = join(names, "/")::String
    PASS_NODE_PATH = path
    compile_node_code(code, path)
    is_listed = false
    is_failed = false
    try
        # The barrier stops inference from compiling the code of the whole subtree of each top-level test up front.
        Base.inferencebarrier(code)()
        is_listed = entry == :list && !isempty(called_names)
    catch exception
        if !(exception isa Test.FallbackTestSetException)
            rethrow(exception)
        end
        is_failed = true
        push!(FAILED_PATHS, path)
        if entry == :list && !isempty(called_names)
            push!(UNRAN_PATHS, path)
        end
    finally
        pop!(TEST_NAMES)
        FULL_NAME = join(TEST_NAMES, "/")  # NOLINT
        DEPTH -= 1
        pop!(SIBLINGS_NAMES)
        pop!(CALLED_NAMES)
        pop!(IS_LISTING)
    end

    if !is_failed
        if is_listed
            write_children(names, called_names)
            return throw(DoneNestedTestException(true))
        elseif entry == :enter
            error(
                "NestedTests: the code of the test $(path) didn't call the test: " *
                join(TARGET_NAMES[1:(length(names) + 1)], "/"),
            )
        end
    end

    end_node(names, is_failed)
    end_ancestors(names)
    return throw(DoneNestedTestException(true))
end

# How a parallel pass treats a node: `:enter` a node on the path to its target, `:list` the target itself, to run it
# with its children skipped, and `:skip` any other node.
function enter_parallel_node(names::Vector{String})::Symbol
    global IS_CLAIM_PASS

    if length(names) > length(TARGET_NAMES) || view(TARGET_NAMES, 1:length(names)) != names
        return :skip
    elseif length(names) < length(TARGET_NAMES)
        return :enter
    end
    CLAIMED_CASES[names[1]] = get(CLAIMED_CASES, names[1], 0) + 1
    IS_CLAIM_PASS = true
    @info "Test $(join(names, "/"))..."
    return :list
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
Base.@nospecializeinfer function nested_test(@nospecialize(code::Function), name::AbstractString)::Nothing
    if DEPTH == 0
        check_test_name(name, String[])
        if any(registered_name == name for (registered_name, _) in REGISTERED_TESTS)
            error("NestedTests: two top-level tests have the same name: $(name)")
        end
        push!(REGISTERED_TESTS, String(name) => code)
    elseif !isempty(RUN_DIRECTORY)
        parallel_nested_test(code, name)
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

With a run directory (`--run`, see [`test_prefixes`](@ref)), this process is one of the run's runners. Each runner
claims the tests no other runner has claimed, so no test runs twice. A runner's test output goes to its log, in the run
directory, and it prints one line with its counts. Its log messages go to that log through a `ConsoleLogger` of its own,
so a logger the test script installed isn't used. It returns once every test in the run has ended, in any runner. The
runner that created the run then waits for the others, prints one line per top-level test and the logs of the runners
that didn't pass, and fails if the run did. A runner which starts after the run passed runs nothing, and doesn't fail.
"""
function run_nested_tests()::Nothing
    global SAVED_RNG
    # Tests use the global random generator. Each test starts from its state here, so its results don't depend on the
    # tests that ran before it.
    SAVED_RNG = copy(Random.default_rng())  # NOFLOSS

    if !isempty(RUN_DIRECTORY)
        try
            if !HAS_RUN_PASSED
                run_parallel_tests()
            end
        finally
            empty!(REGISTERED_TESTS)
        end
        return nothing
    end

    failures = String[]
    empty!(MATCHED_PREFIXES)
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
    if isempty(failures)
        prefixes = String[join(prefix, "/") for prefix in RUN_PREFIXES if !(prefix in MATCHED_PREFIXES)]
        if !isempty(prefixes)
            push!(failures, "The prefixes that matched no test: $(join(prefixes, " "))")
        end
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

Base.@nospecializeinfer function top_nested_test(@nospecialize(code::Function), name::AbstractString)::Nothing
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
            # Each test starts from the saved state of the global random generator.
            copy!(Random.default_rng(), SAVED_RNG)  # NOFLOSS
            THIS_TEST[1] = 0
            empty!(SIBLINGS_NAMES)
            push!(SIBLINGS_NAMES, Set{String}())
            try
                deep_nested_test(code, name)
            catch exception
                if !(exception isa DoneNestedTestException)
                    rethrow(exception)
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
        empty!(SIBLINGS_NAMES)
        DEPTH = 0
        CASES = 0  # NOLINT
        ERRORS = 0  # NOLINT
    end
end

Base.@nospecializeinfer function deep_nested_test(@nospecialize(code::Function), name::AbstractString)::Nothing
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

    check_test_name(name, TEST_NAMES)
    if name in SIBLINGS_NAMES[DEPTH]
        error("NestedTests: two sibling tests have the same name: $(join(vcat(TEST_NAMES, [name]), "/"))")
    end
    push!(SIBLINGS_NAMES[DEPTH], String(name))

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
    push!(SIBLINGS_NAMES, Set{String}())

    is_done = false
    is_case = true
    try
        if matches_prefixes(TEST_NAMES)
            for prefix in RUN_PREFIXES
                if length(TEST_NAMES) >= length(prefix) && matches_prefix(TEST_NAMES, prefix)
                    push!(MATCHED_PREFIXES, prefix)
                end
            end
            # The barrier stops inference from compiling the code of the whole subtree of each top-level test up front.
            Base.inferencebarrier(code)()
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
        pop!(SIBLINGS_NAMES)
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
