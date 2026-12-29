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
# 临时目录里的测试仓库不启用 fsmonitor，避免 Windows 上残留 daemon 拖慢/占用目录
git config --global core.fsmonitor false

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

LFSSRC="$TMP/lfs-src"
LFSCLONE="$TMP/lfs-clone"
LFSTGT="$TMP/lfs-tgt.git"
mkdir -p "$LFSSRC"
git init -q "$LFSSRC"
printf '*.bin filter=lfs diff=lfs merge=lfs -text\n' >"$LFSSRC/.gitattributes"
dd if=/dev/urandom of="$LFSSRC/data.bin" bs=1024 count=64 2>/dev/null
git -C "$LFSSRC" add .
git -C "$LFSSRC" commit -qm lfs
git init -q --bare "$LFSTGT"
GIT_LFS_SKIP_SMUDGE=1 git clone -q "$LFSSRC" "$LFSCLONE"
rm -rf "$LFSCLONE/.git/lfs/objects"

(
  cd "$LFSCLONE"
  PLUGIN_TARGET_URL="$LFSTGT" PLUGIN_AUTH_TYPE=https \
    PLUGIN_USERNAME=u PLUGIN_PASSWORD=p PLUGIN_BRANCH=main \
    PLUGIN_SYNC_MODE=push run_entrypoint
) || fail "push mode with missing LFS objects failed"
[ "$(find "$LFSTGT/lfs/objects" -type f 2>/dev/null | wc -l)" -eq 1 ] ||
  fail "LFS object was not pushed to target"
pass "push mode fetched and pushed LFS object"

# 抓 tag 失败必须显式报错，不能只打 Warning 继续
TAGFAIL="$TMP/tagfail-src"
mkdir -p "$TAGFAIL"
git init -q "$TAGFAIL"
echo x >"$TAGFAIL/file"
git -C "$TAGFAIL" add file
git -C "$TAGFAIL" commit -qm init
git -C "$TAGFAIL" tag v-local
git -C "$TAGFAIL" remote add origin "$TMP/missing-origin.git"
TAGFAIL_TGT="$TMP/tagfail-tgt.git"
git init -q --bare "$TAGFAIL_TGT"
if (cd "$TAGFAIL" && PLUGIN_TARGET_URL="$TAGFAIL_TGT" PLUGIN_AUTH_TYPE=https \
  PLUGIN_USERNAME=u PLUGIN_PASSWORD=p PLUGIN_BRANCH=main PLUGIN_PUSH_TAGS=true \
  PLUGIN_SYNC_MODE=push run_entrypoint); then
  fail "tag fetch failure should exit non-zero"
fi
grep -q "Failed to fetch tags from origin" "$TMP/out" || {
  cat "$TMP/out" >&2
  fail "tag fetch failure was not reported"
}
pass "tag fetch failure is fatal"

# 单分支按需 fetch 失败不能吞错
if (cd "$TAGFAIL" && PLUGIN_TARGET_URL="$TAGFAIL_TGT" PLUGIN_AUTH_TYPE=https \
  PLUGIN_USERNAME=u PLUGIN_PASSWORD=p PLUGIN_BRANCH=remote-only \
  PLUGIN_SYNC_MODE=push run_entrypoint); then
  fail "single-branch fetch failure should exit non-zero"
fi
grep -q "Failed to fetch branch remote-only from origin" "$TMP/out" || {
  cat "$TMP/out" >&2
  fail "single-branch fetch failure was not reported"
}
pass "single-branch fetch failure is fatal"

# 浅仓库直接明确报错，而不是推到远端才被拒
SHALLOW_SRC="$TMP/shallow-src"
mkdir -p "$SHALLOW_SRC"
git init -q "$SHALLOW_SRC"
echo one >"$SHALLOW_SRC/file"
git -C "$SHALLOW_SRC" add file
git -C "$SHALLOW_SRC" commit -qm c1
echo two >>"$SHALLOW_SRC/file"
git -C "$SHALLOW_SRC" commit -qam c2
SHALLOW="$TMP/shallow"
git clone -q --depth=1 --no-local "$SHALLOW_SRC" "$SHALLOW"
[ "$(git -C "$SHALLOW" rev-parse --is-shallow-repository)" = "true" ] ||
  fail "shallow clone setup failed"
