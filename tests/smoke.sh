#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ENTRYPOINT="$ROOT/entrypoint.sh"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT HUP INT TERM

export HOME="$TMP/home"
mkdir -p "$HOME"
git config --global user.name "Git Sync Test"
git config --global user.email "test@example.com"
git config --global init.defaultBranch main
git config --global commit.gpgsign false
git config --global tag.gpgsign false

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

pass() {
  echo "ok: $*"
}

run_entrypoint() {
  if ! sh "$ENTRYPOINT" "$@" >"$TMP/out" 2>&1; then
    cat "$TMP/out" >&2
    return 1
  fi
}

SRC="$TMP/src"
TGT="$TMP/tgt.git"
mkdir -p "$SRC"
git init -q "$SRC"
echo base >"$SRC/file"
git -C "$SRC" add file
git -C "$SRC" commit -qm init
git -C "$SRC" tag v-test
git init -q --bare "$TGT"

if (cd "$SRC" && PLUGIN_TARGET_URL="$TGT" PLUGIN_AUTH_TYPE=https \
  PLUGIN_USERNAME=u PLUGIN_PASSWORD=p PLUGIN_SYNC_MODE=bogus run_entrypoint); then
  fail "invalid sync_mode should exit non-zero"
fi
pass "invalid sync_mode rejected"

if (cd "$SRC" && PLUGIN_TARGET_URL="$TGT" PLUGIN_AUTH_TYPE=https \
  PLUGIN_USERNAME=u PLUGIN_PASSWORD=p PLUGIN_FORCE=maybe run_entrypoint); then
  fail "invalid force should exit non-zero"
fi
pass "invalid force rejected"

if (cd "$SRC" && PLUGIN_TARGET_URL="$TGT" PLUGIN_AUTH_TYPE=https \
  PLUGIN_USERNAME= PLUGIN_PASSWORD=p PLUGIN_SYNC_MODE=push run_entrypoint); then
  fail "missing HTTPS username should exit non-zero"
fi
pass "missing HTTPS credentials rejected"

(
  cd "$SRC"
  PLUGIN_TARGET_URL="$TGT" PLUGIN_AUTH_TYPE=https \
    PLUGIN_USERNAME=u PLUGIN_PASSWORD=p \
    PLUGIN_BRANCH=main PLUGIN_PUSH_TAGS=true PLUGIN_SYNC_MODE=push run_entrypoint
) || fail "push mode failed"
[ "$(git --git-dir="$TGT" rev-parse refs/heads/main)" = "$(git -C "$SRC" rev-parse main)" ] ||
  fail "target main does not match source"
git --git-dir="$TGT" rev-parse -q --verify refs/tags/v-test >/dev/null ||
  fail "tag v-test was not pushed"
pass "push mode copied branch and tag"

git -C "$SRC" checkout -qb feature
echo feature >"$SRC/feature.txt"
git -C "$SRC" add feature.txt
git -C "$SRC" commit -qm feature
git -C "$SRC" tag v-feature

(
  cd "$SRC"
  PLUGIN_TARGET_URL="$TGT" PLUGIN_AUTH_TYPE=https \
    PLUGIN_USERNAME=u PLUGIN_PASSWORD=p \
    PLUGIN_BRANCH=feature PLUGIN_PUSH_TAGS=true PLUGIN_SYNC_MODE=rebase run_entrypoint
) || fail "rebase mode failed"
[ "$(git --git-dir="$TGT" rev-parse refs/heads/feature)" = "$(git -C "$SRC" rev-parse feature)" ] ||
  fail "target feature does not match source"
git --git-dir="$TGT" rev-parse -q --verify refs/tags/v-feature >/dev/null ||
  fail "tag v-feature was not pushed in rebase branch mode"
pass "rebase mode created branch and pushed tags"

ORIGIN="$TMP/origin.git"
git init -q --bare "$ORIGIN"
git -C "$SRC" remote add origin "$ORIGIN"
git -C "$SRC" push -q origin main feature
git --git-dir="$TGT" branch stale main

(
  cd "$SRC"
  PLUGIN_TARGET_URL="$TGT" PLUGIN_AUTH_TYPE=https \
    PLUGIN_USERNAME=u PLUGIN_PASSWORD=p PLUGIN_SYNC_MODE=push run_entrypoint
) || fail "all-branch push mode failed"
git --git-dir="$TGT" show-ref --verify --quiet refs/heads/stale &&
  fail "stale target branch was not pruned"
git --git-dir="$TGT" show-ref --verify --quiet refs/heads/main ||
  fail "main branch missing after all-branch push"
git --git-dir="$TGT" show-ref --verify --quiet refs/heads/feature ||
  fail "feature branch missing after all-branch push"
pass "all-branch push pruned stale target branch"

echo "smoke tests passed"
