include deps/common.mk
# The tests set up NestedTests runs of their own, so they run in one process.
export TEST_RUNNERS ?= 1