SHALLOW_TGT="$TMP/shallow-tgt.git"
git init -q --bare "$SHALLOW_TGT"
if (cd "$SHALLOW" && PLUGIN_TARGET_URL="$SHALLOW_TGT" PLUGIN_AUTH_TYPE=https \
  PLUGIN_USERNAME=u PLUGIN_PASSWORD=p PLUGIN_BRANCH=main \
  PLUGIN_SYNC_MODE=push run_entrypoint); then
  fail "shallow repository should be rejected"
fi
grep -q "shallow" "$TMP/out" || {
  cat "$TMP/out" >&2
  fail "shallow rejection message missing"
}
pass "shallow repository rejected"

# rebase 的 HTTPS 克隆不能把凭据拼进命令行 URL 或日志
if (cd "$SRC" && GIT_TRACE=1; export GIT_TRACE
  NO_PROXY=127.0.0.1; export NO_PROXY
  no_proxy=127.0.0.1; export no_proxy
  PLUGIN_TARGET_URL="https://127.0.0.1:1/repo.git" PLUGIN_AUTH_TYPE=https \
    PLUGIN_USERNAME=user123 PLUGIN_PASSWORD=TOPSECRET123 \
    PLUGIN_SYNC_MODE=rebase PLUGIN_BRANCH=main run_entrypoint); then
  fail "rebase clone to unreachable HTTPS target should fail"
fi
if grep -q "TOPSECRET123" "$TMP/out"; then
  cat "$TMP/out" >&2
  fail "credentials leaked into git command line or logs"
fi
pass "rebase HTTPS clone keeps credentials out of command line and logs"

# pull 模式：清理陈旧 remote-tracking ref，并同步目标端新增分支
PULLSRC="$TMP/pull-src"
PULLORIGIN="$TMP/pull-origin.git"
PULLTGT="$TMP/pull-tgt.git"
mkdir -p "$PULLSRC"
git init -q "$PULLSRC"
echo init >"$PULLSRC/file"
git -C "$PULLSRC" add file
git -C "$PULLSRC" commit -qm init
git init -q --bare "$PULLORIGIN"
git init -q --bare "$PULLTGT"
git -C "$PULLSRC" remote add origin "$PULLORIGIN"
git -C "$PULLSRC" remote add target "$PULLTGT"
git -C "$PULLSRC" push -q origin main
git -C "$PULLSRC" push -q target main
git --git-dir="$PULLTGT" branch from-target main
git -C "$PULLSRC" update-ref refs/remotes/target/stale "$(git -C "$PULLSRC" rev-parse main)"

(
  cd "$PULLSRC"
  PLUGIN_TARGET_URL="$PULLTGT" PLUGIN_AUTH_TYPE=https \
    PLUGIN_USERNAME=u PLUGIN_PASSWORD=p PLUGIN_FORCE=true \
    PLUGIN_SYNC_MODE=pull run_entrypoint
) || fail "pull mode failed"
git --git-dir="$PULLORIGIN" show-ref --verify --quiet refs/heads/from-target ||
  fail "pull mode did not push new target branch to origin"
git -C "$PULLSRC" show-ref --verify --quiet refs/remotes/target/stale &&
  fail "pull mode kept stale target remote-tracking ref"
git -C "$PULLSRC" show-ref --verify --quiet refs/heads/stale &&
  fail "pull mode processed stale target branch"
pass "pull mode syncs branches and prunes stale target refs"

# pull 指定分支不存在时应明确报错（不能被相似分支名骗过）
PULLMISS="$TMP/pull-miss-src"
PULLMISS_ORIGIN="$TMP/pull-miss-origin.git"
PULLMISS_TGT="$TMP/pull-miss-tgt.git"
mkdir -p "$PULLMISS"
git init -q "$PULLMISS"
echo init >"$PULLMISS/file"
git -C "$PULLMISS" add file
git -C "$PULLMISS" commit -qm init
git init -q --bare "$PULLMISS_ORIGIN"
git init -q --bare "$PULLMISS_TGT"
git -C "$PULLMISS" remote add origin "$PULLMISS_ORIGIN"
git -C "$PULLMISS" remote add target "$PULLMISS_TGT"
git -C "$PULLMISS" push -q target main:refs/heads/foo-main
if (cd "$PULLMISS" && PLUGIN_TARGET_URL="$PULLMISS_TGT" PLUGIN_AUTH_TYPE=https \
  PLUGIN_USERNAME=u PLUGIN_PASSWORD=p PLUGIN_BRANCH=main \
  PLUGIN_SYNC_MODE=pull run_entrypoint); then
  fail "missing pull branch should exit non-zero"
fi
pass "pull mode rejects missing requested branch"

echo "smoke tests passed"
