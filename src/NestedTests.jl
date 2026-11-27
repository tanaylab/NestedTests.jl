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

# Fails unless the name can be a claim directory. A name can't be empty, start with `.`, or contain `/`, a tab or a
# newline. This applies in serial runs too, so a test can't pass serially and then fail in parallel.
function check_test_name(name::AbstractString, parent_names::Vector{String})::Nothing
    if isempty(name) || startswith(name, ".") || any(character -> character in ('/', '\t', '\n'), name)
        location = isempty(parent_names) ? "" : " in: $(join(parent_names, "/"))"
        error(
            "NestedTests: invalid test name: $(repr(name))$(location)\n" *
            "A test name can't be empty, start with `.`, or contain `/`, a tab or a newline",
        )
    end
    return nothing
end

# The absolute path of the parallel run directory, or empty for a serial run.
RUN_DIRECTORY::String = ""

# The absolute path of the older run directory that this run continues, or empty.
CONTINUE_DIRECTORY::String = ""

# This runner's directory in the run, `runners/<number>`, or empty for a serial run.
RUNNER_DIRECTORY::String = ""

# Whether this runner created the run. The creator also ends it.
IS_CREATOR::Bool = false

"""
    test_prefixes(arguments::Vector{String})::Nothing

Specify the arguments of the run, usually `ARGS`. Each plain argument is a prefix of the tests to run. Only tests whose
[`test_name`](@ref) matches any of these prefixes will be run. If there are no prefixes (the default), all the tests
will be run.

The flags are:

  - `-r <dir>` or `--run <dir>`: create the parallel run directory `<dir>`, or join it if it already exists. Without
    it, the tests run serially, in this process.
  - `-c <dir>` or `--continue <dir>`: when creating the run, continue the older run in `<dir>`. The tests that passed
    in it don't run again. With no prefixes, the run inherits the older run's prefixes. Otherwise, each prefix must lie
    inside one of the older run's prefixes.
  - `-e` or `--expand`: with `--continue`, grow the older run's tests. The run covers the union of the older run's
    prefixes and the given ones, or all the tests if there are none.
  - `--`: ends the flags. Every argument after it is a prefix, even if it starts with `-`.

An unknown flag is an error. The prefixes must be given together, either before the flags or after them. A relative
directory is resolved against the current directory. The absolute run directory is printed first.

A runner that joins an existing run inherits its prefixes and its `--continue` directory. If it gives them too, they
must be the same.
"""
function test_prefixes(arguments::Vector{String})::Nothing
    global RUN_PREFIXES
    global RUN_DIRECTORY
    global CONTINUE_DIRECTORY
    global RUNNER_DIRECTORY
    global IS_CREATOR

    parsed_arguments = parse_args(arguments, arguments_settings())
    prefixes = parsed_arguments["prefixes"]::Vector{String}
    run_directory = parsed_arguments["run"]::Union{String, Nothing}
    continue_directory = parsed_arguments["continue"]::Union{String, Nothing}
    is_expanded = parsed_arguments["expand"]::Bool

    unlock_runner_directory()
    RUN_DIRECTORY = ""
    CONTINUE_DIRECTORY = ""
    RUNNER_DIRECTORY = ""
    IS_CREATOR = false

    if is_expanded && continue_directory === nothing
        error("NestedTests: --expand requires --continue")
    end
    if run_directory === nothing
        if continue_directory !== nothing
            error("NestedTests: --continue requires --run")
        end
    else
        RUN_DIRECTORY = abspath(run_directory)
        println("NestedTests run directory: $(RUN_DIRECTORY)")
        prefixes, CONTINUE_DIRECTORY = create_or_join_run(
            RUN_DIRECTORY,
            continue_directory === nothing ? "" : abspath(continue_directory),
            prefixes,
            is_expanded,
        )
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
            return join_run(run_directory, continue_directory, requested_prefixes)
        end
        rethrow(exception)
    end

    # The parent of the runs ignores itself, so a package's own `.gitignore` never needs to change.
    gitignore_path = joinpath(dirname(run_directory), ".gitignore")
    if !ispath(gitignore_path)
        write(gitignore_path, "*\n")
    end

    mkdir(joinpath(run_directory, "claims"))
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
# first, or if the directory holds anything a run being created doesn't. Then claims a runner directory.
function join_run(
    run_directory::String,
    continue_directory::String,
    requested_prefixes::Union{Vector{String}, Nothing},
)::Tuple{Vector{String}, String}
    global RUNNER_DIRECTORY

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

    if isfile(joinpath(run_directory, "status"))
        error("NestedTests: the run $(run_directory) has ended; use a new run directory")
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

# Copies each leaf that passed in the older run, and that the run's prefixes cover, into the new claims tree, with its
# `.success`. A copied leaf is claimed and finished, and its parents exist with no end marker, so they are partial, and
# the runners enter them for the rest. Nobody claimed the copies, so they don't count as test cases.
function copy_passed_leaves(continue_directory::String, run_prefixes::Vector{String})::Nothing
    prefixes_names = Vector{SubString{String}}[split(prefix, "/") for prefix in run_prefixes]
    older_claims_directory = joinpath(continue_directory, "claims")
    for (directory, _, files) in walkdir(older_claims_directory)
        if ".success" in files
            names = String.(splitpath(relpath(directory, older_claims_directory)))
            if isempty(prefixes_names) || any(matches_prefix(names, prefix_names) for prefix_names in prefixes_names)
                touch(joinpath(mkpath(claim_path(names)), ".success"))
            end
        end
    end
    return nothing
end

# The end markers of a node: a leaf that ran to its end, a non-leaf that ran to its end, and a node that failed.
const END_MARKERS = (".success", ".complete", ".fail")

# The claim directory of a node, given the names on its path.
function claim_path(names::Vector{String})::String
    return joinpath(RUN_DIRECTORY, "claims", names...)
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

# Ends a node, with one of the `END_MARKERS`.
function end_node(names::Vector{String}, end_marker::String)::Nothing
    @assert end_marker in END_MARKERS
    touch(joinpath(claim_path(names), end_marker))
    return nothing
end

# A node in the claims tree: the children claimed so far, in no particular order, and its end marker, or empty.
struct NodeState
    children::Vector{String}
    end_marker::String
    NodeState(children::Vector{String}, end_marker::String) = new(children, end_marker)
end

