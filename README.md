# NestedTests v0.5.0-dev - run tests in nested environments.

See the [v0.5.0-dev documentation](https://tanaylab.github.io/NestedTests.jl/v0.5.0-dev) for details.

## Motivation

When creating a test suite, it is often the case that many tests share the same setup (and teardown) code. In
particular, it is often the case that the tests form a tree, where some setup is common to many tests, and additional
setup is common to a subset of the tests, and so on until reaching the leaf test cases of this tree.

This package is built around this concept. It runs all the leaf test cases, and for each one, it runs all the setup code
needed for it, from scratch. That is, all the tests cases are isolated from each other and can freely modify the
prepared test data.

The main function of this package is [`nested_test`](@ref), which introduces a new sub-test to run. In addition, you can
always get the full path name of the current test environment using [`test_name`](@ref). For example, consider the
following:

```julia
nested_test("top") do
    db = create_temporary_database()
    @assert test_name() == "top"
    @test is_valid_database(db)

    nested_test("simple operations") do
        @assert test_name() == "top/simple operations"
        fill_simple_operations_data(db)
        @test simple_operations_work(db)
    end

    nested_test("complex operations") do
        @assert test_name() == "top/complex operations"
        fill_complex_operations_data(db)
        @test complex_operations_work(db)
    end
end

run_nested_tests()
```

A top-level `nested_test` only registers its test. The call to [`run_nested_tests`](@ref) at the end of
`test/runtests.jl` runs all of them. If it's missing, the process fails, and says to add it.

The framework will run both the simple operations tests and the complex operations tests. Nested test cases have full
access to the variables introduced in their parent, following Julia's nested variable scopes; this allows both leaf test
cases to access the `db` variable from the top level test case. However, the framework will re-run things so that each
of the leaf tests will get a fresh database, isolating the leaf tests from each other. If a parent test case fails for
any reason (including failed `@test` assertions), then its child tests are skipped.

If you call `abort_on_first_failure(true)`, then the first failed test will abort execution. Otherwise, a failed test
doesn't stop the others, and the error at the end lists every failed top-level test.

You can also restrict the set of test cases that will be executed by specifying a list of prefixes, e.g.
`test_prefixes(["top"])` will restrict the executed tests to only cases nested under `top`. The usual way is to start
`test/runtests.jl` with `test_prefixes(ARGS)`, so the arguments of the test run choose the tests. A prefix that
matches no test, such as a misspelled one, fails the run.

## Test names

A test name can't be empty, start with `.`, or contain `/`, a tab or a newline. The names of a test and its parents,
joined by tabs, can't be longer than 200 bytes. Two sibling tests can't have the same name. This holds in every run,
so a test can't pass in a serial run and then fail in a parallel one.

## Random values

When `run_nested_tests` starts, it saves the state of the global random number generator, and every run of a test's
setup starts from that state. So a test sees the same random values in a full run, in a run of only some of the
tests, and in a parallel run, and a failure can be reproduced by running only that test.

## Parallel runs

Several processes can run the tests of one package together, on one machine or on several machines that share a file
system. No test runs twice. The flags go in `ARGS`, before or after the prefixes, but the prefixes must be given
together:

  - `-r <dir>` or `--run <dir>` creates the run directory `<dir>`, or joins it if another process created it. Start as
    many processes as you like with the same arguments. Without it, the tests run serially in one process, as before.
  - `-c <dir>` or `--continue <dir>` continues an older run: the tests that passed in it don't run again. With no
    prefixes, the run has the older run's prefixes.
  - `-e` or `--expand`, with `--continue`, grows the older run: it covers the union of its prefixes and the given ones,
    or all the tests if none are given.
  - `-s <fraction>` or `--spread <fraction>` sets where the process starts in each list of sibling tests, as a fraction
    of the list from 0 up to 1. Give process `k` of `n` the fraction `(k - 1) / n`, so the processes start on
    different tests.
  - `--claims <dir>` keeps the run's claims in `<dir>`, which each run needs for itself. The claims take most of a
    run's file operations, so when all the processes run on one machine, a `<dir>` on its local disk makes the run
    faster than a run directory on a network file system. A passed run empties `<dir>`, and a later run deletes it
    when it prunes the passed one. A later `--continue` of the run works only while `<dir>` exists.
  - `--` ends the flags, so a prefix may start with `-`.

Before it runs any test code, a process finds the next test to run, and claims it. It looks from its start point to
the end of the tests, then from their beginning. Then it runs only the setup code on the way to that test. The first
process to claim a test with nested tests runs its code once to list them, then the processes share them. If that code
fails, the nested tests don't run, and the count of test cases of its top-level test is shown as `?`. A process which
starts after the run passed, as a slow one may with few tests, runs nothing and doesn't fail.

Each process writes its test output to a log in the run directory, and prints one line with its counts. Its log
messages go to that log too, through a `ConsoleLogger` of its own, so a logger the test script installed isn't used. A
test that needs a logger of its own sets it around its code, with `with_logger`. One of the processes prints a status
line every 10 seconds. The process that created the run waits for the others, prints one line per
top-level test and the logs of the processes that didn't pass, and fails if the run did. It also prints a report of
the time spent, and the speedup over an estimated serial run. Each process compiles a test's code just before running
it, so the report tells compiling from testing. The compiles while a test's code runs are reported only when the
processes run with `--trace-compile=<file> --trace-compile-timing`, each with its own file (Julia 1.12 or later). The
run directory's `compiles.tsv` then lists them, the costliest first, with the test that compiled each.

Parallel runs need `flock`, so they work on Linux and macOS. Serial runs work everywhere.

## Changes in 0.5.0

New features:

  - Parallel runs (`--run`), on any number of machines, with a status line and a final report.
  - Continuing a run (`--continue`), so only the tests that didn't pass run again, and growing it (`--expand`).
  - The same random values for a test in every kind of run.
  - Without `abort_on_first_failure`, a failed top-level test no longer stops the ones after it.

Changes that break compatibility:

  - Every `test/runtests.jl` must end with `run_nested_tests()`. The tests run after all the module code.
  - Global random values differ from those of 0.4, since every run of a test's setup starts from the saved state.
  - An argument that starts with `-` must be a known flag, unless it comes after `--`.
  - Test names must follow the rules above, in serial runs too.
  - NestedTests requires Julia 1.10.

NOTE: Don't try to wrap `nested_test` inside a `@testset` - it won't work since `@testset` takes over the failed `@test`
assertions making it difficult for the `nested_test` to tell when a test case failed. It would have been nice to
integrate both systems so that each nested test case would be a `@testset`, or at least the top-level nested test case
would be, but this requires deep integration with the implementation of `@testset`. If someone wants to take a stab at
this, pull requests are welcome :-) For now we print the total number of passed/failed test cases (not `@test`
assertions) at the end, together with the elapsed time.

## Installation

Just `Pkg.add("NestedTests")`, like installing any other Julia package.

## License (MIT)

Copyright (c) 2023 Weizmann Institute of Science

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
