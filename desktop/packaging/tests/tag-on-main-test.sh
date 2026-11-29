#!/bin/sh
# shellcheck disable=SC2016 # check() evals its single-quoted condition later
# packaging/ci/tag-on-main.sh: a tag job publishes only a commit that is on the default branch (devops
# standards/app-pipelines.md, from rAuthenticator f0a0c9d). A protected tag pushed on an unmerged commit is refused.
# Run (repo root): sh desktop/packaging/tests/tag-on-main-test.sh
set -u
root=$(cd "$(dirname "$0")/../../.." && pwd)
script=$root/packaging/ci/tag-on-main.sh
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fails=0
check() { if eval "$2"; then echo "ok: $1"; else echo "FAIL: $1"; fails=$((fails + 1)); fi; }
g() { git -C "$work/$1" -c user.email=t@t -c user.name=t "$@"; }
git init -q -b main "$work/up"; git -C "$work/up" -c user.email=t@t -c user.name=t commit -q --allow-empty -m one
git -C "$work/up" -c user.email=t@t -c user.name=t commit -q --allow-empty -m two
on=$(git -C "$work/up" rev-parse HEAD)
git -C "$work/up" checkout -q -b side; git -C "$work/up" -c user.email=t@t -c user.name=t commit -q --allow-empty -m side
off=$(git -C "$work/up" rev-parse HEAD); git -C "$work/up" checkout -q main
git clone -q --depth 1 "file://$work/up" "$work/clone" 2>/dev/null
t() { (cd "$work/clone" && CI_COMMIT_TAG=desktop-v9.9.9 CI_DEFAULT_BRANCH=main CI_COMMIT_SHA=$1 sh "$script") > "$work/out" 2>&1; }
t "$on";  check "a tag on main (shallow clone) passes" '[ $? = 0 ]'
t "$off"; check "a tag off main is refused" '[ $? != 0 ] && grep -q "not on main" "$work/out"'
(cd "$work/clone" && env -u CI_COMMIT_TAG sh "$script") >/dev/null 2>&1; check "no tag: nothing to check" '[ $? = 0 ]'
if command -v shellcheck >/dev/null 2>&1; then check "shellcheck" 'shellcheck "$script" "$0"'; fi
[ "$fails" = 0 ] || { echo "$fails check(s) failed"; cat "$work/out"; exit 1; }
echo "tag-on-main: OK"