# Reads a node's children and end marker with one listing. Other names that start with `.` are skipped, such as the
# `.nfs...` files that NFS leaves behind.
function node_state(names::Vector{String})::NodeState
    children = String[]
    end_marker = ""
    for entry in readdir(claim_path(names))
        if !startswith(entry, ".")
            push!(children, entry)
        elseif entry in END_MARKERS
            end_marker = entry
        end
    end
    return NodeState(children, end_marker)
end

# What a runner knows of a node. Its known children come from the claims tree, from the timings, and for the root,
# from the registered tests. A node is claimed once it exists in the claims tree. A node is complete when all its
# children are known: the root from the start, any other node once it ended. A node that ended keeps its children, and
# a finished node (it ended, and so did all its claimed descendants) never changes, so neither is listed again.
mutable struct MirrorNode
    children::Dict{String, MirrorNode}
    is_claimed::Bool
    is_complete::Bool
    is_ended::Bool
    is_finished::Bool
end

MirrorNode() = MirrorNode(Dict{String, MirrorNode}(), false, false, false, false)

# A node that may have free work, and whether it likely does.
struct Candidate
    names::Vector{String}
    is_likely::Bool
    Candidate(names::Vector{String}, is_likely::Bool) = new(names, is_likely)
end

# This runner's mirror of the claims tree, from the root.
MIRROR::MirrorNode = MirrorNode()

# The path of the current pass, from the root. The pass enters only the nodes on it, and claims below its end.
PASS_PATH::Vector{String} = String[]

# For each node the current pass entered, whether its code called a child.
const CALLED_CHILD = Bool[]

# The number of nodes this runner claimed, per top-level test.
const CLAIMED_CASES = Dict{String, Int}()

# The paths of the nodes this runner failed.
const FAILED_PATHS = String[]

# The wall-clock time NestedTests was loaded, to measure how long loading the tests took.
LOADED_TIME::Float64 = 0.0

# For each node the current pass entered, when its current segment started, and how many children it called so far.
const SEGMENT_STARTS_NS = UInt64[]
const CHILD_POSITIONS = Int[]

# The segments this runner measured already. A later measurement of the same segment is hot.
const MEASURED_SEGMENTS = Set{String}()

# The timing lines of the current pass, appended to the runner's file when the pass ends.
const TIMING_LINES = String[]

# What the current pass did: when it started, how long it took to make its first claim (or `NaN`), and which node it
# ended, with which end marker.
PASS_START_TIME::Float64 = 0.0
PASS_START_NS::UInt64 = 0
PASS_REACH_SECONDS::Float64 = NaN
PASS_ENDED_PATH::String = ""
PASS_END_MARKER::String = ""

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

# Formats a wall-clock time, in seconds since the epoch.
function wall_clock(epoch_seconds::Float64 = time())::String
    return @sprintf("%.3f", epoch_seconds)
end

# Records a measured segment of a node: the `before` of a child (with its position among its siblings), the `after` of
# a parent, or the `self` of a leaf.
function record_segment(kind::String, names::Vector{String}, elapsed_ns::UInt64; position::Int = 0)::Nothing
    path = join(names, "/")
    key = "$(kind)\t$(path)"
    temperature = key in MEASURED_SEGMENTS ? "hot" : "cold"
    push!(MEASURED_SEGMENTS, key)
    seconds = @sprintf("%.6f", elapsed_ns / 1e9)
    if kind == "before"
        push!(TIMING_LINES, "before\t$(path)\t$(position)\t$(seconds)\t$(temperature)")
    else
        push!(TIMING_LINES, "$(kind)\t$(path)\t$(seconds)\t$(temperature)")
    end
    return nothing
end

# Appends the timing lines to the runner's file. Each write opens and closes the file, so other runners on other
# machines see the lines.
function write_timing_lines(lines::String...)::Nothing
    append!(TIMING_LINES, lines)
    open(joinpath(RUNNER_DIRECTORY, "timings.tsv"), "a") do io
        for line in TIMING_LINES
            println(io, line)
        end
        return nothing
    end
    empty!(TIMING_LINES)
    return nothing
end

# Marks a node that its parent's code didn't reach, and everything under it, as ended in this runner's mirror. Such a
# node is stale: a copied claim of an older run, for a test the code no longer has. No end marker is written, so each
# runner learns it with one pass.
function mark_stale!(node::MirrorNode)::Nothing
    node.is_ended = true
    node.is_complete = true
    for child in values(node.children)
        mark_stale!(child)
    end
    return nothing
end

# The mirror node of a path, created as needed.
function mirror_node(names::Vector{String})::MirrorNode
    node = MIRROR
    for name in names
        node = get!(MirrorNode, node.children, name)
    end
    return node
end

# The measurements of one segment: the sum and the count of its cold measurements, and of its hot ones.
mutable struct SegmentTimes
    cold_seconds::Float64
    cold_count::Int
    hot_seconds::Float64
    hot_count::Int
end

SegmentTimes() = SegmentTimes(0.0, 0, 0.0, 0)

# The measurements of a set of runners, by the path of each segment, and the position of each child among its siblings.
struct RunTimings
    befores::Dict{String, SegmentTimes}
    afters::Dict{String, SegmentTimes}
    selfs::Dict{String, SegmentTimes}
    positions::Dict{String, Int}
end

function RunTimings()
    return RunTimings(
        Dict{String, SegmentTimes}(),
        Dict{String, SegmentTimes}(),
        Dict{String, SegmentTimes}(),
        Dict{String, Int}(),
    )
end

# The measurements of the older runs. For each path, the newest run that measured it.
PRIOR_TIMINGS::RunTimings = RunTimings()

# The measurements of all the runners of this run, read so far. They replace the prior for their paths.
RUN_TIMINGS::RunTimings = RunTimings()

# How many bytes of each runner's timing file of this run were read so far.
const TIMING_OFFSETS = Dict{String, Int}()

# From the `pass` lines of all the runners of this run: the leaves that passed, and the nodes that failed. A node
# that ended with `.success` never claimed a child, so it's a leaf.
const RUN_PASSED_PATHS = Set{String}()
const RUN_FAILED_PATHS = Set{String}()

# The terminal this runner started with. During its passes, its stdout goes to its log.
TERMINAL::IO = devnull

# How often a runner prints the status line, and its width.
STATUS_INTERVAL_SECONDS::Float64 = 10.0
const STATUS_WIDTH = 79

