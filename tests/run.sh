#!/bin/sh
# Checks tcalc: it type-checks with no warnings, it's formatted, and its
# tests pass, with its transcript: what it writes for tests/input.txt is
# what main.run says. Run from anywhere; `t` must be on PATH.
# `t test --bless main.t` rewrites main.run with what it writes now.
set -eu
cd "$(dirname "$0")/.."

t check --deny-warnings main.t
t fmt --check ./*.t
t test --deny-warnings main.t
