#!/usr/bin/env bash
# An SQL error in the middle of a suite.
. "$(dirname "$0")/../common.sh"
for i in $(seq 99); do pass "x$i"; done
q -d postgres -c "select 1/0"
finish