# Adds one timing line to the measurements. Lines of other kinds are skipped. Returns the path of a `before` line whose
# position wasn't known yet, or `nothing`.
function add_timing_line!(timings::RunTimings, line::AbstractString)::Union{String, Nothing}
    columns = split(line, '\t')
    kind = columns[1]
    new_path = nothing
    if kind == "before" && length(columns) == 5
        path, seconds, temperature = columns[2], columns[4], columns[5]
        if !haskey(timings.positions, path)
            new_path = String(path)
        end
        timings.positions[path] = parse(Int, columns[3])
        segments = timings.befores
    elseif kind in ("after", "self") && length(columns) == 4
        path, seconds, temperature = columns[2], columns[3], columns[4]
        segments = kind == "after" ? timings.afters : timings.selfs
    elseif kind in ("before", "after", "self")
        error("NestedTests: malformed timing line: $(repr(line))")
    else
        return nothing
    end

    segment = get!(SegmentTimes, segments, path)
    if temperature == "cold"
        segment.cold_seconds += parse(Float64, seconds)
        segment.cold_count += 1
    elseif temperature == "hot"
        segment.hot_seconds += parse(Float64, seconds)
        segment.hot_count += 1
    else
        error("NestedTests: malformed timing line: $(repr(line))")
    end
    return new_path
end

# Reads the complete lines of a timing file after an offset. Returns them, and the offset after the last of them. A
# last line with no newline is still being written, so it is left for a later read.
function read_timing_lines(path::String, offset::Int)::Tuple{Vector{String}, Int}
    text = open(path) do io
        seek(io, offset)
        return read(io, String)
    end
    last_newline = findlast('\n', text)
    if last_newline === nothing
        return (String[], offset)
    end
    return (String.(split(text[1:(last_newline - 1)], '\n')), offset + last_newline)
end

# Reads the timing files of the older runs in the run directory's parent: the directories with a `prefixes` file,
# newest first by its `ctime`. For each path, the newest run that measured it wins.
function load_prior_timings!()::Nothing
    global PRIOR_TIMINGS
    PRIOR_TIMINGS = RunTimings()

    parent_directory = dirname(RUN_DIRECTORY)
    older_runs = Tuple{Float64, String}[]
    for name in readdir(parent_directory)
        run_directory = joinpath(parent_directory, name)
        prefixes_path = joinpath(run_directory, "prefixes")
        if run_directory != RUN_DIRECTORY && isfile(prefixes_path)
            push!(older_runs, (stat(prefixes_path).ctime, run_directory))
        end
    end
    sort!(older_runs; rev = true)

    for (_, run_directory) in older_runs
        run_timings = RunTimings()
        runners_directory = joinpath(run_directory, "runners")
        for runner in (isdir(runners_directory) ? readdir(runners_directory) : String[])
            timings_path = joinpath(runners_directory, runner, "timings.tsv")
            if isfile(timings_path)
                for line in read_timing_lines(timings_path, 0)[1]
                    add_timing_line!(run_timings, line)
                end
            end
        end
        add_older_values!(PRIOR_TIMINGS.befores, run_timings.befores)
        add_older_values!(PRIOR_TIMINGS.afters, run_timings.afters)
        add_older_values!(PRIOR_TIMINGS.selfs, run_timings.selfs)
        add_older_values!(PRIOR_TIMINGS.positions, run_timings.positions)
    end
    return nothing
end

# Adds the values of an older run, for the paths no newer run measured.
function add_older_values!(prior::Dict{String, T}, older::Dict{String, T})::Nothing where {T}
    for (path, value) in older
        get!(prior, path, value)
    end
    return nothing
end

# Reads the new lines of the timing files of all the runners of this run, this one included. Returns the paths whose
# position wasn't known before.
function refresh_run_timings!()::Vector{String}
    new_paths = String[]
    runners_directory = joinpath(RUN_DIRECTORY, "runners")
    for runner in readdir(runners_directory)
        timings_path = joinpath(runners_directory, runner, "timings.tsv")
        if isfile(timings_path)
            lines, TIMING_OFFSETS[timings_path] = read_timing_lines(timings_path, get(TIMING_OFFSETS, timings_path, 0))
            for line in lines
                if startswith(line, "exit\t")
                    push!(EXITED_RUNNERS, runner)
                elseif startswith(line, "pass\t")
                    columns = split(line, '\t')
                    if columns[11] == "success"
                        push!(RUN_PASSED_PATHS, columns[10])
                    elseif columns[11] == "fail"
                        push!(RUN_FAILED_PATHS, columns[10])
                    end
                end
                new_path = add_timing_line!(RUN_TIMINGS, line)
                if new_path !== nothing
                    push!(new_paths, new_path)
                end
            end
        end
    end
    return new_paths
end

# The runners of this run whose `exit` line was read. A runner releases its lock only after writing it.
const EXITED_RUNNERS = Set{String}()

# Returns the name of another runner of this run that died, or `nothing`. A runner that wrote its `exit` line, then
# released its lock, isn't dead. So a free lock counts only after rereading the timings shows no `exit` line.
function find_dead_runner()::Union{String, Nothing}
    runners_directory = joinpath(RUN_DIRECTORY, "runners")
    for runner in readdir(runners_directory)
        runner_directory = joinpath(runners_directory, runner)
        if runner_directory != RUNNER_DIRECTORY && !(runner in EXITED_RUNNERS) && is_runner_dead(runner_directory)
            learn_children!(refresh_run_timings!())
            if !(runner in EXITED_RUNNERS)
                return runner
            end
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

# Prints a line on the terminal, over the status line.
function print_terminal_line(text::String)::Nothing
    println(TERMINAL, "\r", rpad(text, STATUS_WIDTH))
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
        printed_paths = isfile(progress_path) ? Set(readlines(progress_path)) : Set{String}()
        new_failed_paths = sort!(String[path for path in RUN_FAILED_PATHS if !(path in printed_paths)])
        open(progress_path, "a") do io
            for path in new_failed_paths
                print_terminal_line("Failed: $(path)")
                println(io, path)
            end
            return nothing
        end
        touch(progress_path)
        print(TERMINAL, "\r", rpad(status_text(), STATUS_WIDTH))
        flush(TERMINAL)
    finally
        rm(lock_path)
    end
    return nothing
end

