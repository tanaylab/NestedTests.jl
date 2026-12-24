# The paths of the copies of a package: its live tree, and the worktrees in its gate directories
# (`<live tree>.gates/<tag>/<package>`). The path of every copy starts with the path of the live tree. A compiled file
# serves every copy with the same files, but its methods name their files by the path of the copy that compiled it.

const LIVE_PACKAGE_DIRECTORY = Ref{Union{String, Nothing}}(nothing)

# The physical path of the live tree of the package in the current directory: the main checkout of its repository.
function live_package_directory()::String
    if LIVE_PACKAGE_DIRECTORY[] === nothing
        LIVE_PACKAGE_DIRECTORY[] = realpath(dirname(readchomp(`git rev-parse --path-format=absolute --git-common-dir`)))
    end
    return LIVE_PACKAGE_DIRECTORY[]
end

# The path within the package of the `file` of one of its copies (e.g. `src/Foo.jl`), or `nothing` if the `file` is in
# no copy of the package whose live tree is the `live_directory`.
function path_in_package(file::AbstractString, live_directory::AbstractString)::Union{String, Nothing}
    package_name = basename(live_directory)
    copy_match = match(Regex("^\\Q$(live_directory)\\E(?:\\.gates/[^/]+/\\Q$(package_name)\\E)?/(.+)\$"), file)
    return copy_match === nothing ? nothing : String(copy_match[1])
end

# The physical path of the file of the package in the current directory which has the same path within the package as
# the `file` of one of its copies, or `""` if the `file` is in no copy of it. A removed gate directory is a link to the
# directory of the packages, so the physical path of a `file` there is in the live tree.
function own_file_of(file::AbstractString)::String
    path = path_in_package(isfile(file) ? realpath(file) : file, live_package_directory())
    return path !== nothing && isfile(path) ? realpath(path) : ""
end