# The status line: the leaves that passed, the nodes that failed, and the runners still running. With a prior, also
# the leaves it estimates (those with a `self`), and the expected time left: the prior's time for the estimated leaves
# that haven't ended, divided by the running runners.
function status_text()::String
    estimated_paths = String[path for path in keys(PRIOR_TIMINGS.selfs) if matches_prefixes(String.(split(path, "/")))]
    running = count(runner -> !(runner in EXITED_RUNNERS), readdir(joinpath(RUN_DIRECTORY, "runners")))
    elapsed_seconds = time() - stat(joinpath(RUN_DIRECTORY, "prefixes")).ctime

    parts = ["$(length(RUN_PASSED_PATHS)) passed", "$(length(RUN_FAILED_PATHS)) failed", "$(running) running"]
    if !isempty(estimated_paths)
        push!(parts, "of ~$(length(estimated_paths)) estimated")
    end
    push!(parts, "$(duration_text(elapsed_seconds)) elapsed")
    if !isempty(estimated_paths)
        remaining_seconds = sum(
            node_seconds(path) for
            path in estimated_paths if !(path in RUN_PASSED_PATHS) && !(path in RUN_FAILED_PATHS);
            init = 0.0,
        )
        push!(parts, "ETA $(duration_text(remaining_seconds / max(running, 1)))")
    end
    return join(parts, ", ")
end

# The time a node takes once: its `before`, and its `self` if it's a leaf, or its `after` if it's a parent.
function node_seconds(path::String)::Float64
    seconds = 0.0
    for kind in (:befores, :selfs, :afters)
        segment = segment_times(kind, path)
        if segment !== nothing
            seconds += mean_seconds(segment)
        end
    end
    return seconds
end

# A duration in whole seconds under a minute, otherwise in whole minutes.
function duration_text(seconds::Float64)::String
    return seconds < 60 ? "$(round(Int, seconds))s" : "$(round(Int, seconds / 60))m"
end

# Updates the mirror of a node and of its unfinished claimed descendants, and collects the candidates. Lists only the
# claimed nodes that haven't ended. A candidate is a claimed node that hasn't ended, and either is complete with an
# unclaimed child (it surely has free work), or is partial: it has a claimed child. A partial node likely has free work
# when the timings name an unclaimed child of it. A complete node with no unclaimed child has ended. A complete node
# takes no new children from the listing, so a copied claim of a test the run doesn't register is ignored.
function refresh_mirror!(node::MirrorNode, names::Vector{String}, candidates::Vector{Candidate})::Nothing
    if !node.is_ended
        state = node_state(names)
        for child_name in state.children
            child = get(node.children, child_name, nothing)
            if child !== nothing
                child.is_claimed = true
            elseif !node.is_complete
                node.children[child_name] = MirrorNode(Dict{String, MirrorNode}(), true, false, false, false)
            end
        end
        if !isempty(state.end_marker)
            node.is_ended = true
            node.is_complete = true
        end
    end

    if !node.is_ended
        has_unclaimed_child = any(
            !child.is_claimed && matches_prefixes(vcat(names, [child_name])) for (child_name, child) in node.children
        )
        if node.is_complete
            if has_unclaimed_child
                push!(candidates, Candidate(names, true))
            else
                node.is_ended = true
            end
        elseif any(child.is_claimed for child in values(node.children))
            push!(candidates, Candidate(names, has_unclaimed_child))
        end
    end

    is_finished = node.is_ended
    for child_name in sort!(collect(keys(node.children)))
        child = node.children[child_name]
        if child.is_claimed && !child.is_finished
            refresh_mirror!(child, vcat(names, [child_name]), candidates)
            is_finished = is_finished && child.is_finished
        end
    end
    node.is_finished = is_finished
    return nothing
end

# Adds the children that timings name to the mirror, unclaimed. A complete node gets no new children, so a test the
# prior knows, but the run doesn't register, is never expected.
function learn_children!(paths::AbstractVector{String})::Nothing
    for path in paths
        node = MIRROR
        for name in split(path, "/")
            child = get(node.children, name, nothing)
            if child === nothing
                if node.is_complete
                    break
                end
                child = node.children[name] = MirrorNode()
            end
            node = child
        end
    end
    return nothing
end

# The position of a node among its siblings: for a top-level test, its registration order, otherwise from the timings,
# this run's first. Returns `nothing` if it's unknown.
function child_position(names::Vector{String})::Union{Int, Nothing}
    if length(names) == 1
        return findfirst(registered -> registered.first == names[1], REGISTERED_TESTS)
    end
    path = join(names, "/")
    return get(RUN_TIMINGS.positions, path, get(PRIOR_TIMINGS.positions, path, nothing))
end

# The measurements of a segment, this run's first, then the prior's.
function segment_times(kind::Symbol, path::String)::Union{SegmentTimes, Nothing}
    run_segments = getfield(RUN_TIMINGS, kind)::Dict{String, SegmentTimes}
    prior_segments = getfield(PRIOR_TIMINGS, kind)::Dict{String, SegmentTimes}
    return get(run_segments, path, get(prior_segments, path, nothing))
end

# The mean of all the measurements of a segment, cold and hot.
function mean_seconds(segment::SegmentTimes)::Float64
    return (segment.cold_seconds + segment.hot_seconds) / (segment.cold_count + segment.hot_count)
end

# The average gap: the mean `before` of the children from the second onward. Of a node's own children if it has any,
# this run's first, then the prior's. Otherwise of every node in this run and the prior. Otherwise 0.
function guessed_before_seconds(parent_names::Vector{String})::Float64
    for timings in (RUN_TIMINGS, PRIOR_TIMINGS)
        gaps = Float64[]
        for child_name in keys(mirror_node(parent_names).children)
            path = join(vcat(parent_names, [child_name]), "/")
            segment = get(timings.befores, path, nothing)
            if segment !== nothing && get(timings.positions, path, 1) >= 2
                push!(gaps, mean_seconds(segment))
            end
        end
        if !isempty(gaps)
            return sum(gaps) / length(gaps)
        end
    end
    gaps = Float64[]
    for timings in (RUN_TIMINGS, PRIOR_TIMINGS)
        for (path, segment) in timings.befores
            if get(timings.positions, path, 1) >= 2
                push!(gaps, mean_seconds(segment))
            end
        end
    end
    return isempty(gaps) ? 0.0 : sum(gaps) / length(gaps)
end

# The expected `before` of a child: the hot mean if this runner measured it, the cold mean otherwise, or a guess.
function before_seconds(names::Vector{String})::Float64
    path = join(names, "/")
    segment = segment_times(:befores, path)
    if segment === nothing
        return guessed_before_seconds(names[1:(end - 1)])
    end
    if segment.cold_count == 0 || ("before\t$(path)" in MEASURED_SEGMENTS && segment.hot_count > 0)
        return segment.hot_seconds / segment.hot_count
    end
    return segment.cold_seconds / segment.cold_count
end

# The cost of reaching a child from its parent: the `before` of every sibling up to and including it. If its position
# is unknown, only its own `before`.
function reach_seconds(names::Vector{String})::Float64
    position = child_position(names)
    if position === nothing
        return before_seconds(names)
    end
    parent_names = names[1:(end - 1)]
    seconds = 0.0
    for sibling_name in keys(mirror_node(parent_names).children)
        sibling_names = vcat(parent_names, [sibling_name])
        sibling_position = child_position(sibling_names)
        if sibling_position !== nothing && sibling_position <= position
            seconds += before_seconds(sibling_names)
        end
    end
    return seconds
end

# The predicted cost and the subtracted `self` of a candidate. The cost is the reach cost of each node on its path, and
# of its next free child: the unclaimed child of the lowest known position. An unlikely candidate has no known next
# child, so the pass reaches past all its known children, and then one guessed gap more. The subtracted `self` is the
# next free child's, if the timings know it's a leaf.
function candidate_seconds(candidate::Candidate)::Tuple{Float64, Float64}
    cost = sum(reach_seconds(candidate.names[1:depth]) for depth in 1:length(candidate.names); init = 0.0)

    next_child_names = nothing
    next_position = typemax(Int)
    for (child_name, child) in mirror_node(candidate.names).children
        child_names = vcat(candidate.names, [child_name])
        position = child_position(child_names)
        if !child.is_claimed && matches_prefixes(child_names) && position !== nothing && position < next_position
            next_child_names = child_names
            next_position = position
        end
    end

    if next_child_names === nothing
        for child_name in keys(mirror_node(candidate.names).children)
            cost += before_seconds(vcat(candidate.names, [child_name]))
        end
        return (cost + guessed_before_seconds(candidate.names), 0.0)
    end

    cost += reach_seconds(next_child_names)
    leaf_segment = segment_times(:selfs, join(next_child_names, "/"))
    return (cost, leaf_segment === nothing ? 0.0 : mean_seconds(leaf_segment))
end

# Picks the likely candidate with the lowest score: its cost minus its subtracted `self`. If no candidate is likely,
# picks the unlikely one with the lowest cost. Ties go to the first candidate, in pre-order with the children in name
# order. Returns the candidate, its cost and its subtracted `self`.
function choose_candidate(candidates::Vector{Candidate})::Tuple{Candidate, Float64, Float64}
    best = nothing
    for is_likely in (true, false)
        for candidate in candidates
            if candidate.is_likely == is_likely
                cost, subtracted_seconds = candidate_seconds(candidate)
                score = cost - subtracted_seconds
                if best === nothing || score < best[1]
                    best = (score, candidate, cost, subtracted_seconds)
                end
            end
        end
        if best !== nothing
            return (best[2], best[3], best[4])
        end
    end
    return error("NestedTests: no candidate to choose from")  # untested
end

# Resets what a runner knows and counts, for a new run.
function reset_runner_state!()::Nothing
    global MIRROR
    global RUN_TIMINGS
    global TERMINAL
    MIRROR = MirrorNode()
    RUN_TIMINGS = RunTimings()
    empty!(TIMING_OFFSETS)
    empty!(CLAIMED_CASES)
    empty!(FAILED_PATHS)
    empty!(MEASURED_SEGMENTS)
    empty!(TIMING_LINES)
    empty!(EXITED_RUNNERS)
    empty!(RUN_PASSED_PATHS)
    empty!(RUN_FAILED_PATHS)
    TERMINAL = stdout
    return nothing
end

# Runs this runner's passes, with its test output going to its log, and prints its own line. The creator then also
# ends the run.
function run_parallel_tests()::Nothing
    reset_runner_state!()
    start_time_ns = time_ns()

    write_timing_lines("start\t$(wall_clock())\t$(@sprintf("%.3f", time() - LOADED_TIME))")
    MIRROR.is_claimed = true
    MIRROR.is_complete = true
    for (name, _) in REGISTERED_TESTS
        if matches_prefixes([name])
            MIRROR.children[name] = MirrorNode()
        end
    end

    load_prior_timings!()
    learn_children!(collect(keys(PRIOR_TIMINGS.positions)))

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
        write_timing_lines("exit\t$(wall_clock())\t$(status)")
        if !IS_CREATOR || status == "error"
            unlock_runner_directory()
        end
        if IS_CREATOR && status == "error"
            write(joinpath(RUN_DIRECTORY, "status"), "failed\n")
        end
    end

    cases = sum(values(CLAIMED_CASES); init = 0)
    print_terminal_line(
        "NestedTests runner $(runner_name): $(cases) claimed test cases, $(length(FAILED_PATHS)) failed; " *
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

# Runs passes until the root is finished, or the run is aborted. Sleeps while no node has free work. Returns the
# runner's status: passed, failed or aborted.
function run_passes()::String
    abort_path = joinpath(RUN_DIRECTORY, "abort")
    while !isfile(abort_path)
        learn_children!(refresh_run_timings!())
        print_status_if_due()
        candidates = Candidate[]
        refresh_mirror!(MIRROR, String[], candidates)
        if MIRROR.is_finished
            break
        end
        if isempty(candidates)
            dead_runner = find_dead_runner()
            if dead_runner !== nothing
                abort_run("the runner $(dead_runner) died")
                break
            end
            sleep_start_time = time()
            sleep(0.5)
            write_timing_lines("sleep\t$(wall_clock(sleep_start_time))\t$(wall_clock())")
        else
            failures_count = length(FAILED_PATHS)
            run_pass(choose_candidate(candidates)...)
            if ABORT_ON_FIRST_FAILURE && length(FAILED_PATHS) > failures_count
                abort_run("the test $(FAILED_PATHS[end]) failed")
            end
        end
    end
    return isfile(abort_path) ? "aborted" : isempty(FAILED_PATHS) ? "passed" : "failed"
end

# Writes this runner's results: its status, the cases it claimed per top-level test, and the paths it failed.
function write_results(status::String)::Nothing
    open(joinpath(RUNNER_DIRECTORY, "results"), "w") do io
        println(io, "status\t$(status)")
        for (top_name, cases) in CLAIMED_CASES
            println(io, "cases\t$(top_name)\t$(cases)")
        end
        for path in FAILED_PATHS
            println(io, "fail\t$(path)")
        end
        return nothing
    end
    return nothing
end

# Ends the run, in the creator. Waits until every other runner has exited or died. Then prints one line per top-level
# test, and the logs of the runners that didn't pass, writes the run's status, and throws if the run failed.
function finish_run(start_time_ns::UInt64)::Nothing
    runners_directory = joinpath(RUN_DIRECTORY, "runners")
    abort_path = joinpath(RUN_DIRECTORY, "abort")
    dead_runners = String[]
    while true
        refresh_run_timings!()
        print_status_if_due()
        is_waiting = false
        for runner in readdir(runners_directory)
            runner_directory = joinpath(runners_directory, runner)
            if runner_directory == RUNNER_DIRECTORY || runner in EXITED_RUNNERS || runner in dead_runners
                continue
            end
            if is_runner_dead(runner_directory)
                refresh_run_timings!()
                if !(runner in EXITED_RUNNERS)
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

    cases_per_top = Dict{String, Int}()
    failed_paths = Set{String}()
    failed_runners = copy(dead_runners)
    for runner in readdir(runners_directory)
        results_path = joinpath(runners_directory, runner, "results")
        if !isfile(results_path)
            continue
        end
        for line in readlines(results_path)
            columns = split(line, '\t')
            if columns[1] == "status" && columns[2] != "passed"
                push!(failed_runners, runner)
            elseif columns[1] == "cases"
                cases_per_top[columns[2]] = get(cases_per_top, columns[2], 0) + parse(Int, columns[3])
            elseif columns[1] == "fail"
                push!(failed_paths, columns[2])
            end
        end
    end

    print(TERMINAL, "\r", " "^STATUS_WIDTH, "\r")
    failed_lines = String[]
    for (top_name, _) in REGISTERED_TESTS
        if matches_prefixes([top_name])
            cases = get(cases_per_top, top_name, 0)
            failures = count(path -> path == top_name || startswith(path, top_name * "/"), failed_paths)
            if failures == 0
                printstyled("$(top_name)/... : all $(cases) test cases passed\n"; color = :green)
            else
                push!(failed_lines, "$(top_name)/... : $(failures) failed out of $(cases) test cases")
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

    for line in report_lines(sum(values(cases_per_top); init = 0), time())
        println(line)
    end

    if isfile(abort_path)
        push!(failed_lines, "The run was aborted: $(readchomp(abort_path))")
    end
    if !isempty(failed_runners)
        push!(failed_lines, "The runners that didn't pass: $(join(failed_runners, " "))")
    end
    is_passed = isempty(failed_lines) && isempty(failed_runners)
    rm(joinpath(RUN_DIRECTORY, "progress"); force = true)
    write(joinpath(RUN_DIRECTORY, "status"), is_passed ? "passed\n" : "failed\n")
    if !is_passed
        throw(Test.FallbackTestSetException(join(failed_lines, "\n")))
    end
    rm(joinpath(RUN_DIRECTORY, "claims"); recursive = true)
    prune_older_runs()

    elapsed_time_s = (time_ns() - start_time_ns) / 1e9
    printstyled(
        "NestedTests run: all $(sum(values(cases_per_top); init = 0)) test cases passed " *
        "in $(@sprintf("%.2f", elapsed_time_s)) seconds\n";
        color = :green,
    )
    return nothing
end

# A pass, as read back from a timing file, with the setup and test segments its runner wrote just before its line.
struct ReportPass
    start_time::Float64
    end_time::Float64
    is_claim::Bool
    predicted_seconds::Float64
    reach_seconds::Float64
    ended_path::String
    end_marker::String
    segments::Vector{Tuple{String, String, Float64, Bool}}
    function ReportPass(
        start_time::Float64,
        end_time::Float64,
        is_claim::Bool,
        predicted_seconds::Float64,
        reach_seconds::Float64,
        ended_path::String,
        end_marker::String,
        segments::Vector{Tuple{String, String, Float64, Bool}},
    )
        return new(start_time, end_time, is_claim, predicted_seconds, reach_seconds, ended_path, end_marker, segments)
    end
end

# A duration for the report: tenths of a second under a minute, otherwise minutes and seconds.
function report_duration(seconds::Float64)::String
    if round(seconds; digits = 1) < 60
        return @sprintf("%.1fs", seconds)
    end
    minutes, rest_seconds = divrem(round(Int, seconds), 60)
    return "$(minutes)m$(lpad(rest_seconds, 2, '0'))s"
end

# The lines of the final report, from all the runners' timing files. All the times but the wall time are summed over
# the runners' wall clocks. Work is what a serial run would also spend: the setup (`before` and `after` segments) and
# the tests (`self` segments) of the passes that claimed a node, and of each parent's first end-proof pass. Waste is
# what parallel adds: the setup of the other passes (a second end-proof pass of a parent, or a pass that ended
# nothing), the overhead (pass time no segment covers), and the sleeps. Warmup is the part of a cold setup segment
# above that segment's hot mean. Only setup has it, since a leaf runs once. The estimated serial time is the work, with
# each setup segment's warmup counted once rather than once per runner that ran it. The wall time starts at the first
# runner's `start` line, after loading the tests, as the serial estimate does.
function report_lines(cases::Int, end_time::Float64)::Vector{String}
    runners_directory = joinpath(RUN_DIRECTORY, "runners")
    passes = ReportPass[]
    last_pass_end_times = Float64[]
    start_times = Float64[]
    sleep_seconds = 0.0
    for runner in readdir(runners_directory)
        timings_path = joinpath(runners_directory, runner, "timings.tsv")
        if !isfile(timings_path)
            continue
        end
        segments = Tuple{String, String, Float64, Bool}[]
        last_pass_end_time = nothing
        for line in read_timing_lines(timings_path, 0)[1]
            columns = split(line, '\t')
            kind = columns[1]
            if kind == "before"
                push!(segments, ("before", String(columns[2]), parse(Float64, columns[4]), columns[5] == "cold"))
            elseif kind in ("after", "self")
                push!(segments, (String(kind), String(columns[2]), parse(Float64, columns[3]), columns[4] == "cold"))
            elseif kind == "sleep"
                sleep_seconds += parse(Float64, columns[3]) - parse(Float64, columns[2])
            elseif kind == "start"
                push!(start_times, parse(Float64, columns[2]))
            elseif kind == "pass"
                pass = ReportPass(
                    parse(Float64, columns[2]),
                    parse(Float64, columns[3]),
                    columns[4] == "claim",
                    parse(Float64, columns[7]),
                    isempty(columns[9]) ? 0.0 : parse(Float64, columns[9]),
                    String(columns[10]),
                    String(columns[11]),
                    segments,
                )
                push!(passes, pass)
                segments = Tuple{String, String, Float64, Bool}[]
                last_pass_end_time = pass.end_time
            end
        end
        if last_pass_end_time !== nothing
            push!(last_pass_end_times, last_pass_end_time)
        end
    end
    runners = length(readdir(runners_directory))

    # The hot mean of each setup segment, over all the runners.
    hot_sums = Dict{Tuple{String, String}, Tuple{Float64, Int}}()
    for pass in passes
        for (kind, path, seconds, is_cold) in pass.segments
            if kind != "self" && !is_cold
                hot_seconds, hot_count = get(hot_sums, (kind, path), (0.0, 0))
                hot_sums[(kind, path)] = (hot_seconds + seconds, hot_count + 1)
            end
        end
    end
    warmup_seconds(kind::String, path::String, seconds::Float64, is_cold::Bool)::Float64 =
        if kind == "self" || !is_cold || !haskey(hot_sums, (kind, path))
            0.0
        else
            hot_seconds, hot_count = hot_sums[(kind, path)]
            max(seconds - hot_seconds / hot_count, 0.0)
        end

    # A parent's first end-proof pass is work. A second one, or a pass that ended nothing, is waste.
    is_waste = falses(length(passes))
    proven_paths = Set{String}()
    for index in sortperm(Float64[pass.end_time for pass in passes])
        pass = passes[index]
        if isempty(pass.end_marker)
            is_waste[index] = true
        elseif !pass.is_claim
            is_waste[index] = pass.ended_path in proven_paths
            push!(proven_paths, pass.ended_path)
        end
    end

    work_warmup = work_hot = tests = waste_warmup = waste_hot = overhead = 0.0
    warmups_per_segment = Dict{Tuple{String, String}, Vector{Float64}}()
    for (pass, is_waste_pass) in zip(passes, is_waste)
        covered_seconds = 0.0
        for (kind, path, seconds, is_cold) in pass.segments
            covered_seconds += seconds
            if kind == "self"
                tests += seconds
                continue
            end
            warmup = warmup_seconds(kind, path, seconds, is_cold)
            if is_cold && haskey(hot_sums, (kind, path))
                push!(get!(Vector{Float64}, warmups_per_segment, (kind, path)), warmup)
            end
            if is_waste_pass
                waste_warmup += warmup
                waste_hot += seconds - warmup
            else
                work_warmup += warmup
                work_hot += seconds - warmup
            end
        end
        overhead += max(pass.end_time - pass.start_time - covered_seconds, 0.0)
    end

    work = work_warmup + work_hot + tests
    waste = waste_warmup + waste_hot + overhead + sleep_seconds
    once_warmup = sum((sum(warmups) / length(warmups) for warmups in values(warmups_per_segment)); init = 0.0)
    serial_seconds = work_hot + tests + once_warmup

    sort!(last_pass_end_times)
    tail_seconds = length(last_pass_end_times) < 2 ? 0.0 : last_pass_end_times[end] - last_pass_end_times[end - 1]
    last_path = isempty(passes) ? "" : passes[argmax(Float64[pass.end_time for pass in passes])].ended_path

    ratios = sort!(
        Float64[
            pass.reach_seconds / pass.predicted_seconds for
            pass in passes if pass.is_claim && pass.predicted_seconds > 0
        ],
    )
    ratio_text = if isempty(ratios)
        "no predictions"
    else
        middle = (length(ratios) + 1) / 2
        median = (ratios[floor(Int, middle)] + ratios[ceil(Int, middle)]) / 2
        "median $(@sprintf("%.2f", median)) over $(length(ratios)) passes"
    end

    wall_seconds = end_time - minimum(start_times; init = end_time)
    speedup = wall_seconds > 0 ? serial_seconds / wall_seconds : 0.0
    return [
        "NestedTests report: $(runners) runners, $(cases) cases, $(report_duration(wall_seconds)) wall",
        "  summed over the runners' wall clocks:",
        "  work $(report_duration(work)): setup $(report_duration(work_warmup + work_hot)) " *
        "(warmup $(report_duration(work_warmup)), hot $(report_duration(work_hot))), tests $(report_duration(tests))",
        "  waste $(report_duration(waste)): setup $(report_duration(waste_warmup + waste_hot)) " *
        "(warmup $(report_duration(waste_warmup)), hot $(report_duration(waste_hot))), " *
        "overhead $(report_duration(overhead)), sleeps $(report_duration(sleep_seconds))",
        "  tail: $(report_duration(tail_seconds)), last $(last_path)",
        "  setup actual/predicted: $(ratio_text)",
        "  speedup $(@sprintf("%.1f", speedup))x over an estimated serial $(report_duration(serial_seconds)) " *
        "($(round(Int, 100 * speedup / runners))% of the ideal $(runners)x)",
    ]
end

# Deletes the older runs beside this one that this run's prefixes cover. A run is older by the `ctime` of its
# `prefixes`. A run still going, with no `status` and a live runner, is kept. A continued run deletes nothing, since its
# timings hold only the tests it ran.
function prune_older_runs()::Nothing
    if !isempty(CONTINUE_DIRECTORY)
        return nothing
    end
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
        rm(run_directory; recursive = true)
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

# Runs one pass along the path of a candidate, with its predicted cost and subtracted `self`. The root's code calls the
# registered top-level tests in order.
function run_pass(candidate::Candidate, cost::Float64, subtracted_seconds::Float64)::Nothing
    path = candidate.names
    global PASS_PATH
    global DEPTH
    global FULL_NAME
    global PASS_START_TIME
    global PASS_START_NS
    global PASS_REACH_SECONDS
    global PASS_ENDED_PATH
    global PASS_END_MARKER

    PASS_PATH = path
    DEPTH = 1
    copy!(Random.default_rng(), SAVED_RNG)  # NOFLOSS
    PASS_START_TIME = time()
    PASS_START_NS = time_ns()
    PASS_REACH_SECONDS = NaN
    PASS_ENDED_PATH = ""
    PASS_END_MARKER = ""
    push!(SIBLINGS_NAMES, Set{String}())
    push!(CALLED_CHILD, false)
    push!(SEGMENT_STARTS_NS, time_ns())
    push!(CHILD_POSITIONS, 0)
    try
        for (name, code) in REGISTERED_TESTS
            parallel_nested_test(code, name)
        end
        if !isempty(path)
            mark_stale!(mirror_node(path[1:1]))  # untested
        else
            record_segment("after", String[], time_ns() - SEGMENT_STARTS_NS[end])
            end_node(String[], ".complete")
            MIRROR.is_ended = true
            PASS_END_MARKER = ".complete"
        end
    catch exception
        if !(exception isa DoneNestedTestException)
            rethrow(exception)
        end
    finally
        empty!(TEST_NAMES)
        empty!(SIBLINGS_NAMES)
        empty!(CALLED_CHILD)
        empty!(SEGMENT_STARTS_NS)
        empty!(CHILD_POSITIONS)
        FULL_NAME = ""  # NOLINT
        DEPTH = 0  # NOLINT
        write_timing_lines(
            join(
                [
                    "pass",
                    wall_clock(PASS_START_TIME),
                    wall_clock(),
                    isnan(PASS_REACH_SECONDS) ? "fruitless" : "claim",
                    join(path, "/"),
                    candidate.is_likely ? "likely" : "unlikely",
                    @sprintf("%.6f", cost),
                    @sprintf("%.6f", subtracted_seconds),
                    isnan(PASS_REACH_SECONDS) ? "" : @sprintf("%.6f", PASS_REACH_SECONDS),
                    PASS_ENDED_PATH,
                    String(lstrip(PASS_END_MARKER, '.')),
                ],
                "\t",
            ),
        )
    end
    return nothing
end

# A node in a parallel pass. On the path, it enters only the node named there. Below the end of the path, it claims
# the first node it can. A node whose code returns, or fails, ends, and so does the pass.
function parallel_nested_test(@nospecialize(code::Function), name::AbstractString)::Nothing
    global FULL_NAME
    global DEPTH
    global PASS_ENDED_PATH
    global PASS_END_MARKER

    check_test_name(name, TEST_NAMES)
    if name in SIBLINGS_NAMES[DEPTH]
        error("NestedTests: two sibling tests have the same name: $(join(vcat(TEST_NAMES, [name]), "/"))")
    end
    push!(SIBLINGS_NAMES[DEPTH], String(name))
    CALLED_CHILD[end] = true

    names = vcat(TEST_NAMES, [String(name)])
    CHILD_POSITIONS[end] += 1
    record_segment("before", names, time_ns() - SEGMENT_STARTS_NS[end]; position = CHILD_POSITIONS[end])
    if !enter_parallel_node(names)
        SEGMENT_STARTS_NS[end] = time_ns()
        return nothing
    end

    push!(TEST_NAMES, name)
    FULL_NAME = join(TEST_NAMES, "/")
    DEPTH += 1
    push!(SIBLINGS_NAMES, Set{String}())
    push!(CALLED_CHILD, false)
    push!(SEGMENT_STARTS_NS, time_ns())
    push!(CHILD_POSITIONS, 0)

    end_marker = ""
    stale_names = nothing
    try
        code()
        if length(names) < length(PASS_PATH)
            stale_names = PASS_PATH[1:(length(names) + 1)]
        else
            record_segment(CALLED_CHILD[end] ? "after" : "self", names, time_ns() - SEGMENT_STARTS_NS[end])
            end_marker = CALLED_CHILD[end] ? ".complete" : ".success"
        end
    catch exception
        if !(exception isa Test.FallbackTestSetException)
            rethrow(exception)
        end
        end_marker = ".fail"
        push!(FAILED_PATHS, join(names, "/"))
    finally
        pop!(TEST_NAMES)
        FULL_NAME = join(TEST_NAMES, "/")  # NOLINT
        DEPTH -= 1
        pop!(SIBLINGS_NAMES)
        pop!(CALLED_CHILD)
        pop!(SEGMENT_STARTS_NS)
        pop!(CHILD_POSITIONS)
    end

    if stale_names !== nothing
        mark_stale!(mirror_node(stale_names))
        return throw(DoneNestedTestException(false))
    end

    end_node(names, end_marker)
    ended_node = mirror_node(names)
    ended_node.is_ended = true
    ended_node.is_complete = true
    PASS_ENDED_PATH = join(names, "/")
    PASS_END_MARKER = end_marker
    return throw(DoneNestedTestException(true))
end

# Whether a parallel pass enters a node. On the path, it enters only the node named there. Below the end of the path,
# it skips the nodes filtered out by the prefixes and the nodes it knows exist, and tries to claim the rest.
function enter_parallel_node(names::Vector{String})::Bool
    global PASS_REACH_SECONDS

    depth = length(names)
    if depth <= length(PASS_PATH)
        return names[depth] == PASS_PATH[depth]
    end

    child = mirror_node(names)
    if !matches_prefixes(names) || child.is_claimed
        return false
    end
    is_claimed = claim_node(names)
    child.is_claimed = true
    if !is_claimed
        return false
    end

    CLAIMED_CASES[names[1]] = get(CLAIMED_CASES, names[1], 0) + 1
    if isnan(PASS_REACH_SECONDS)
        PASS_REACH_SECONDS = (time_ns() - PASS_START_NS) / 1e9
    end
    @info "Test $(join(names, "/"))..."
    return true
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
function nested_test(@nospecialize(code::Function), name::AbstractString)::Nothing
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
directory, and it prints one line with its counts. It returns once every test in the run has ended, in any runner. The
runner that created the run then waits for the others, prints one line per top-level test and the logs of the runners
that didn't pass, and fails if the run did.
"""
function run_nested_tests()::Nothing
    global SAVED_RNG
    SAVED_RNG = copy(Random.default_rng())  # NOFLOSS

    if !isempty(RUN_DIRECTORY)
        try
            run_parallel_tests()
        finally
            empty!(REGISTERED_TESTS)
        end
        return nothing
    end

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
    global LOADED_TIME
    LOADED_TIME = time()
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

function top_nested_test(@nospecialize(code::Function), name::AbstractString)::Nothing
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

function deep_nested_test(@nospecialize(code::Function), name::AbstractString)::Nothing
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
