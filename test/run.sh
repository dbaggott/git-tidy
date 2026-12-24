#!/usr/bin/env bash
# Sandbox tests for git-tidy: build throwaway repos, fabricate detached
# worktree folders, and assert on what tidy removes, skips, and reports.
#
# Run via `make test`. Set TIDY_BASH to test git-tidy under a specific bash
# (e.g. TIDY_BASH=/bin/bash exercises macOS's stock 3.2).
set -euo pipefail

# Hermetic git: the developer's global and system config (identity,
# init.defaultBranch, tidy.*, color.*) must not decide what passes, or a
# suite green on one machine fails on a clean CI runner.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=tidy-test GIT_AUTHOR_EMAIL=tidy-test@example.invalid
export GIT_COMMITTER_NAME=tidy-test GIT_COMMITTER_EMAIL=tidy-test@example.invalid

tidy_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
TIDY_BASH="${TIDY_BASH:-bash}"

sandbox="$(mktemp -d "${TMPDIR:-/tmp}/git-tidy-test.XXXXXX")"
cleanup() {
  chmod -R u+rwX "$sandbox" 2>/dev/null || true
  rm -rf "$sandbox"
}
trap cleanup EXIT

failures=0

# run_tidy keeps the run's attention log (what a multi-DIR summary replays),
# so printed_as can check the kind of line a run printed, not just its words:
# attention or failure means it was logged as that kind, plain that it was
# not logged at all.
tidy_log="$sandbox/attention.log"
run_tidy() {
  : >"$tidy_log"
  _GIT_TIDY_ATTENTION_LOG="$tidy_log" "$TIDY_BASH" "$tidy_dir/git-tidy" "$@"
}
printed_as() {
  local kind="$1" pattern="$2"
  if [[ "$kind" == plain ]]; then
    if grep -q -- "$pattern" "$tidy_log"; then return 1; fi
  else
    grep -q -- "^$kind"$'\t'".*$pattern" "$tidy_log"
  fi
}
quiet() { "$@" >/dev/null 2>&1; }
assert() {
  local desc="$1"
  shift
  if "$@"; then
    echo "ok: $desc"
  else
    echo "FAIL: $desc"
    failures=$((failures + 1))
  fi
}
assert_not() {
  local desc="$1"
  shift
  if "$@"; then
    echo "FAIL: $desc"
    failures=$((failures + 1))
  else
    echo "ok: $desc"
  fi
}

# --- fixture: bare origin plus a clone with one commit (file, subdir, symlink)
git init -q --bare "$sandbox/origin.git"
repo="$sandbox/repo"
git clone -q "$sandbox/origin.git" "$repo" 2>/dev/null
git -C "$repo" config user.email tidy-test@example.invalid
git -C "$repo" config user.name tidy-test
# Pin branch/worktree cleanup to keep: this fixture's branches all count as
# redundant (no commits of their own), and keeping them both isolates the
# detached-folder assertions and exercises the keep configuration.
git -C "$repo" config tidy.remote.branches keep
git -C "$repo" config tidy.local.branches keep
git -C "$repo" config tidy.local.worktrees keep
echo hello > "$repo/file.txt"
mkdir "$repo/sub"
echo nested > "$repo/sub/inner.txt"
ln -s file.txt "$repo/link.txt"
git -C "$repo" add -A
git -C "$repo" commit -qm initial
branch="$(git -C "$repo" symbolic-ref --short HEAD)"
git -C "$repo" push -q origin "HEAD:refs/heads/$branch"
git -C "$repo" fetch -q origin
git -C "$repo" branch -q --set-upstream-to="origin/$branch"

# Worktrees under .worktrees/: two get detached (admin record dropped, folder
# kept — the leftover this feature targets), one stays live.
git -C "$repo" worktree add -q .worktrees/wt-clean -b wt-clean
git -C "$repo" worktree add -q .worktrees/wt-dirty -b wt-dirty
git -C "$repo" worktree add -q .worktrees/wt-live -b wt-live
echo "precious unsaved thing" > "$repo/.worktrees/wt-dirty/notes.txt"
rm -rf "$repo/.git/worktrees/wt-clean" "$repo/.git/worktrees/wt-dirty"
git -C "$repo" worktree prune

# An empty leftover, a registered worktree nested one level deeper than the
# scan, and a folder find cannot fully traverse.
mkdir "$repo/.worktrees/empty-dir"
git -C "$repo" worktree add -q .worktrees/nested/inner -b nested-inner
mkdir -p "$repo/.worktrees/locked/secret"
echo sealed > "$repo/.worktrees/locked/secret/data.txt"
chmod 000 "$repo/.worktrees/locked/secret"

tidy_status=0
out="$( (cd "$repo" && run_tidy) 2>&1 )" || tidy_status=$?

assert "tidy exits 0" test "$tidy_status" -eq 0
assert "clean detached folder removed" test ! -e "$repo/.worktrees/wt-clean"
assert "empty detached folder removed" test ! -e "$repo/.worktrees/empty-dir"
assert "dirty detached folder kept" test -f "$repo/.worktrees/wt-dirty/notes.txt"
assert "dirty detached folder reported" quiet grep "skipped .*wt-dirty (unsaved work, e.g. notes.txt)" <<<"$out"
assert "  … printed as attention" printed_as attention "skipped .*wt-dirty (unsaved work, e.g. notes.txt)"
assert "registered worktree untouched" quiet git -C "$repo/.worktrees/wt-live" rev-parse --verify HEAD
assert "folder containing a nested registered worktree untouched" \
  quiet git -C "$repo/.worktrees/nested/inner" rev-parse --verify HEAD
assert "keep config leaves redundant branch alone" \
  git -C "$repo" show-ref --verify --quiet refs/heads/wt-clean
assert_not "keep config is quiet about kept branches" quiet grep "^    skip" <<<"$out"
assert "kept redundant branches summarized" \
  quiet grep "keeping 4 redundant local branch(es) (tidy.local.branches keep)" <<<"$out"
if [[ "$(id -u)" != 0 ]]; then  # root can read through chmod 000
  assert "unreadable folder kept" test -d "$repo/.worktrees/locked"
  assert "unreadable folder reported" quiet grep "skipped .*locked (not fully readable)" <<<"$out"
  assert "  … printed as attention" printed_as attention "skipped .*locked (not fully readable)"
fi

# --- invoked from inside a registered worktree (main repo found via common dir)
mkdir "$repo/.worktrees/leftover"
echo hello > "$repo/.worktrees/leftover/copy.txt"  # content already committed
inner_status=0
quiet sh -c "cd '$repo/.worktrees/wt-live' && '$TIDY_BASH' '$tidy_dir/git-tidy'" || inner_status=$?
assert "tidy from inside a worktree exits 0" test "$inner_status" -eq 0
assert "detached folder cleaned from inside a worktree" test ! -e "$repo/.worktrees/leftover"

# --- a repo without .worktree[s] produces no detached-folder output
plain="$sandbox/plain"
git clone -q "$sandbox/origin.git" "$plain" 2>/dev/null
plain_status=0
out_plain="$( (cd "$plain" && run_tidy) 2>&1 )" || plain_status=$?
assert "tidy exits 0 in plain repo" test "$plain_status" -eq 0
assert_not "no detached-folder output for plain repo" quiet grep detached <<<"$out_plain"

# --- sync gate: unmerged work blocks the switch; worktrees never block
sync="$sandbox/sync"
git clone -q "$sandbox/origin.git" "$sync" 2>/dev/null
git -C "$sync" config user.email tidy-test@example.invalid
git -C "$sync" config user.name tidy-test
git -C "$sync" worktree add -q "$sandbox/sync-wt" -b sync-wt
echo update > "$sandbox/sync-wt/update.txt"
git -C "$sandbox/sync-wt" add update.txt
git -C "$sandbox/sync-wt" commit -qm update
git -C "$sandbox/sync-wt" push -q origin "HEAD:refs/heads/$branch"
# Unmerged work on top keeps the branch and worktree alive through tidy.
echo wip > "$sandbox/sync-wt/wip.txt"
git -C "$sandbox/sync-wt" add wip.txt
git -C "$sandbox/sync-wt" commit -qm wip

sync_status=0
out_sync="$( (cd "$sync" && run_tidy) 2>&1 )" || sync_status=$?
assert "tidy exits 0 in sync fixture" test "$sync_status" -eq 0
assert "default branch ff-pulled despite another worktree" \
  test "$(git -C "$sync" rev-parse HEAD)" = "$(git -C "$sync" rev-parse "origin/$branch")"
assert "pull reported" quiet grep -- "git pull --ff-only" <<<"$out_sync"
assert_not "no sync skip when only a pull is needed" quiet grep "skipping sync" <<<"$out_sync"

git -C "$sync" switch -qc parked
# Unmerged work parks the branch; without it tidy would clean it up.
echo parked-work > "$sync/parked.txt"
git -C "$sync" add parked.txt
git -C "$sync" commit -qm parked-work
parked_status=0
out_parked="$( (cd "$sync" && run_tidy) 2>&1 )" || parked_status=$?
assert "tidy exits 0 on parked branch" test "$parked_status" -eq 0
assert "unmerged work blocks the switch; the worktree alone does not" \
  quiet grep "skipping sync to $branch (on parked: HEAD has 1 commit(s) not on origin/$branch)" <<<"$out_parked"
assert "  … printed as plain" printed_as plain "skipping sync to $branch (on parked: HEAD has 1 commit(s) not on origin/$branch)"
assert "still on parked branch" \
  test "$(git -C "$sync" symbolic-ref --short HEAD)" = parked

# --- redundant branches: the full remote + local + worktree lifecycle --------
# One clone ("life") holds branches in every state of the PR lifecycle; a
# second clone ("dev") plays the server side — merging, squash-merging, and
# deleting branches on origin.
life="$sandbox/life"
git clone -q "$sandbox/origin.git" "$life" 2>/dev/null
git -C "$life" config user.email tidy-test@example.invalid
git -C "$life" config user.name tidy-test
printf 'hello\nmiddle\nending\n' > "$life/nearby.txt"
git -C "$life" add nearby.txt
git -C "$life" commit -qm nearby-base
git -C "$life" push -q origin "HEAD:refs/heads/$branch"
git -C "$life" fetch -q origin
base="origin/$branch"

# merged-plain: pushed, then merged into the default branch
git -C "$life" switch -qc merged-plain --no-track "$base"
echo mp > "$life/mp.txt"
git -C "$life" add mp.txt
git -C "$life" commit -qm merged-plain
git -C "$life" push -q -u origin merged-plain

# squashed: pushed, then squash-merged; left checked out in the main
# checkout so tidy has to switch away before it can delete the branch
git -C "$life" switch -qc squashed --no-track "$base"
echo sq > "$life/sq.txt"
git -C "$life" add sq.txt
git -C "$life" commit -qm squashed-1
echo sq2 >> "$life/sq.txt"
git -C "$life" commit -qam squashed-2
git -C "$life" push -q -u origin squashed

# swt: pushed and squash-merged, checked out in a worktree
git -C "$life" worktree add -q "$life/.worktrees/swt" -b swt "$branch"
echo swt > "$life/.worktrees/swt/swt.txt"
git -C "$life/.worktrees/swt" add swt.txt
git -C "$life/.worktrees/swt" commit -qm swt-work
git -C "$life/.worktrees/swt" push -q -u origin swt

# live: pushed work the default branch does not have — branch and remote stay
git -C "$life" switch -qc live --no-track "$base"
echo live > "$life/live.txt"
git -C "$life" add live.txt
git -C "$life" commit -qm live-work
git -C "$life" push -q -u origin live

# unpushed: local-only work — must never be touched
git -C "$life" switch -qc unpushed --no-track "$base"
echo up > "$life/up.txt"
git -C "$life" add up.txt
git -C "$life" commit -qm unpushed-work

# gone-unmerged: pushed, then the remote branch deleted without merging
# (a PR closed unmerged) — must be kept and reported
git -C "$life" switch -qc gone-unmerged --no-track "$base"
echo gu > "$life/gu.txt"
git -C "$life" add gu.txt
git -C "$life" commit -qm gone-unmerged-work
git -C "$life" push -q -u origin gone-unmerged

# never-started: no commits of its own
git -C "$life" branch -q never-started "$base"

# folded: the default branch later folds and deletes the branch's fragment
git -C "$life" switch -qc folded --no-track "$base"
mkdir -p "$life/changelog.d/patch"
echo "- folded work" > "$life/changelog.d/patch/folded.md"
git -C "$life" add changelog.d
git -C "$life" commit -qm folded-work
git -C "$life" push -q -u origin folded

# stranded: squash-merged, then its file rewritten on the default branch, so
# the content probe conflicts — the patch-id is the only evidence left
git -C "$life" switch -qc stranded --no-track "$base"
echo s > "$life/stranded.txt"
git -C "$life" add stranded.txt
git -C "$life" commit -qm stranded-work
git -C "$life" push -q -u origin stranded

# nearby: the branch edits line 3 and the default branch edits line 1. Their
# squash patch shares default context but matches with zero context; a later
# commit reverts the branch's line, so merging it again would change the tree.
git -C "$life" switch -qc nearby --no-track "$base"
printf 'hello\nmiddle\nnearby\n' > "$life/nearby.txt"
git -C "$life" commit -qam nearby-work
git -C "$life" push -q -u origin nearby

# reverted: squash-merged, then reverted on the default branch — the work
# landed when it merged, so the branch still goes
git -C "$life" switch -qc reverted --no-track "$base"
echo r > "$life/reverted.txt"
git -C "$life" add reverted.txt
git -C "$life" commit -qm reverted-work
git -C "$life" push -q -u origin reverted

# live-wt: a worktree with unmerged committed work — must survive
git -C "$life" worktree add -q "$life/.worktrees/live-wt" -b live-wt "$branch"
echo lw > "$life/.worktrees/live-wt/lw.txt"
git -C "$life/.worktrees/live-wt" add lw.txt
git -C "$life/.worktrees/live-wt" commit -qm live-wt-work

# dirty-wt: redundant branch, but unsaved work in its worktree — must survive
git -C "$life" worktree add -q "$life/.worktrees/dirty-wt" -b dirty-wt "$branch"
mkdir "$life/.worktrees/dirty-wt/notes"
echo precious > "$life/.worktrees/dirty-wt/notes/my precious.txt"

# The server side: merge merged-plain, squash-merge squashed and swt, delete
# gone-unmerged's remote branch, and add a merged branch nothing here tracks.
dev="$sandbox/dev"
git clone -q "$sandbox/origin.git" "$dev" 2>/dev/null
git -C "$dev" config user.email tidy-test@example.invalid
git -C "$dev" config user.name tidy-test
quiet git -C "$dev" merge --no-ff -m merge-mp origin/merged-plain
quiet git -C "$dev" merge --squash origin/squashed
git -C "$dev" commit -qm "squashed (#1)"
quiet git -C "$dev" merge --squash origin/swt
git -C "$dev" commit -qm "swt (#2)"

# Fold the fragment after squash-merging it, as a release PR would.
quiet git -C "$dev" merge --squash origin/folded
git -C "$dev" commit -qm "folded (#3)"
git -C "$dev" rm -q changelog.d/patch/folded.md
git -C "$dev" commit -qm "release folded fragment"

# Rewrite a squash-merged file to make the old branch conflict.
quiet git -C "$dev" merge --squash origin/stranded
git -C "$dev" commit -qm "stranded (#4)"
echo rewritten > "$dev/stranded.txt"
git -C "$dev" commit -qam "rewrite stranded work"

# Change a nearby line before the squash, then revert the branch's line.
printf 'context\nmiddle\nending\n' > "$dev/nearby.txt"
git -C "$dev" commit -qam "edit nearby context"
quiet git -C "$dev" merge --squash origin/nearby
git -C "$dev" commit -qm "nearby (#5)"
printf 'context\nmiddle\nending\n' > "$dev/nearby.txt"
git -C "$dev" commit -qam "revert nearby work"

# Revert a squash later; the original work still demonstrably landed.
quiet git -C "$dev" merge --squash origin/reverted
git -C "$dev" commit -qm "reverted (#6)"
git -C "$dev" rm -q reverted.txt
git -C "$dev" commit -qm "revert landed work"

git -C "$dev" push -q origin "HEAD:refs/heads/$branch"
git -C "$dev" push -q origin --delete gone-unmerged
git -C "$dev" push -q origin "refs/heads/$branch:refs/heads/theirs-merged"

git -C "$life" switch -q squashed
life_status=0
out_life="$( (cd "$life" && run_tidy) 2>&1 )" || life_status=$?

assert "tidy exits 0 in lifecycle repo" test "$life_status" -eq 0

remote_heads="$(git ls-remote --heads "$sandbox/origin.git")"
assert_not "merged remote branch deleted" quiet grep "refs/heads/merged-plain$" <<<"$remote_heads"
assert_not "squash-merged remote branch deleted" quiet grep "refs/heads/squashed$" <<<"$remote_heads"
assert_not "squash-merged worktree remote branch deleted" quiet grep "refs/heads/swt$" <<<"$remote_heads"
assert_not "folded squash-merged branch deleted" quiet grep "refs/heads/folded$" <<<"$remote_heads"
assert_not "conflicted squash-merged branch deleted" quiet grep "refs/heads/stranded$" <<<"$remote_heads"
assert_not "nearby-context squash-merged branch deleted" quiet grep "refs/heads/nearby$" <<<"$remote_heads"
assert_not "reverted squash-merged branch deleted" quiet grep "refs/heads/reverted$" <<<"$remote_heads"
assert "folded squash-merge names its landing commit" \
  quiet grep -F "deleted origin/folded (merged as " <<<"$out_life"
assert "remote branch with unmerged work kept" quiet grep "refs/heads/live$" <<<"$remote_heads"
assert "untracked merged remote branch kept under tracked scope" \
  quiet grep "refs/heads/theirs-merged$" <<<"$remote_heads"

assert_not "merged local branch deleted" quiet git -C "$life" show-ref --verify refs/heads/merged-plain
assert_not "squash-merged local branch deleted" quiet git -C "$life" show-ref --verify refs/heads/squashed
assert_not "squash-merged worktree branch deleted" quiet git -C "$life" show-ref --verify refs/heads/swt
assert_not "folded squash-merged local branch deleted" quiet git -C "$life" show-ref --verify refs/heads/folded
assert_not "conflicted squash-merged local branch deleted" quiet git -C "$life" show-ref --verify refs/heads/stranded
assert_not "nearby-context squash-merged local branch deleted" quiet git -C "$life" show-ref --verify refs/heads/nearby
assert_not "reverted squash-merged local branch deleted" quiet git -C "$life" show-ref --verify refs/heads/reverted
assert_not "never-started branch deleted" quiet git -C "$life" show-ref --verify refs/heads/never-started
assert "live branch kept" quiet git -C "$life" show-ref --verify refs/heads/live
assert "unpushed branch kept" quiet git -C "$life" show-ref --verify refs/heads/unpushed
assert "gone-unmerged branch kept" quiet git -C "$life" show-ref --verify refs/heads/gone-unmerged
assert "gone-unmerged branch reported" quiet grep "kept gone-unmerged (upstream gone)" <<<"$out_life"
assert "  … printed as attention" printed_as attention "kept gone-unmerged (upstream gone)"

assert "squash-merged worktree removed" test ! -e "$life/.worktrees/swt"
assert "worktree with unmerged work kept" test -d "$life/.worktrees/live-wt"
assert "dirty worktree kept" test -f "$life/.worktrees/dirty-wt/notes/my precious.txt"
assert "dirty worktree reported" quiet grep "skipped (worktree .*dirty-wt has uncommitted changes, e.g. notes/my precious.txt)" <<<"$out_life"
assert "  … printed as attention" printed_as attention "skipped (worktree .*dirty-wt has uncommitted changes, e.g. notes/my precious.txt)"
assert "branch narration grouped per branch" quiet grep "^  swt:$" <<<"$out_life"
swt_block="$(grep -A2 '^  swt:$' <<<"$out_life")"
assert "worktree removal nests under the branch header" quiet grep "removed worktree" <<<"$swt_block"
assert "branch deletion nests under the branch header" quiet grep "deleted branch" <<<"$swt_block"

assert "main checkout switched off redundant branch" \
  test "$(git -C "$life" symbolic-ref --short HEAD)" = "$branch"
assert "switch reported" quiet grep "switched .* to $branch" <<<"$out_life"
assert "default branch ff-pulled after cleanup" \
  test "$(git -C "$life" rev-parse HEAD)" = "$(git -C "$life" rev-parse "origin/$branch")"

# A patch found before a candidate's merge base is not evidence that the
# candidate landed. The older branch makes the patch cache include both A and
# its revert; the later branch reintroduces A's change as live work.
cache_origin="$sandbox/cache-origin.git"
git init -q --bare "$cache_origin"
cache="$sandbox/cache"
git clone -q "$cache_origin" "$cache" 2>/dev/null
git -C "$cache" config user.email tidy-test@example.invalid
git -C "$cache" config user.name tidy-test
cache_branch="$(git -C "$cache" symbolic-ref --short HEAD)"
echo base > "$cache/data.txt"
git -C "$cache" add data.txt
git -C "$cache" commit -qm cache-base
git -C "$cache" push -q -u origin "$cache_branch"
cache_base="$(git -C "$cache" rev-parse HEAD)"

git -C "$cache" switch -qc aaa-cache-old "$cache_base"
echo old > "$cache/old.txt"
git -C "$cache" add old.txt
git -C "$cache" commit -qm cache-old-work
git -C "$cache" push -q -u origin aaa-cache-old
git -C "$cache" switch -q "$cache_branch"

cache_dev="$sandbox/cache-dev"
git clone -q "$cache_origin" "$cache_dev" 2>/dev/null
git -C "$cache_dev" config user.email tidy-test@example.invalid
git -C "$cache_dev" config user.name tidy-test
echo landed > "$cache_dev/data.txt"
git -C "$cache_dev" commit -qam original-A
git -C "$cache_dev" push -q origin "HEAD:refs/heads/$cache_branch"
quiet git -C "$cache_dev" revert --no-edit HEAD
git -C "$cache_dev" push -q origin "HEAD:refs/heads/$cache_branch"

git -C "$cache" fetch -q origin
git -C "$cache" switch -qc zzz-cache-live --no-track "origin/$cache_branch"
echo landed > "$cache/data.txt"
git -C "$cache" commit -qam reland-A
git -C "$cache" push -q -u origin zzz-cache-live
git -C "$cache" switch -q "$cache_branch"
cache_status=0
out_cache="$( (cd "$cache" && run_tidy) 2>&1 )" || cache_status=$?
if (( cache_status != 0 )); then printf '%s\n' "$out_cache"; fi
assert "tidy exits 0 with a re-landed old patch" test "$cache_status" -eq 0
assert "patch from before merge base does not delete live branch" \
  quiet git -C "$cache" show-ref --verify refs/heads/zzz-cache-live
assert "patch from before merge base does not delete live remote" \
  quiet grep "refs/heads/zzz-cache-live$" <<<"$(git ls-remote --heads "$cache_origin")"

# Second pass: widened remote scope picks up the untracked merged branch,
# and an invalid decision value warns and falls back to delete.
git -C "$life" config tidy.remote.branchScope all
git -C "$life" config tidy.local.detachedFolders bogus
life2_status=0
out_life2="$( (cd "$life" && run_tidy) 2>&1 )" || life2_status=$?
assert "tidy exits 0 on second lifecycle pass" test "$life2_status" -eq 0
remote_heads="$(git ls-remote --heads "$sandbox/origin.git")"
assert_not "untracked merged remote branch deleted with scope=all" \
  quiet grep "refs/heads/theirs-merged$" <<<"$remote_heads"
assert "remote branch with unmerged work still kept" quiet grep "refs/heads/live$" <<<"$remote_heads"
assert "invalid decision value warns" \
  quiet grep "ignoring invalid tidy.local.detachedFolders" <<<"$out_life2"

# --- safety guards around checked-out redundant branches ---------------------
guard="$sandbox/guard"
git clone -q "$sandbox/origin.git" "$guard" 2>/dev/null
git -C "$guard" config user.email tidy-test@example.invalid
git -C "$guard" config user.name tidy-test

# Running from inside a worktree on a redundant branch: tidy must not remove
# the worktree it is standing in.
git -C "$guard" worktree add -q "$guard/.worktrees/inside" -b inside "$branch"
inside_status=0
out_inside="$( (cd "$guard/.worktrees/inside" && run_tidy) 2>&1 )" || inside_status=$?
assert "tidy exits 0 from inside a redundant-branch worktree" test "$inside_status" -eq 0
assert "current worktree not removed" test -d "$guard/.worktrees/inside"
assert "current worktree's branch kept" quiet git -C "$guard" show-ref --verify refs/heads/inside
assert "current worktree skip reported" \
  quiet grep "skipped (checked out in current worktree" <<<"$out_inside"
assert "  … printed as plain" printed_as plain "skipped (checked out in current worktree"
assert "default branch held elsewhere reported as the sync blocker" \
  quiet grep "skipping sync to $branch (on inside: $branch checked out at" <<<"$out_inside"
assert "  … printed as attention" printed_as attention "skipping sync to $branch (on inside: $branch checked out at"

# Main checkout on a redundant branch with uncommitted tracked changes: the
# switch-away is blocked, so the branch survives.
git -C "$guard" switch -qc parked-dirty --no-track "origin/$branch"
echo dirt >> "$guard/file.txt"
dirty_status=0
out_dirty="$( (cd "$guard" && run_tidy) 2>&1 )" || dirty_status=$?
assert "tidy exits 0 with dirty main checkout" test "$dirty_status" -eq 0
assert "dirty checkout's redundant branch kept" quiet git -C "$guard" show-ref --verify refs/heads/parked-dirty
assert "still on the dirty redundant branch" \
  test "$(git -C "$guard" symbolic-ref --short HEAD)" = parked-dirty
assert "dirty checkout skip reported" \
  quiet grep "skipped (checked out at .*tracked files have uncommitted changes)" <<<"$out_dirty"
assert "  … printed as attention" printed_as attention "skipped (checked out at .*tracked files have uncommitted changes)"

# Default branch checked out in another worktree: the switch fails, so the
# redundant branch survives with the failure reported.
git -C "$guard" checkout -q -- file.txt
git -C "$guard" worktree add -q "$guard/.worktrees/wt-main" "$branch"
swfail_status=0
out_swfail="$( (cd "$guard" && run_tidy) 2>&1 )" || swfail_status=$?
assert "tidy exits 0 when switch is blocked" test "$swfail_status" -eq 0
assert "switch-blocked redundant branch kept" quiet git -C "$guard" show-ref --verify refs/heads/parked-dirty
assert "still on the switch-blocked branch" \
  test "$(git -C "$guard" symbolic-ref --short HEAD)" = parked-dirty
assert "switch failure reported" \
  quiet grep "skipped (cannot switch to $branch" <<<"$out_swfail"
assert "  … printed as failure" printed_as failure "skipped (cannot switch to $branch"

# A branch that conflicts with the default branch is not redundant: the
# merge-tree probe must answer "keep", locally and on origin.
git -C "$guard" switch -qc conflicted --no-track "origin/$branch"
echo mine > "$guard/sub/inner.txt"
git -C "$guard" commit -qam conflicted-work
git -C "$guard" push -q -u origin conflicted
echo theirs > "$dev/sub/inner.txt"
git -C "$dev" commit -qam conflicting-change
git -C "$dev" push -q origin "HEAD:refs/heads/$branch"
conflict_status=0
quiet sh -c "cd '$guard' && '$TIDY_BASH' '$tidy_dir/git-tidy'" || conflict_status=$?
assert "tidy exits 0 with a conflicting branch" test "$conflict_status" -eq 0
assert "conflicting local branch kept" quiet git -C "$guard" show-ref --verify refs/heads/conflicted
assert "conflicting remote branch kept" \
  quiet grep "refs/heads/conflicted$" <<<"$(git ls-remote --heads "$sandbox/origin.git")"
assert_not "redundant branch deleted once no longer checked out" \
  quiet git -C "$guard" show-ref --verify refs/heads/parked-dirty

# The gone-but-unmerged report is information, not an action: it must
# survive an all-keep configuration.
git -C "$guard" switch -qc gu-keep --no-track "origin/$branch"
echo gk > "$guard/gk.txt"
git -C "$guard" add gk.txt
git -C "$guard" commit -qm gu-keep-work
git -C "$guard" push -q -u origin gu-keep
git -C "$guard" push -q origin --delete gu-keep
git -C "$guard" config tidy.local.branches keep
git -C "$guard" config tidy.local.worktrees keep
gk_status=0
out_gk="$( (cd "$guard" && run_tidy) 2>&1 )" || gk_status=$?
assert "tidy exits 0 under all-keep config" test "$gk_status" -eq 0
assert "gone-unmerged still reported under all-keep config" \
  quiet grep "kept gu-keep (upstream gone)" <<<"$out_gk"
assert "  … printed as attention" printed_as attention "kept gu-keep (upstream gone)"

# keep stays observable for detached folders too: a summary line, and
# unsaved work is reported whatever the configuration.
git -C "$guard" config tidy.local.detachedFolders keep
mkdir -p "$guard/.worktrees/stale-keep"
echo unsaved-thing > "$guard/.worktrees/stale-keep/wip.txt"
mkdir "$guard/.worktrees/stale-clean"
dk_status=0
out_dk="$( (cd "$guard" && run_tidy) 2>&1 )" || dk_status=$?
assert "tidy exits 0 with detachedFolders keep" test "$dk_status" -eq 0
assert "kept detached folders summarized" \
  quiet grep "keeping 2 detached worktree folder(s) (tidy.local.detachedFolders keep)" <<<"$out_dk"
assert "unsaved work reported under detachedFolders keep" \
  quiet grep "kept .*stale-keep (unsaved work, e.g. wip.txt)" <<<"$out_dk"
assert "  … printed as attention" printed_as attention "kept .*stale-keep (unsaved work, e.g. wip.txt)"
assert_not "saved detached folder not flagged under keep" quiet grep "stale-clean" <<<"$out_dk"
assert "kept detached folder untouched" test -f "$guard/.worktrees/stale-keep/wip.txt"

# --- tidy.remote.branches keep leaves a genuinely redundant remote alone -----
rk="$sandbox/rk"
git clone -q "$sandbox/origin.git" "$rk" 2>/dev/null
git -C "$rk" config user.email tidy-test@example.invalid
git -C "$rk" config user.name tidy-test
git -C "$rk" config tidy.remote.branches keep
git -C "$rk" switch -qc rk-merged --no-track "origin/$branch"
echo rk > "$rk/rk.txt"
git -C "$rk" add rk.txt
git -C "$rk" commit -qm rk-work
git -C "$rk" push -q -u origin rk-merged
git -C "$dev" fetch -q origin
quiet git -C "$dev" merge --no-ff -m merge-rk origin/rk-merged
git -C "$dev" push -q origin "HEAD:refs/heads/$branch"
git -C "$rk" switch -q "$branch"
rk_status=0
out_rk="$( (cd "$rk" && run_tidy) 2>&1 )" || rk_status=$?
assert "tidy exits 0 with remote keep" test "$rk_status" -eq 0
assert "remote keep leaves merged remote branch" \
  quiet grep "refs/heads/rk-merged$" <<<"$(git ls-remote --heads "$sandbox/origin.git")"
assert "kept redundant remote branch summarized" \
  quiet grep "keeping 1 redundant remote branch(es) (tidy.remote.branches keep)" <<<"$out_rk"
assert_not "merged local branch still deleted under remote keep" \
  quiet git -C "$rk" show-ref --verify refs/heads/rk-merged

# --- a merged remote branch still being built on locally is left alone ------
au="$sandbox/ahead"
git clone -q "$sandbox/origin.git" "$au" 2>/dev/null
git -C "$au" config user.email tidy-test@example.invalid
git -C "$au" config user.name tidy-test
git -C "$au" switch -qc ahead-work --no-track "origin/$branch"
echo aw > "$au/aw.txt"
git -C "$au" add aw.txt
git -C "$au" commit -qm ahead-work
git -C "$au" push -q -u origin ahead-work
git -C "$dev" fetch -q origin
quiet git -C "$dev" merge --no-ff -m merge-aw origin/ahead-work
git -C "$dev" push -q origin "HEAD:refs/heads/$branch"
# more local work on top, unpushed: the lifecycle isn't over
echo aw2 > "$au/aw2.txt"
git -C "$au" add aw2.txt
git -C "$au" commit -qm ahead-more
git -C "$au" switch -q "$branch"
au_status=0
quiet sh -c "cd '$au' && '$TIDY_BASH' '$tidy_dir/git-tidy'" || au_status=$?
assert "tidy exits 0 with in-use merged remote" test "$au_status" -eq 0
assert "merged remote branch kept while local builds on it" \
  quiet grep "refs/heads/ahead-work$" <<<"$(git ls-remote --heads "$sandbox/origin.git")"
assert "local branch building on merged remote kept" \
  quiet git -C "$au" show-ref --verify refs/heads/ahead-work

# --- a pull collision is reported but does not abort the run ----------------
coll="$sandbox/coll"
git clone -q "$sandbox/origin.git" "$coll" 2>/dev/null
git -C "$coll" config user.email tidy-test@example.invalid
git -C "$coll" config user.name tidy-test
echo local-scratch > "$coll/scratch.txt"
echo upstream > "$dev/scratch.txt"
git -C "$dev" add scratch.txt
git -C "$dev" commit -qm scratch
git -C "$dev" push -q origin "HEAD:refs/heads/$branch"
coll_status=0
out_coll="$( (cd "$coll" && run_tidy) 2>&1 )" || coll_status=$?
assert "tidy exits 0 when the ff-pull collides with an untracked file" test "$coll_status" -eq 0
assert "pull failure reported" quiet grep "pull failed; leaving the checkout as-is" <<<"$out_coll"
assert "  … printed as failure" printed_as failure "pull failed; leaving the checkout as-is"
assert "run completes after pull failure" quiet grep "==> done" <<<"$out_coll"
assert "untracked file preserved" test "$(cat "$coll/scratch.txt")" = local-scratch

# --- the sync-stage switch proceeds while another worktree exists -----------
# tidy.local.branches keep matters: without it the fully-merged parked branch
# counts as redundant and the *cleanup* stage does the switch, so the
# sync-gate path would never execute.
swx="$sandbox/syncwx"
git clone -q "$sandbox/origin.git" "$swx" 2>/dev/null
git -C "$swx" config user.email tidy-test@example.invalid
git -C "$swx" config user.name tidy-test
git -C "$swx" config tidy.local.branches keep
git -C "$swx" worktree add -q "$swx/.worktrees/swx-live" -b swx-live "$branch"
echo sl > "$swx/.worktrees/swx-live/sl.txt"
git -C "$swx/.worktrees/swx-live" add sl.txt
git -C "$swx/.worktrees/swx-live" commit -qm swx-live-work
git -C "$swx" switch -qc swx-parked --no-track "origin/$branch"
swx_status=0
out_swx="$( (cd "$swx" && run_tidy) 2>&1 )" || swx_status=$?
assert "tidy exits 0 in sync-switch fixture" test "$swx_status" -eq 0
assert "sync switch runs despite another worktree" quiet grep -- "==> git switch $branch" <<<"$out_swx"
assert "checkout lands on the default branch" \
  test "$(git -C "$swx" symbolic-ref --short HEAD)" = "$branch"
assert "live worktree untouched by the sync" test -f "$swx/.worktrees/swx-live/sl.txt"
assert "parked branch kept per config" quiet git -C "$swx" show-ref --verify refs/heads/swx-parked

# --- mixed keep configs stay observable: kept items are counted -------------
mixed="$sandbox/mixed"
git clone -q "$sandbox/origin.git" "$mixed" 2>/dev/null
git -C "$mixed" config user.email tidy-test@example.invalid
git -C "$mixed" config user.name tidy-test
git -C "$mixed" config tidy.local.branches keep
git -C "$mixed" worktree add -q "$mixed/.worktrees/mw" -b mw "$branch"
git -C "$mixed" branch -q mb "$branch"
mixed_status=0
out_mixed="$( (cd "$mixed" && run_tidy) 2>&1 )" || mixed_status=$?
assert "tidy exits 0 with branches keep + worktrees delete" test "$mixed_status" -eq 0
assert "worktree removed in mixed config" test ! -e "$mixed/.worktrees/mw"
assert "branches kept in mixed config" quiet git -C "$mixed" show-ref --verify refs/heads/mb
assert "kept branches counted in mixed config" \
  quiet grep "kept 2 branch(es) (tidy.local.branches keep)" <<<"$out_mixed"

git -C "$mixed" config tidy.local.branches delete
git -C "$mixed" config tidy.local.worktrees keep
git -C "$mixed" worktree add -q "$mixed/.worktrees/mw2" -b mw2 "$branch"
mixed2_status=0
out_mixed2="$( (cd "$mixed" && run_tidy) 2>&1 )" || mixed2_status=$?
assert "tidy exits 0 with branches delete + worktrees keep" test "$mixed2_status" -eq 0
assert "worktree kept in reverse mixed config" test -d "$mixed/.worktrees/mw2"
assert_not "unencumbered branch deleted in reverse mixed config" \
  quiet git -C "$mixed" show-ref --verify refs/heads/mb
assert "kept worktrees counted in reverse mixed config" \
  quiet grep "kept 1 worktree(s) (tidy.local.worktrees keep)" <<<"$out_mixed2"

# --- recursive mode: hidden directories (vendored checkouts) not searched ---
tree="$sandbox/tree"
mkdir -p "$tree"
git clone -q "$sandbox/origin.git" "$tree/app" 2>/dev/null
mkdir -p "$tree/app/.terraform/modules"
git init -q "$tree/app/.terraform/modules/vendored"
rec_status=0
out_rec="$("$TIDY_BASH" "$tidy_dir/git-tidy" "$tree" 2>&1)" || rec_status=$?
assert "recursive tidy exits 0" test "$rec_status" -eq 0
assert "recursive tidy visits the plain repo" quiet grep -xF "### $tree/app" <<<"$out_rec"
assert_not "repo under a hidden directory not visited" quiet grep -F vendored <<<"$out_rec"
assert_not "a single repository gets no summary" quiet grep -F "attention" <<<"$out_rec"
assert "a single repository's output ends on its own last line" \
  test "$(tail -n1 <<<"$out_rec")" = "==> done"
assert_not "no color when stdout is not a terminal" quiet grep -F $'\033[' <<<"$out_rec"

# --- several DIRs: each tidied once, plain files skipped, attention summarized
multi="$sandbox/multi"
mkdir -p "$multi"
git clone -q "$sandbox/origin.git" "$multi/a" 2>/dev/null
git clone -q "$sandbox/origin.git" "$multi/b" 2>/dev/null
echo notes > "$multi/readme.txt"
mkdir -p "$multi/b/.worktrees/abandoned"
echo "never committed" > "$multi/b/.worktrees/abandoned/draft.txt"
git -C "$multi/b" worktree add -q "$multi/b/.worktrees/merged-wt" -b merged-wt
echo scratch > "$multi/b/.worktrees/merged-wt/scratch.txt"
multi_status=0
out_multi="$("$TIDY_BASH" "$tidy_dir/git-tidy" "$multi"/* "$multi/a" 2>&1)" || multi_status=$?
assert "multi-DIR tidy exits 0" test "$multi_status" -eq 0
assert "multi-DIR summary on a clean run" \
  quiet grep -F "nothing needs attention in 2 repositories" \
  < <("$TIDY_BASH" "$tidy_dir/git-tidy" "$multi/a" "$tree" 2>&1)
assert "multi-DIR tidy visits each repo once" \
  test "$(sed "/^==> needs attention/q" <<<"$out_multi" | grep -cE "^### $multi/(a|b)\$")" -eq 2
assert "multi-DIR summary counts repos needing attention" \
  quiet grep -F "needs attention in 1 of 2 repositories" <<<"$out_multi"
assert "multi-DIR summary lists the repo's item under it" \
  quiet grep "abandoned (unsaved work" < <(sed -n "/^==> needs attention/,\$p" <<<"$out_multi" | grep -A2 -xF "### $multi/b")
assert "multi-DIR summary repeats the unsaved-work line" \
  test "$(grep -c "skipped .*abandoned (unsaved work, e.g. draft.txt)" <<<"$out_multi")" -eq 2
assert "multi-DIR summary names the branch an indented line sits under" \
  quiet grep -x "  merged-wt: skipped (worktree .*/merged-wt has uncommitted changes, e.g. scratch.txt)" <<<"$out_multi"

missing_status=0
out_missing="$("$TIDY_BASH" "$tidy_dir/git-tidy" "$multi/a" "$sandbox/nope" 2>&1)" || missing_status=$?
assert "a missing DIR fails the run" test "$missing_status" -eq 1
assert "a missing DIR is named" quiet grep -F "no such directory: $sandbox/nope" <<<"$out_missing"
assert "the other DIRs still run" quiet grep -xF "### $multi/a" <<<"$out_missing"
assert "a missing DIR is in the closing summary" \
  quiet grep -xF "no such directory: $sandbox/nope" <<<"$out_missing"

# --- no default branch: the skipped cleanup is reported, not silent ----------
fresh="$sandbox/fresh-tree/fresh"
git init -q "$fresh"
fresh_status=0
out_fresh="$( (cd "$fresh" && run_tidy) 2>&1 )" || fresh_status=$?
assert "tidy exits 0 in a repo with no commits" test "$fresh_status" -eq 0
assert "no default branch reported" \
  quiet grep -F "==> skipping branch cleanup and sync (no default branch:" <<<"$out_fresh"
out_fresh_multi="$("$TIDY_BASH" "$tidy_dir/git-tidy" "$sandbox/fresh-tree" "$tree" 2>&1)" || true
assert "no default branch lands in the attention summary" \
  quiet grep -xF "  skipping branch cleanup and sync (no default branch: origin/HEAD is unset and there is no local main or master)" \
  < <(sed -n "/^==> needs attention/,\$p" <<<"$out_fresh_multi")

# --- an unusual sync blocker lands in the summary; work in progress doesn't -
held="$sandbox/held-tree/held"
git clone -q "$sandbox/origin.git" "$held" 2>/dev/null
git -C "$held" switch -qc parked
git -C "$held" worktree add -q "$held/.worktrees/default-wt" "$branch"
out_held="$("$TIDY_BASH" "$tidy_dir/git-tidy" "$sandbox/held-tree" "$tree" 2>&1)" || true
assert "default branch held elsewhere lands in the attention summary" \
  quiet grep -x "  skipping sync to $branch (on parked: $branch checked out at .*default-wt)" \
  < <(sed -n "/^==> needs attention/,\$p" <<<"$out_held")
git -C "$held" worktree remove "$held/.worktrees/default-wt"
git -C "$held" commit -q --allow-empty -m wip
out_wip="$("$TIDY_BASH" "$tidy_dir/git-tidy" "$sandbox/held-tree" "$tree" 2>&1)" || true
assert "unpushed work in progress needs no attention" \
  quiet grep -F "nothing needs attention in 2 repositories" <<<"$out_wip"

# --- color: color.tidy=always colors attention yellow even when piped --------
out_color="$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=color.tidy GIT_CONFIG_VALUE_0=always \
  "$TIDY_BASH" "$tidy_dir/git-tidy" "$multi/b" 2>&1)" || true
assert "attention line colored yellow" \
  quiet grep -F $'\033[33m  skip' <<<"$out_color"
assert "headings bold" quiet grep -F $'\033[1m==> git gc' <<<"$out_color"

# --- outside any repo: point at the multi-DIR form --------------------------
nonrepo_status=0
out_nonrepo="$( (cd "$multi" && run_tidy) 2>&1 )" || nonrepo_status=$?
assert "tidy outside a repo exits 1" test "$nonrepo_status" -eq 1
assert "tidy outside a repo suggests git tidy *" \
  quiet grep -xF "  git tidy *" <<<"$out_nonrepo"
assert "tidy outside a repo names the directory" \
  quiet grep -x "git-tidy: /.*/multi is not a git repository." <<<"$out_nonrepo"

# --- a detached HEAD is someone's arrangement: sync leaves it alone ----------
det="$sandbox/det"
git clone -q "$sandbox/origin.git" "$det" 2>/dev/null
git -C "$det" switch -q --detach
det_status=0
out_det="$( (cd "$det" && run_tidy) 2>&1 )" || det_status=$?
assert "tidy exits 0 on detached HEAD" test "$det_status" -eq 0
assert "detached HEAD sync skip reported" \
  quiet grep "skipping sync to $branch (detached HEAD)" <<<"$out_det"
assert "  … printed as plain" printed_as plain "skipping sync to $branch (detached HEAD)"
assert_not "still detached after tidy" quiet git -C "$det" symbolic-ref -q HEAD

# --- remote-less repo: redundant means contained in the local default branch -
solo="$sandbox/solo"
git init -q -b main "$solo"
git -C "$solo" config user.email tidy-test@example.invalid
git -C "$solo" config user.name tidy-test
echo a > "$solo/a.txt"
git -C "$solo" add a.txt
git -C "$solo" commit -qm initial
git -C "$solo" branch -q done-work
git -C "$solo" switch -qc active
echo b > "$solo/b.txt"
git -C "$solo" add b.txt
git -C "$solo" commit -qm active-work
git -C "$solo" switch -q main
solo_status=0
out_solo="$( (cd "$solo" && run_tidy) 2>&1 )" || solo_status=$?
assert "tidy exits 0 in remote-less repo" test "$solo_status" -eq 0
assert_not "contained branch deleted in remote-less repo" \
  quiet git -C "$solo" show-ref --verify refs/heads/done-work
assert "branch with unique work kept in remote-less repo" \
  quiet git -C "$solo" show-ref --verify refs/heads/active
assert "sync skip reported without origin" \
  quiet grep "skipping sync to main (cannot compare HEAD to origin/main)" <<<"$out_solo"
assert "  … printed as plain" printed_as plain "skipping sync to main (cannot compare HEAD to origin/main)"
out_solo_multi="$("$TIDY_BASH" "$tidy_dir/git-tidy" "$solo" "$tree" 2>&1)" || true
assert "a repo without origin needs no attention for its sync skip" \
  quiet grep -F "nothing needs attention in 2 repositories" <<<"$out_solo_multi"

# --- GitHub PR lookup vouches for conflict-stranded squash-merged branches ---
ghx="$sandbox/ghx"
git clone -q "$sandbox/origin.git" "$ghx" 2>/dev/null
git -C "$ghx" config user.email tidy-test@example.invalid
git -C "$ghx" config user.name tidy-test
# The availability gate requires a github.com origin: point the remote URL
# at github.com and rewrite the actual transport back to the sandbox.
git -C "$ghx" remote set-url origin https://github.com/tidy-test/sandbox.git
git -C "$ghx" config url."$sandbox/origin.git".insteadOf https://github.com/tidy-test/sandbox.git

# patch-open: a patch match is evidence of a landing, but an open PR holding
# the same tip keeps the branch live.
git -C "$ghx" switch -qc patch-open --no-track "origin/$branch"
echo patch-open > "$ghx/patch-open.txt"
git -C "$ghx" add patch-open.txt
git -C "$ghx" commit -qm patch-open-work
git -C "$ghx" push -q -u origin patch-open
git -C "$dev" fetch -q origin
quiet git -C "$dev" merge --squash origin/patch-open
git -C "$dev" commit -qm "patch-open (#81)"
git -C "$dev" push -q origin "HEAD:refs/heads/$branch"

# tree-open: the default branch replays two commits separately, so the
# combined patch only matches through tree equality; its open PR protects it.
git -C "$ghx" fetch -q origin
git -C "$ghx" switch -qc tree-open --no-track "origin/$branch"
echo tree-one > "$ghx/tree-one.txt"
git -C "$ghx" add tree-one.txt
git -C "$ghx" commit -qm tree-open-one
echo tree-two > "$ghx/tree-two.txt"
git -C "$ghx" add tree-two.txt
git -C "$ghx" commit -qm tree-open-two
git -C "$ghx" push -q -u origin tree-open
git -C "$dev" fetch -q origin
echo tree-one > "$dev/tree-one.txt"
git -C "$dev" add tree-one.txt
git -C "$dev" commit -qm tree-open-one-landed
echo tree-two > "$dev/tree-two.txt"
git -C "$dev" add tree-two.txt
git -C "$dev" commit -qm tree-open-two-landed
git -C "$dev" push -q origin "HEAD:refs/heads/$branch"
git -C "$dev" push -q origin --delete patch-open tree-open
git -C "$ghx" fetch -q --prune origin

# ghx-clean: merge-time edits remove the branch's patch, but merging it is
# clean and changes the tree. The merged PR must still account for the tip.
git -C "$ghx" switch -q "$branch"
git -C "$ghx" switch -qc ghx-clean --no-track "origin/$branch"
echo branch-work > "$ghx/fallback.txt"
git -C "$ghx" add fallback.txt
git -C "$ghx" commit -qm ghx-clean-work
git -C "$ghx" push -q -u origin ghx-clean
clean_oid="$(git -C "$ghx" rev-parse HEAD)"
git -C "$dev" fetch -q origin
quiet git -C "$dev" merge --squash origin/ghx-clean
git -C "$dev" rm -q -f fallback.txt
echo merge-time-edit > "$dev/merge-time-edit.txt"
git -C "$dev" add merge-time-edit.txt
git -C "$dev" commit -qm "ghx-clean (#83)"
git -C "$dev" push -q origin "HEAD:refs/heads/$branch"
git -C "$dev" push -q origin --delete ghx-clean
git -C "$ghx" fetch -q --prune origin

# ghx-squashed: pushed, squash-merged, then its territory rewritten on the
# default branch — the content probe conflicts, only the PR lookup can vouch
git -C "$ghx" switch -qc ghx-squashed --no-track "origin/$branch"
echo first > "$ghx/ghx.txt"
git -C "$ghx" add ghx.txt
git -C "$ghx" commit -qm ghx-squashed-work
git -C "$ghx" push -q -u origin ghx-squashed
git -C "$dev" fetch -q origin
quiet git -C "$dev" merge --squash origin/ghx-squashed
echo second >> "$dev/ghx.txt"
git -C "$dev" add ghx.txt
git -C "$dev" commit -qm "ghx-squashed (#77)"
echo third > "$dev/ghx.txt"
git -C "$dev" commit -qam ghx-rewrite
git -C "$dev" push -q origin "HEAD:refs/heads/$branch"

# ghx-live: conflicts the same way but no merged PR — must be kept
git -C "$ghx" switch -qc ghx-live --no-track "origin/$branch"
echo mine > "$ghx/ghx.txt"
git -C "$ghx" add ghx.txt
git -C "$ghx" commit -qm ghx-live-work
git -C "$ghx" push -q -u origin ghx-live
git -C "$ghx" switch -q "$branch"

# ghx-interior: a local branch one commit behind the head of a merged PR —
# the head moved on from another clone before the squash merge, and the
# default branch then rewrote the territory. The tip is an interior commit
# of the PR, so only the ancestry-confirmed lookup can vouch.
git -C "$ghx" switch -qc ghx-interior --no-track "origin/$branch"
echo first > "$ghx/interior.txt"
git -C "$ghx" add interior.txt
git -C "$ghx" commit -qm ghx-interior-work
echo second > "$ghx/interior.txt"
git -C "$ghx" commit -qam ghx-interior-moved-on
git -C "$ghx" push -q origin HEAD:refs/heads/ghx-interior-head
int_head="$(git -C "$ghx" rev-parse HEAD)"
git -C "$ghx" switch -q "$branch"
git -C "$ghx" branch -qf ghx-interior "$int_head~1"
git -C "$dev" fetch -q origin
quiet git -C "$dev" merge --squash origin/ghx-interior-head
git -C "$dev" commit -qm "ghx-interior (#78)"
echo third > "$dev/interior.txt"
git -C "$dev" commit -qam ghx-interior-rewrite
git -C "$dev" push -q origin "HEAD:refs/heads/$branch" ":refs/heads/ghx-interior-head"
git -C "$ghx" fetch -q --prune origin

# ghx-feeder: conflicts like ghx-live and sits in a merged PR's history,
# but also heads an open PR of its own — live work, so it must be kept.
git -C "$ghx" switch -qc ghx-feeder --no-track ghx-live~1
echo feeder > "$ghx/ghx.txt"
git -C "$ghx" add ghx.txt
git -C "$ghx" commit -qm ghx-feeder-work
git -C "$ghx" switch -q "$branch"

# ghx-onward: new work on top of the merged PR #77's head — the head is in
# the tip's history, not the other way round, so it must be kept.
git -C "$ghx" switch -qc ghx-onward --no-track ghx-squashed
echo onward > "$ghx/onward.txt"
git -C "$ghx" add onward.txt
git -C "$ghx" commit -qm ghx-onward-work
git -C "$ghx" switch -q "$branch"

# ghx-feeder and ghx-onward track upstreams that are gone, so both land in
# the kept report: the line names the open PR ghx-feeder heads, and stays
# plain for ghx-onward, which heads none.
for gone in ghx-feeder ghx-onward; do
  git -C "$ghx" config "branch.$gone.remote" origin
  git -C "$ghx" config "branch.$gone.merge" "refs/heads/$gone"
done

# mislabeled: a local branch fetched under a name of the user's own choosing
# (e.g. `git fetch origin pull/77/head:mislabeled`), pointing at the merged
# PR's head — whose head ref was "ghx-squashed". The old name-based vouch
# (`gh pr list --head mislabeled`) never matched it; the commit-keyed lookup
# recognizes it by tip and deletes it like any other merged branch.
git -C "$ghx" branch mislabeled ghx-squashed

# Fake gh: auth always succeeds; the API is emulated as the post---jq
# output, keyed by the endpoint path, which names origin's project.
# commits/<oid>/pulls answers one "url<US>head-sha<US>state" line per PR
# associated with the commit; compare/<base>...<head> answers the
# comparison's status. Every
# conflicting fixture is associated with a merged PR, so only the checks
# under test tell them apart: ghx-live is not in PR #77's history
# (diverged), ghx-onward is ahead of it (behind), and ghx-feeder heads an
# open PR. Anything unlisted is associated with no PR.
sq_oid="$(git -C "$ghx" rev-parse refs/heads/ghx-squashed)"
patch_oid="$(git -C "$ghx" rev-parse refs/heads/patch-open)"
tree_oid="$(git -C "$ghx" rev-parse refs/heads/tree-open)"
int_oid="$(git -C "$ghx" rev-parse refs/heads/ghx-interior)"
live_oid="$(git -C "$ghx" rev-parse refs/heads/ghx-live)"
feeder_oid="$(git -C "$ghx" rev-parse refs/heads/ghx-feeder)"
onward_oid="$(git -C "$ghx" rev-parse refs/heads/ghx-onward)"
pr77="https://github.com/tidy-test/sandbox/pull/77"
pr78="https://github.com/tidy-test/sandbox/pull/78"
pr80="https://github.com/tidy-test/sandbox/pull/80"
pr81="https://github.com/tidy-test/sandbox/pull/81"
pr82="https://github.com/tidy-test/sandbox/pull/82"
pr83="https://github.com/tidy-test/sandbox/pull/83"
mkdir -p "$sandbox/ghstub"
cat > "$sandbox/ghstub/gh" <<STUB
#!/bin/sh
[ "\$1" = "auth" ] && exit 0
[ "\$1" = "api" ] || exit 0
pr() { printf '%s\037%s\037%s\n' "\$1" "\$2" "\$3"; }
for a in "\$@"; do
  case "\$a" in
    repos/tidy-test/sandbox/commits/$patch_oid/pulls) pr $pr81 $patch_oid open ;;
    repos/tidy-test/sandbox/commits/$tree_oid/pulls) pr $pr82 $tree_oid open ;;
    repos/tidy-test/sandbox/commits/$clean_oid/pulls) pr $pr83 $clean_oid merged ;;
    repos/tidy-test/sandbox/commits/$sq_oid/pulls) pr $pr77 $sq_oid merged ;;
    repos/tidy-test/sandbox/commits/$int_oid/pulls) pr $pr78 $int_head merged ;;
    repos/tidy-test/sandbox/commits/$live_oid/pulls) pr $pr77 $sq_oid merged ;;
    repos/tidy-test/sandbox/commits/$feeder_oid/pulls) pr $pr80 $feeder_oid open; pr $pr78 $int_head merged ;;
    repos/tidy-test/sandbox/commits/$onward_oid/pulls) pr $pr77 $sq_oid merged ;;
    repos/tidy-test/sandbox/compare/$int_oid...$int_head) echo ahead ;;
    repos/tidy-test/sandbox/compare/$feeder_oid...$int_head) echo ahead ;;
    repos/tidy-test/sandbox/compare/$live_oid...$sq_oid) echo diverged ;;
    repos/tidy-test/sandbox/compare/$onward_oid...$sq_oid) echo behind ;;
  esac
done
STUB
chmod +x "$sandbox/ghstub/gh"

# Unauthenticated gh: the gate closes silently and the branch is kept.
mkdir -p "$sandbox/ghstub-noauth"
printf '#!/bin/sh\nexit 1\n' > "$sandbox/ghstub-noauth/gh"
chmod +x "$sandbox/ghstub-noauth/gh"
ghx_noauth_status=0
ghx_noauth="$sandbox/ghx-noauth"
git clone -q "$sandbox/origin.git" "$ghx_noauth" 2>/dev/null
git -C "$ghx_noauth" config user.email tidy-test@example.invalid
git -C "$ghx_noauth" config user.name tidy-test
git -C "$ghx_noauth" remote set-url origin https://github.com/tidy-test/sandbox.git
git -C "$ghx_noauth" config url."$sandbox/origin.git".insteadOf https://github.com/tidy-test/sandbox.git
git -C "$ghx_noauth" switch -qc ghx-squashed --track origin/ghx-squashed
git -C "$ghx_noauth" switch -q "$branch"
quiet sh -c "cd '$ghx_noauth' && PATH='$sandbox/ghstub-noauth':\$PATH '$TIDY_BASH' '$tidy_dir/git-tidy'" || ghx_noauth_status=$?
assert "tidy exits 0 with unauthenticated gh" test "$ghx_noauth_status" -eq 0
assert "conflicted branch kept when gh auth fails" \
  quiet git -C "$ghx_noauth" show-ref --verify refs/heads/ghx-squashed

# Lookup on (default auto): the merged PR vouches; the impostor stays.
ghx_status=0
out_ghx="$( (cd "$ghx" && PATH="$sandbox/ghstub:$PATH" run_tidy) 2>&1 )" || ghx_status=$?
assert "tidy exits 0 with PR lookup" test "$ghx_status" -eq 0
assert "conflicted merged remote branch deleted with citation" \
  quiet grep "deleted origin/ghx-squashed (merged as https://github.com/tidy-test/sandbox/pull/77)" <<<"$out_ghx"
assert "conflicted merged local branch deleted with citation" \
  quiet grep "deleted branch (merged as https://github.com/tidy-test/sandbox/pull/77)" <<<"$out_ghx"
assert "clean tree-changing merge with edited squash deleted by merged PR" \
  quiet grep "deleted branch (merged as $pr83)" <<<"$out_ghx"
assert_not "merged branch deleted regardless of local name" \
  quiet git -C "$ghx" show-ref --verify refs/heads/mislabeled
assert_not "merged remote branch gone from origin" \
  quiet grep "refs/heads/ghx-squashed$" <<<"$(git ls-remote --heads "$sandbox/origin.git")"
assert "conflicted unmerged remote branch kept" \
  quiet grep "refs/heads/ghx-live$" <<<"$(git ls-remote --heads "$sandbox/origin.git")"
assert "conflicted unmerged local branch kept" \
  quiet git -C "$ghx" show-ref --verify refs/heads/ghx-live
assert "interior commit of a merged PR deleted with citation" \
  quiet grep "deleted branch (merged as https://github.com/tidy-test/sandbox/pull/78)" <<<"$out_ghx"
assert_not "branch behind a merged PR's head deleted" \
  quiet git -C "$ghx" show-ref --verify refs/heads/ghx-interior
assert "branch heading an open PR kept though a merged PR holds it" \
  quiet git -C "$ghx" show-ref --verify refs/heads/ghx-feeder
assert "patch-matched branch heading an open PR kept" \
  quiet git -C "$ghx" show-ref --verify refs/heads/patch-open
assert "patch-matched gone-upstream branch names its open PR" \
  quiet grep -F "kept patch-open (upstream gone; heads open PR $pr81)" <<<"$out_ghx"
assert "tree-equal branch heading an open PR kept" \
  quiet git -C "$ghx" show-ref --verify refs/heads/tree-open
assert "tree-equal gone-upstream branch names its open PR" \
  quiet grep -F "kept tree-open (upstream gone; heads open PR $pr82)" <<<"$out_ghx"
assert "kept gone-upstream branch names the open PR it heads" \
  quiet grep -F "kept ghx-feeder (upstream gone; heads open PR $pr80)" <<<"$out_ghx"
assert "  … printed as plain" printed_as plain "kept ghx-feeder"
assert "kept gone-upstream branch with no open PR keeps the plain line" \
  quiet grep -Fx "  kept ghx-onward (upstream gone)" <<<"$out_ghx"
assert "  … printed as attention" printed_as attention "kept ghx-onward (upstream gone)"
assert "branch with work on top of a merged PR's head kept" \
  quiet git -C "$ghx" show-ref --verify refs/heads/ghx-onward

# The integration test above stubs gh with the post---jq output, so the
# lookup's actual --jq never runs there. Exercise it directly against raw
# JSON shaped like the commits/{oid}/pulls response. Keep this filter in
# sync with github_tip_prs in ../git-tidy. (gh embeds a jq-compatible
# engine; system jq validates the same expression.)
if command -v jq >/dev/null 2>&1; then
  jq_filter='.[] | [.html_url, (.head.sha // ""), (if .merged_at != null then "merged" else .state end)] | join("\u001f")'
  jq_out="$(printf '%s' '[
    {"merged_at": null, "state": "open", "head": {"sha": "feedface"}, "html_url": "https://x/open"},
    {"merged_at": null, "state": "closed", "head": {"sha": "cafef00d"}, "html_url": "https://x/closed"},
    {"merged_at": "2026-01-01T00:00:00Z", "state": "closed", "head": {"sha": "deadbeef"}, "html_url": "https://x/merged"},
    {"merged_at": "2026-02-02T00:00:00Z", "state": "closed", "head": {"sha": null}, "html_url": "https://x/headless"}
  ]' | jq -r "$jq_filter")"
  assert "lookup jq lists each PR's URL, head and open/closed/merged state" \
    test "$jq_out" = "$(printf 'https://x/open\037feedface\037open\nhttps://x/closed\037cafef00d\037closed\nhttps://x/merged\037deadbeef\037merged\nhttps://x/headless\037\037merged')"
else
  echo "skip: lookup jq-filter test (jq not installed)"
fi

# --- GitHub PRs closed unmerged: abandoned work the forge keeps ---------------
git init -q --bare "$sandbox/abn-origin.git"
git -C "$dev" push -q "$sandbox/abn-origin.git" "refs/remotes/origin/$branch:refs/heads/$branch"
git -C "$sandbox/abn-origin.git" symbolic-ref HEAD "refs/heads/$branch"
abn="$sandbox/abn"
git clone -q "$sandbox/abn-origin.git" "$abn" 2>/dev/null
git -C "$abn" config user.email tidy-test@example.invalid
git -C "$abn" config user.name tidy-test
git -C "$abn" remote set-url origin https://github.com/tidy-test/sandbox.git
git -C "$abn" config url."$sandbox/abn-origin.git".insteadOf https://github.com/tidy-test/sandbox.git

# Each branch is pushed and heads a PR, whose ref GitHub keeps:
#   dropped    closed; checked out in a worktree
#   dirty      closed; its worktree has uncommitted changes
#   gone       closed, and its branch on origin already deleted
#   ahead      closed, with a commit made since
#   on-stack   closed, but into another branch than the default
#   parent     closed, but an open PR builds on it
#   same-tip   closed, but an open PR has the same head
#   unanswered closed, but the lookup of PRs building on it fails
#   theirs     closed; no local branch tracks it
abn_number=100
for name in dropped dirty gone ahead on-stack parent same-tip unanswered theirs; do
  abn_number=$((abn_number + 1))
  git -C "$abn" worktree add -q "$abn/.worktrees/$name" -b "$name" --no-track "origin/$branch"
  echo "$name" > "$abn/.worktrees/$name/abn-$name.txt"
  git -C "$abn/.worktrees/$name" add "abn-$name.txt"
  git -C "$abn/.worktrees/$name" commit -qm "$name"
  git -C "$abn/.worktrees/$name" push -q -u origin "$name" "HEAD:refs/pull/$abn_number/head"
done
echo more > "$abn/.worktrees/ahead/more.txt"
git -C "$abn/.worktrees/ahead" add more.txt
git -C "$abn/.worktrees/ahead" commit -qm more
echo unsaved > "$abn/.worktrees/dirty/unsaved.txt"
git -C "$abn" push -q origin --delete gone
git -C "$abn" worktree remove "$abn/.worktrees/theirs"
git -C "$abn" branch -qD theirs
git -C "$abn" config tidy.remote.branchScope all
same_tip_oid="$(git -C "$abn" rev-parse same-tip)"
dropped_oid="$(git -C "$abn" rev-parse dropped)"

# Fake gh, answering as after --jq: pulls/<n> with "url<US>state<US>merged
# at<US>base<US>head", and pulls with the number of open PRs into base=<name>.
mkdir -p "$sandbox/abnstub"
cat > "$sandbox/abnstub/gh" <<STUB
#!/bin/sh
[ "\$1" = "auth" ] && exit 0
pr() { printf 'https://github.com/tidy-test/sandbox/pull/%s\037closed\037\037%s\037%s\n' "\$1" "\$2" "\$3"; }
for a in "\$@"; do
  case "\$a" in
    repos/tidy-test/sandbox/commits/$same_tip_oid/pulls)
      printf 'https://github.com/tidy-test/sandbox/pull/120\037%s\037open\n' $same_tip_oid ;;
    repos/tidy-test/sandbox/pulls/101) pr 101 $branch dropped ;;
    repos/tidy-test/sandbox/pulls/102) pr 102 $branch dirty ;;
    repos/tidy-test/sandbox/pulls/103) pr 103 $branch gone ;;
    repos/tidy-test/sandbox/pulls/104) pr 104 $branch ahead ;;
    repos/tidy-test/sandbox/pulls/105) pr 105 parent on-stack ;;
    repos/tidy-test/sandbox/pulls/106) pr 106 $branch parent ;;
    repos/tidy-test/sandbox/pulls/107) pr 107 $branch same-tip ;;
    repos/tidy-test/sandbox/pulls/108) pr 108 $branch unanswered ;;
    repos/tidy-test/sandbox/pulls/109) pr 109 $branch theirs ;;
    base=parent) echo 1 ;;
    base=unanswered) exit 1 ;;
    base=*) echo 0 ;;
  esac
done
STUB
chmod +x "$sandbox/abnstub/gh"

abn_status=0
out_abn="$( (cd "$abn" && PATH="$sandbox/abnstub:$PATH" run_tidy) 2>&1 )" || abn_status=$?
abn_heads="$(git ls-remote --heads "$sandbox/abn-origin.git")"
assert "tidy exits 0 with closed PRs" test "$abn_status" -eq 0
assert "closed PR's remote branch deleted with citation" \
  quiet grep -F "deleted origin/dropped (closed unmerged: https://github.com/tidy-test/sandbox/pull/101)" <<<"$out_abn"
assert_not "  … gone from origin" quiet grep "refs/heads/dropped$" <<<"$abn_heads"
assert "closed PR's local branch deleted with citation" \
  quiet grep -F "deleted branch (closed unmerged: https://github.com/tidy-test/sandbox/pull/101)" <<<"$out_abn"
assert_not "  … and its worktree removed" test -e "$abn/.worktrees/dropped"
quiet git -C "$abn" fetch origin pull/101/head:restored
assert "  … and its commits can be fetched back" \
  test "$(git -C "$abn" rev-parse restored)" = "$dropped_oid"
assert_not "closed PR's branch deleted when its upstream is already gone" \
  quiet git -C "$abn" show-ref --verify refs/heads/gone
assert "closed PR's worktree with uncommitted changes kept" \
  test -e "$abn/.worktrees/dirty/unsaved.txt"
for name in dirty ahead on-stack parent same-tip unanswered; do
  assert "closed PR's branch kept: $name" quiet git -C "$abn" show-ref --verify "refs/heads/$name"
done
for name in ahead on-stack parent same-tip unanswered theirs; do
  assert "closed PR's remote branch kept: $name" quiet grep "refs/heads/$name$" <<<"$abn_heads"
done

# --- GitLab MR lookup: the same evidence through glab on a gitlab.com origin -
# A separate origin keeps these squash merges off the shared default branch.
git init -q --bare "$sandbox/glx-origin.git"
git -C "$dev" push -q "$sandbox/glx-origin.git" "refs/heads/$branch:refs/heads/$branch"
glx_dev="$sandbox/glx-dev"
git clone -q "$sandbox/glx-origin.git" "$glx_dev" 2>/dev/null
glx="$sandbox/glx"
git clone -q "$sandbox/glx-origin.git" "$glx" 2>/dev/null
# The availability gate requires a gitlab.com origin: point the remote URL
# at gitlab.com, with a port the project path must not take in, and rewrite
# the actual transport back to the sandbox.
git -C "$glx" remote set-url origin ssh://git@gitlab.com:22/tidy-test/sandbox.git
git -C "$glx" config url."$sandbox/glx-origin.git".insteadOf ssh://git@gitlab.com:22/tidy-test/sandbox.git

# glx-patch-open: squash-merged as is, so its patch matches, but an open MR
# holding the same tip keeps it live.
git -C "$glx" switch -qc glx-patch-open --no-track "origin/$branch"
echo patch-open > "$glx/glx-patch-open.txt"
git -C "$glx" add glx-patch-open.txt
git -C "$glx" commit -qm glx-patch-open-work
git -C "$glx" push -q -u origin glx-patch-open
git -C "$glx_dev" fetch -q origin
quiet git -C "$glx_dev" merge --squash origin/glx-patch-open
git -C "$glx_dev" commit -qm "glx-patch-open (!81)"
git -C "$glx_dev" push -q origin "HEAD:refs/heads/$branch"

# glx-tree-open: the default branch replays two commits separately, so only
# tree equality matches; its open MR protects it.
git -C "$glx" fetch -q origin
git -C "$glx" switch -qc glx-tree-open --no-track "origin/$branch"
echo tree-one > "$glx/glx-tree-one.txt"
git -C "$glx" add glx-tree-one.txt
git -C "$glx" commit -qm glx-tree-open-one
echo tree-two > "$glx/glx-tree-two.txt"
git -C "$glx" add glx-tree-two.txt
git -C "$glx" commit -qm glx-tree-open-two
git -C "$glx" push -q -u origin glx-tree-open
git -C "$glx_dev" fetch -q origin
echo tree-one > "$glx_dev/glx-tree-one.txt"
git -C "$glx_dev" add glx-tree-one.txt
git -C "$glx_dev" commit -qm glx-tree-open-one-landed
echo tree-two > "$glx_dev/glx-tree-two.txt"
git -C "$glx_dev" add glx-tree-two.txt
git -C "$glx_dev" commit -qm glx-tree-open-two-landed
git -C "$glx_dev" push -q origin "HEAD:refs/heads/$branch"
git -C "$glx_dev" push -q origin --delete glx-patch-open glx-tree-open
git -C "$glx" fetch -q --prune origin

# glx-squashed: squash-merged with edits, then its territory rewritten — only
# the MR lookup can vouch.
git -C "$glx" switch -qc glx-squashed --no-track "origin/$branch"
echo first > "$glx/glx.txt"
git -C "$glx" add glx.txt
git -C "$glx" commit -qm glx-squashed-work
git -C "$glx" push -q -u origin glx-squashed
git -C "$glx_dev" fetch -q origin
quiet git -C "$glx_dev" merge --squash origin/glx-squashed
echo second >> "$glx_dev/glx.txt"
git -C "$glx_dev" add glx.txt
git -C "$glx_dev" commit -qm "glx-squashed (!77)"
echo third > "$glx_dev/glx.txt"
git -C "$glx_dev" commit -qam glx-rewrite
git -C "$glx_dev" push -q origin "HEAD:refs/heads/$branch"

# glx-live: conflicts the same way; the merged MR it is associated with does
# not hold its tip, so it is kept.
git -C "$glx" switch -qc glx-live --no-track "origin/$branch"
echo mine > "$glx/glx.txt"
git -C "$glx" add glx.txt
git -C "$glx" commit -qm glx-live-work
git -C "$glx" push -q -u origin glx-live
git -C "$glx" switch -q "$branch"

# glx-interior: one commit behind the head of a merged MR.
git -C "$glx" switch -qc glx-interior --no-track "origin/$branch"
echo first > "$glx/glx-interior.txt"
git -C "$glx" add glx-interior.txt
git -C "$glx" commit -qm glx-interior-work
echo second > "$glx/glx-interior.txt"
git -C "$glx" commit -qam glx-interior-moved-on
git -C "$glx" push -q origin HEAD:refs/heads/glx-interior-head
glx_int_head="$(git -C "$glx" rev-parse HEAD)"
git -C "$glx" switch -q "$branch"
git -C "$glx" branch -qf glx-interior "$glx_int_head~1"
git -C "$glx_dev" fetch -q origin
quiet git -C "$glx_dev" merge --squash origin/glx-interior-head
git -C "$glx_dev" commit -qm "glx-interior (!78)"
echo third > "$glx_dev/glx-interior.txt"
git -C "$glx_dev" commit -qam glx-interior-rewrite
git -C "$glx_dev" push -q origin "HEAD:refs/heads/$branch" ":refs/heads/glx-interior-head"
git -C "$glx" fetch -q --prune origin

# glx-feeder: in a merged MR's history, but heads an open MR of its own.
git -C "$glx" switch -qc glx-feeder --no-track glx-live~1
echo feeder > "$glx/glx.txt"
git -C "$glx" add glx.txt
git -C "$glx" commit -qm glx-feeder-work
git -C "$glx" switch -q "$branch"
git -C "$glx" config branch.glx-feeder.remote origin
git -C "$glx" config branch.glx-feeder.merge refs/heads/glx-feeder

# Fake glab: auth always succeeds; the API is emulated as the post---jq
# output, keyed by the endpoint path, which names origin's project.
# commits/<oid>/merge_requests answers one "url<US>head-sha<US>state" line
# per MR; merge_base answers the base's id. Anything unlisted is associated
# with no MR.
glx_patch_oid="$(git -C "$glx" rev-parse refs/heads/glx-patch-open)"
glx_tree_oid="$(git -C "$glx" rev-parse refs/heads/glx-tree-open)"
glx_sq_oid="$(git -C "$glx" rev-parse refs/heads/glx-squashed)"
glx_live_oid="$(git -C "$glx" rev-parse refs/heads/glx-live)"
glx_int_oid="$(git -C "$glx" rev-parse refs/heads/glx-interior)"
glx_feeder_oid="$(git -C "$glx" rev-parse refs/heads/glx-feeder)"
glx_live_base="$(git -C "$glx" merge-base glx-live glx-squashed)"
mr77="https://gitlab.com/tidy-test/sandbox/-/merge_requests/77"
mr78="https://gitlab.com/tidy-test/sandbox/-/merge_requests/78"
mr80="https://gitlab.com/tidy-test/sandbox/-/merge_requests/80"
mr81="https://gitlab.com/tidy-test/sandbox/-/merge_requests/81"
mr82="https://gitlab.com/tidy-test/sandbox/-/merge_requests/82"
mkdir -p "$sandbox/glabstub"
cat > "$sandbox/glabstub/glab" <<STUB
#!/bin/sh
echo "\$*" >>"$sandbox/glab.log"
[ "\$1" = "auth" ] && exit 0
[ "\$1" = "api" ] || exit 0
mr() { printf '%s\037%s\037%s\n' "\$1" "\$2" "\$3"; }
for a in "\$@"; do
  case "\$a" in
    projects/tidy-test%2Fsandbox/repository/commits/$glx_patch_oid/merge_requests) mr $mr81 $glx_patch_oid open ;;
    projects/tidy-test%2Fsandbox/repository/commits/$glx_tree_oid/merge_requests) mr $mr82 $glx_tree_oid open ;;
    projects/tidy-test%2Fsandbox/repository/commits/$glx_sq_oid/merge_requests) mr $mr77 $glx_sq_oid merged ;;
    projects/tidy-test%2Fsandbox/repository/commits/$glx_live_oid/merge_requests) mr $mr77 $glx_sq_oid merged ;;
    projects/tidy-test%2Fsandbox/repository/commits/$glx_int_oid/merge_requests) mr $mr78 $glx_int_head merged ;;
    projects/tidy-test%2Fsandbox/repository/commits/$glx_feeder_oid/merge_requests) mr $mr80 $glx_feeder_oid open; mr $mr78 $glx_int_head merged ;;
    "projects/tidy-test%2Fsandbox/repository/merge_base?refs[]=$glx_int_oid&refs[]=$glx_int_head") echo $glx_int_oid ;;
    "projects/tidy-test%2Fsandbox/repository/merge_base?refs[]=$glx_feeder_oid&refs[]=$glx_int_head") echo $glx_feeder_oid ;;
    "projects/tidy-test%2Fsandbox/repository/merge_base?refs[]=$glx_live_oid&refs[]=$glx_sq_oid") echo $glx_live_base ;;
  esac
done
STUB
chmod +x "$sandbox/glabstub/glab"
# A gh that is not logged in, beside it, so a github.com origin below can't
# reach a real gh on the developer's PATH.
printf '#!/bin/sh\nexit 1\n' > "$sandbox/glabstub/gh"
chmod +x "$sandbox/glabstub/gh"

# Closed gates: each run leaves glx-squashed, which only the lookup could
# vouch for, where it is, and asks glab nothing beyond auth.
glg="$sandbox/glx-gates"
git clone -q "$sandbox/glx-origin.git" "$glg" 2>/dev/null
git -C "$glg" remote set-url origin https://gitlab.com/tidy-test/sandbox.git
git -C "$glg" config url."$sandbox/glx-origin.git".insteadOf https://gitlab.com/tidy-test/sandbox.git
git -C "$glg" config --add url."$sandbox/glx-origin.git".insteadOf https://github.com/tidy-test/sandbox.git
git -C "$glg" switch -qc glx-squashed --track origin/glx-squashed
git -C "$glg" switch -q "$branch"
glx_gate() {
  local desc="$1" path="$2" status=0 out
  shift 2
  : >"$sandbox/glab.log"
  out="$( (cd "$glg" && PATH="$path" run_tidy "$@") 2>&1 )" || status=$?
  assert "tidy exits 0 when $desc" test "$status" -eq 0
  assert "  … conflicted branch kept" quiet git -C "$glg" show-ref --verify refs/heads/glx-squashed
  assert_not "  … and no MR is cited" quiet grep "merged as\|MR" <<<"$out"
  assert_not "  … and glab is not asked" quiet grep "^api" "$sandbox/glab.log"
  assert_not "  … though origin was reachable" quiet grep "fetch failed" <<<"$out"
}
# PATH with every directory holding a glab or gh left out, and git and
# bash linked back in from wherever they were.
mkdir -p "$sandbox/noglab-bin"
ln -s "$(command -v git)" "$sandbox/noglab-bin/git"
ln -s "$(command -v "$TIDY_BASH")" "$sandbox/noglab-bin/$(basename "$TIDY_BASH")"
noglab_path="$sandbox/noglab-bin"
IFS=: read -ra path_dirs <<<"$PATH"
for d in "${path_dirs[@]}"; do
  [[ -x "$d/glab" || -x "$d/gh" ]] || noglab_path="$noglab_path:$d"
done
glx_gate "glab is not on PATH" "$noglab_path"
mkdir -p "$sandbox/glabstub-noauth"
cat > "$sandbox/glabstub-noauth/glab" <<STUB
#!/bin/sh
echo "\$*" >>"$sandbox/glab.log"
exit 1
STUB
chmod +x "$sandbox/glabstub-noauth/glab"
glx_gate "glab auth fails" "$sandbox/glabstub-noauth:$PATH"
glx_gate "fetching offline" "$sandbox/glabstub:$PATH" --offline
git -C "$glg" remote set-url origin https://github.com/tidy-test/sandbox.git
glx_gate "origin is github.com" "$sandbox/glabstub:$PATH"
git -C "$glg" remote set-url origin https://gitlab.com/tidy-test/sandbox.git
# A refused push is found before any lookup of the remote branch.
git -C "$glg" branch -q -D glx-squashed
git -C "$glg" config tidy.remote.branchScope all
git -C "$glg" config protocol.ext.allow always
git -C "$glg" config remote.origin.pushurl \
  "ext::sh -c echo% 'remote:% Permission% to% tidy-test/sandbox.git% denied.'% >&2;% exit% 1"
: >"$sandbox/glab.log"
out_glg="$( (cd "$glg" && PATH="$sandbox/glabstub:$PATH" run_tidy) 2>&1 )" || true
assert "refused push skips cleanup before a GitLab lookup" \
  quiet grep "skipping remote branch cleanup (no push access to origin)" <<<"$out_glg"
assert_not "  … and no lookup was made" quiet grep "merge_requests" "$sandbox/glab.log"
assert "  … and the branch is kept on origin" \
  quiet grep "refs/heads/glx-squashed$" <<<"$(git ls-remote --heads "$sandbox/glx-origin.git")"

# Lookup open: the merged MRs vouch; live work stays.
glx_status=0
: >"$sandbox/glab.log"
out_glx="$( (cd "$glx" && PATH="$sandbox/glabstub:$PATH" run_tidy) 2>&1 )" || glx_status=$?
assert "tidy exits 0 with MR lookup" test "$glx_status" -eq 0
assert "conflicted merged remote branch deleted with MR citation" \
  quiet grep -F "deleted origin/glx-squashed (merged as $mr77)" <<<"$out_glx"
assert "conflicted merged local branch deleted with MR citation" \
  quiet grep -F "deleted branch (merged as $mr77)" <<<"$out_glx"
assert_not "merged MR's remote branch gone from origin" \
  quiet grep "refs/heads/glx-squashed$" <<<"$(git ls-remote --heads "$sandbox/glx-origin.git")"
assert "interior commit of a merged MR deleted with citation" \
  quiet grep -F "deleted branch (merged as $mr78)" <<<"$out_glx"
assert_not "branch behind a merged MR's head deleted" \
  quiet git -C "$glx" show-ref --verify refs/heads/glx-interior
assert "conflicted branch no merged MR holds kept locally" \
  quiet git -C "$glx" show-ref --verify refs/heads/glx-live
assert "  … and on origin" \
  quiet grep "refs/heads/glx-live$" <<<"$(git ls-remote --heads "$sandbox/glx-origin.git")"
assert_not "  … with nothing said about it" quiet grep "glx-live" <<<"$out_glx"
assert "patch-matched branch heading an open MR kept" \
  quiet git -C "$glx" show-ref --verify refs/heads/glx-patch-open
assert "  … and names its open MR" \
  quiet grep -F "kept glx-patch-open (upstream gone; heads open MR $mr81)" <<<"$out_glx"
assert "tree-equal branch heading an open MR kept" \
  quiet git -C "$glx" show-ref --verify refs/heads/glx-tree-open
assert "  … and names its open MR" \
  quiet grep -F "kept glx-tree-open (upstream gone; heads open MR $mr82)" <<<"$out_glx"
assert "branch heading an open MR kept though a merged MR holds it" \
  quiet git -C "$glx" show-ref --verify refs/heads/glx-feeder
assert "  … and names its open MR" \
  quiet grep -F "kept glx-feeder (upstream gone; heads open MR $mr80)" <<<"$out_glx"
assert "  … printed as plain" printed_as plain "kept glx-feeder"

# Origin URL forms: the project the lookup asks about is read from origin's
# URL, whatever form it takes. glx-live is still on origin, and only the
# lookup can judge it, so each run asks the forge about it; the stand-in CLIs
# answer nothing and log the endpoint they were asked.
fpx="$sandbox/forge-paths"
git clone -q "$sandbox/glx-origin.git" "$fpx" 2>/dev/null
git -C "$fpx" switch -qc glx-live --track origin/glx-live
git -C "$fpx" switch -q "$branch"
mkdir -p "$sandbox/forgelog"
for cli in gh glab; do
  cat > "$sandbox/forgelog/$cli" <<STUB
#!/bin/sh
[ "\$1" = "auth" ] && exit 0
echo "\$*" >>"$sandbox/forge.log"
STUB
  chmod +x "$sandbox/forgelog/$cli"
done
lookup_endpoint() {
  git -C "$fpx" remote set-url origin "$1"
  git -C "$fpx" config url."$sandbox/glx-origin.git".insteadOf "$1"
  : >"$sandbox/forge.log"
  (cd "$fpx" && PATH="$sandbox/forgelog:$PATH" run_tidy) >/dev/null 2>&1 || true
  grep -oE '(repos|projects)/[^ ]+/commits/' "$sandbox/forge.log" | head -n 1
}
while read -r origin_form endpoint; do
  assert "lookup on origin $origin_form asks $endpoint" \
    test "$(lookup_endpoint "$origin_form")" = "$endpoint"
done <<'FORMS'
git@github.com:tidy-test/sandbox.git repos/tidy-test/sandbox/commits/
git@github.com:/tidy-test/sandbox repos/tidy-test/sandbox/commits/
ssh://git@github.com/tidy-test/sandbox.git repos/tidy-test/sandbox/commits/
https://tidy-user@github.com:443/tidy-test/sandbox/ repos/tidy-test/sandbox/commits/
git@gitlab.com:123/sandbox.git projects/123%2Fsandbox/repository/commits/
git@gitlab.com:group/sub/sandbox.git projects/group%2Fsub%2Fsandbox/repository/commits/
FORMS
assert "  … and glx-live is still kept" quiet git -C "$fpx" show-ref --verify refs/heads/glx-live

# The glab filter against raw JSON shaped like the commits/{sha}/merge_requests
# response. Keep it in sync with gitlab_tip_prs in ../git-tidy.
if command -v jq >/dev/null 2>&1; then
  jq_filter='.[] | [.web_url, (.sha // ""), (if .state == "opened" then "open" else .state end)] | join("\u001f")'
  jq_out="$(printf '%s' '[
    {"state": "opened", "sha": "feedface", "web_url": "https://x/open"},
    {"state": "closed", "sha": "cafef00d", "web_url": "https://x/closed"},
    {"state": "merged", "sha": "deadbeef", "web_url": "https://x/merged"},
    {"state": "merged", "sha": null, "web_url": "https://x/headless"}
  ]' | jq -r "$jq_filter")"
  assert "glab lookup jq lists each MR's URL, head and open/closed/merged state" \
    test "$jq_out" = "$(printf 'https://x/open\037feedface\037open\nhttps://x/closed\037cafef00d\037closed\nhttps://x/merged\037deadbeef\037merged\nhttps://x/headless\037\037merged')"
else
  echo "skip: glab lookup jq-filter test (jq not installed)"
fi

# --- --self-upgrade routes a Homebrew-managed install through brew ----------
cellar_bin="$sandbox/homebrew/Cellar/git-tidy/9.9.9/bin"
mkdir -p "$cellar_bin" "$sandbox/homebrew/bin" "$sandbox/stubbin"
cp "$tidy_dir/git-tidy" "$cellar_bin/git-tidy"
chmod +x "$cellar_bin/git-tidy"
ln -s "../Cellar/git-tidy/9.9.9/bin/git-tidy" "$sandbox/homebrew/bin/git-tidy"
# A tap clone one commit behind its origin: --self-upgrade must pull it
# before upgrading, or a release published after brew's last auto-update
# is invisible.
git init -q --bare -b main "$sandbox/tap-origin.git"
tap_seed="$sandbox/tap-seed"
git clone -q "$sandbox/tap-origin.git" "$tap_seed" 2>/dev/null
git -C "$tap_seed" config user.email tidy-test@example.invalid
git -C "$tap_seed" config user.name tidy-test
echo v1 > "$tap_seed/formula.rb"
git -C "$tap_seed" add formula.rb
git -C "$tap_seed" commit -qm v1
git -C "$tap_seed" push -q origin HEAD:main
git clone -q "$sandbox/tap-origin.git" "$sandbox/tap-repo" 2>/dev/null
echo v2 > "$tap_seed/formula.rb"
git -C "$tap_seed" commit -qam v2
git -C "$tap_seed" push -q origin HEAD:main

# The info JSON mirrors real brew's pretty-printed, multi-line shape —
# a compact stub would mask line-oriented parsing bugs (it did once).
cat > "$sandbox/stubbin/brew" <<STUB
#!/bin/sh
case "\$1" in
  info) cat <<'JSON'
{
  "formulae": [
    {
      "name": "git-tidy",
      "full_name": "tidy-test/tap/git-tidy",
      "tap": "tidy-test/tap",
      "desc": "Tidy up git repositories"
    }
  ],
  "casks": []
}
JSON
    ;;
  --repository) echo "$sandbox/tap-repo" ;;
  *) echo "brew-stub: \$* no-ask=\${HOMEBREW_NO_ASK:-}" ;;
esac
STUB
chmod +x "$sandbox/stubbin/brew"
bu_status=0
out_bu="$(PATH="$sandbox/stubbin:$PATH" "$TIDY_BASH" "$sandbox/homebrew/bin/git-tidy" --self-upgrade 2>&1)" || bu_status=$?
assert "--self-upgrade exits 0 for a brew install" test "$bu_status" -eq 0
assert "brew install detected" quiet grep "Homebrew install detected" <<<"$out_bu"
assert "upgrade routed through brew" quiet grep "brew-stub: upgrade git-tidy" <<<"$out_bu"
assert "brew upgrades without asking again" quiet grep "brew-stub: upgrade git-tidy no-ask=1" <<<"$out_bu"
assert_not "curl installer not run for a brew install" quiet grep "fetching latest installer" <<<"$out_bu"
assert "tap refreshed before upgrade" \
  test "$(git -C "$sandbox/tap-repo" rev-parse HEAD)" = "$(git -C "$sandbox/tap-origin.git" rev-parse HEAD)"

# brew's opt/ path symlinks the directory, not the file — must still detect
mkdir -p "$sandbox/homebrew/opt"
ln -s "../Cellar/git-tidy/9.9.9" "$sandbox/homebrew/opt/git-tidy"
opt_status=0
out_opt="$(PATH="$sandbox/stubbin:$PATH" "$TIDY_BASH" "$sandbox/homebrew/opt/git-tidy/bin/git-tidy" --self-upgrade 2>&1)" || opt_status=$?
assert "--self-upgrade exits 0 via the opt/ path" test "$opt_status" -eq 0
assert "brew detected through a directory symlink" quiet grep "brew-stub: upgrade git-tidy" <<<"$out_opt"
assert_not "curl installer not run via the opt/ path" quiet grep "fetching latest installer" <<<"$out_opt"

# brew-managed copy but brew not on PATH: explain and stop
sys_bash="$(command -v "$TIDY_BASH")"
nobrew_status=0
out_nobrew="$(PATH=/usr/bin:/bin "$sys_bash" "$cellar_bin/git-tidy" --self-upgrade 2>&1)" || nobrew_status=$?
assert "--self-upgrade exits 1 without brew on PATH" test "$nobrew_status" -eq 1
assert "missing brew explained" quiet grep "upgrade with: brew upgrade git-tidy" <<<"$out_nobrew"
assert_not "curl installer not run without brew" quiet grep "fetching latest installer" <<<"$out_nobrew"

# --- a dead remote must not abort the run --------------------------------
dr="$sandbox/deadremote"
git clone -q "$sandbox/origin.git" "$dr" 2>/dev/null
git -C "$dr" config user.email tidy-test@example.invalid
git -C "$dr" config user.name tidy-test
git -C "$dr" remote add dead /nonexistent-remote-path
git -C "$dr" remote set-head origin -d
git -C "$dr" branch -q dr-stale
dr_status=0
out_dr="$( (cd "$dr" && run_tidy) 2>&1 )" || dr_status=$?
assert "tidy exits 0 despite a dead remote" test "$dr_status" -eq 0
assert "fetch failure reported and survived" \
  quiet grep "fetch failed (continuing with the already-fetched state)" <<<"$out_dr"
assert "  … printed as failure" printed_as failure "fetch failed (continuing with the already-fetched state)"
assert_not "cleanup still ran after the failed fetch" \
  quiet git -C "$dr" show-ref --verify refs/heads/dr-stale
assert "run completed after the failed fetch" quiet grep "==> done" <<<"$out_dr"
# (Outcome only: on git >= 2.48 the retry fetch itself repairs the ref,
# so the explicit-repair narration is version-dependent.)
assert "origin/HEAD repaired via the origin-only retry" \
  quiet git -C "$dr" symbolic-ref refs/remotes/origin/HEAD

# --- missing origin/HEAD is repaired so non-main defaults still resolve -----
trunk_seed="$sandbox/trunk-seed"
git init -q -b trunk "$trunk_seed"
git -C "$trunk_seed" config user.email tidy-test@example.invalid
git -C "$trunk_seed" config user.name tidy-test
echo t > "$trunk_seed/t.txt"
git -C "$trunk_seed" add t.txt
git -C "$trunk_seed" commit -qm trunk-initial
git init -q --bare "$sandbox/trunk-origin.git"
git -C "$sandbox/trunk-origin.git" symbolic-ref HEAD refs/heads/trunk
git -C "$trunk_seed" remote add origin "$sandbox/trunk-origin.git"
git -C "$trunk_seed" push -q origin trunk
trunkc="$sandbox/trunkc"
git clone -q "$sandbox/trunk-origin.git" "$trunkc" 2>/dev/null
git -C "$trunkc" remote set-head origin -d
git -C "$trunkc" branch -q tnb
trunk_status=0
quiet sh -c "cd '$trunkc' && '$TIDY_BASH' '$tidy_dir/git-tidy'" || trunk_status=$?
assert "tidy exits 0 with missing origin/HEAD" test "$trunk_status" -eq 0
assert "origin/HEAD repaired" \
  test "$(git -C "$trunkc" symbolic-ref refs/remotes/origin/HEAD)" = refs/remotes/origin/trunk
assert_not "redundant branch cleaned once the default resolved" \
  quiet git -C "$trunkc" show-ref --verify refs/heads/tnb

# --- tidy.local.worktreeDirs: custom containers replace the default ---------
wd="$sandbox/wdirs"
git clone -q "$sandbox/origin.git" "$wd" 2>/dev/null
git -C "$wd" config user.email tidy-test@example.invalid
git -C "$wd" config user.name tidy-test
git -C "$wd" config tidy.local.worktreeDirs ".wt:$sandbox/abswt:~/wt-home"
mkdir -p "$wd/.wt/stale" "$wd/.wt/precious" "$wd/.worktrees/not-scanned" \
  "$sandbox/abswt/old" "$sandbox/home/wt-home/tilde-stale"
echo hello > "$wd/.wt/stale/copy.txt"            # content already in the odb
echo "one of a kind" > "$wd/.wt/precious/wip.txt"
echo hello > "$wd/.worktrees/not-scanned/copy.txt"
echo hello > "$sandbox/home/wt-home/tilde-stale/copy.txt"
wd_status=0
out_wd="$( (cd "$wd" && HOME="$sandbox/home" run_tidy) 2>&1 )" || wd_status=$?
assert "tidy exits 0 with custom worktree dirs" test "$wd_status" -eq 0
assert "saved folder removed from a relative custom dir" test ! -e "$wd/.wt/stale"
assert "unsaved folder kept in a custom dir" test -f "$wd/.wt/precious/wip.txt"
assert "unsaved folder reported in a custom dir" \
  quiet grep "skipped .*precious (unsaved work, e.g. wip.txt)" <<<"$out_wd"
assert "  … printed as attention" printed_as attention "skipped .*precious (unsaved work, e.g. wip.txt)"
assert "saved folder removed from an absolute custom dir" test ! -e "$sandbox/abswt/old"
assert "default dir not scanned once overridden" test -d "$wd/.worktrees/not-scanned"
assert "tilde entry resolves against HOME" test ! -e "$sandbox/home/wt-home/tilde-stale"

# Non-hidden worktrees/ is in the default scan, but tracked content there
# is part of the project — committed (hence odb-"saved") files must not
# make a folder a removal candidate.
tw="$sandbox/trackedwt"
git clone -q "$sandbox/origin.git" "$tw" 2>/dev/null
git -C "$tw" config user.email tidy-test@example.invalid
git -C "$tw" config user.name tidy-test
mkdir -p "$tw/worktrees/docs" "$tw/worktrees/leftover"
echo "tracked content" > "$tw/worktrees/docs/notes.md"
git -C "$tw" add worktrees/docs/notes.md
git -C "$tw" commit -qm tracked-worktrees-content
echo hello > "$tw/worktrees/leftover/copy.txt"   # untracked, content in odb
tw_status=0
quiet sh -c "cd '$tw' && '$TIDY_BASH' '$tidy_dir/git-tidy'" || tw_status=$?
assert "tidy exits 0 with a tracked worktrees/ dir" test "$tw_status" -eq 0
assert "tracked folder under worktrees/ untouched" test -f "$tw/worktrees/docs/notes.md"
assert "untracked saved leftover under worktrees/ removed" test ! -e "$tw/worktrees/leftover"

# --- --offline: no network, local cleanup still runs ------------------------
off="$sandbox/offline"
git clone -q "$sandbox/origin.git" "$off" 2>/dev/null
git -C "$off" config user.email tidy-test@example.invalid
git -C "$off" config user.name tidy-test
git -C "$off" switch -qc off-merged --no-track "origin/$branch"
echo om > "$off/om.txt"
git -C "$off" add om.txt
git -C "$off" commit -qm off-merged-work
git -C "$off" push -q -u origin off-merged
git -C "$off" switch -q "$branch"
quiet git -C "$off" merge --no-ff -m merge-om off-merged
git -C "$off" push -q origin "HEAD:$branch"
git -C "$off" fetch -q origin
off_status=0
out_off="$( (cd "$off" && run_tidy --offline) 2>&1 )" || off_status=$?
assert "tidy exits 0 offline" test "$off_status" -eq 0
assert "offline fetch skip narrated" quiet grep -- "skipping fetch (--offline)" <<<"$out_off"
assert "  … printed as plain" printed_as plain "skipping fetch (--offline)"
assert_not "redundant local branch cleaned offline" \
  quiet git -C "$off" show-ref --verify refs/heads/off-merged
assert "remote branch untouched offline" \
  quiet grep "refs/heads/off-merged$" <<<"$(git ls-remote --heads "$sandbox/origin.git")"
assert "remote cleanup skip narrated offline" \
  quiet grep "skipping remote branch cleanup (origin not fetched this run)" <<<"$out_off"
assert "  … printed as plain" printed_as plain "skipping remote branch cleanup (origin not fetched this run)"
assert "pull skip narrated offline" \
  quiet grep "skipping pull (origin not fetched this run)" <<<"$out_off"
assert "  … printed as plain" printed_as plain "skipping pull (origin not fetched this run)"

# --- unreachable origin: the same gates engage automatically ----------------
unr="$sandbox/unreach"
git clone -q "$sandbox/origin.git" "$unr" 2>/dev/null
git -C "$unr" config user.email tidy-test@example.invalid
git -C "$unr" config user.name tidy-test
git -C "$unr" branch -q unr-stale
git -C "$unr" remote set-url origin /nonexistent-origin-path
unr_status=0
out_unr="$( (cd "$unr" && run_tidy) 2>&1 )" || unr_status=$?
assert "tidy exits 0 with unreachable origin" test "$unr_status" -eq 0
assert "fetch failure survived with unreachable origin" \
  quiet grep "fetch failed (continuing with the already-fetched state)" <<<"$out_unr"
assert_not "local cleanup still ran with unreachable origin" \
  quiet git -C "$unr" show-ref --verify refs/heads/unr-stale
assert "remote cleanup skipped with unreachable origin" \
  quiet grep "skipping remote branch cleanup (origin not fetched this run)" <<<"$out_unr"
assert "  … printed as plain" printed_as plain "skipping remote branch cleanup (origin not fetched this run)"

# --- no push access to origin: remote cleanup is skipped, not attempted ------
# A push URL whose server refuses with a permission error stands in for a
# clone of someone else's repository: fetch works, every push is refused.
git init -q --bare "$sandbox/acc-origin.git"
git -C "$dev" push -q "$sandbox/acc-origin.git" "refs/heads/$branch:refs/heads/$branch" \
  "refs/heads/$branch:refs/heads/acc-one" "refs/heads/$branch:refs/heads/acc-two"
acc="$sandbox/acc"
git clone -q "$sandbox/acc-origin.git" "$acc" 2>/dev/null
git -C "$acc" config tidy.remote.branchScope all
git -C "$acc" config protocol.ext.allow always
git -C "$acc" config remote.origin.pushurl \
  "ext::sh -c echo% 'remote:% Permission% to% tidy-test/acc.git% denied% to% tidy-user.'% >&2;% exit% 1"
git -C "$acc" branch -q acc-local "origin/$branch"
acc_status=0
out_acc="$( (cd "$acc" && run_tidy) 2>&1 )" || acc_status=$?
assert "tidy exits 0 without push access" test "$acc_status" -eq 0
assert "remote cleanup skipped without push access" \
  quiet grep "skipping remote branch cleanup (no push access to origin as tidy-user)$" <<<"$out_acc"
assert "  … printed as plain" printed_as plain "skipping remote branch cleanup (no push access"
assert_not "no delete attempted without push access" quiet grep "push failed" <<<"$out_acc"
remote_heads="$(git ls-remote --heads "$sandbox/acc-origin.git")"
assert "remote branches kept without push access" quiet grep "refs/heads/acc-two$" <<<"$remote_heads"
assert_not "local cleanup still ran without push access" \
  quiet git -C "$acc" show-ref --verify refs/heads/acc-local

# Nothing redundant: origin isn't asked, and nothing is said about it.
git init -q --bare "$sandbox/acn-origin.git"
git -C "$dev" push -q "$sandbox/acn-origin.git" "refs/heads/$branch:refs/heads/$branch"
acn="$sandbox/acn"
git clone -q "$sandbox/acn-origin.git" "$acn" 2>/dev/null
git -C "$acn" config user.email tidy-test@example.invalid
git -C "$acn" config user.name tidy-test
git -C "$acn" switch -q -c acn-work
echo work >"$acn/acn-work.txt"
git -C "$acn" add acn-work.txt
git -C "$acn" commit -q -m "unmerged work"
git -C "$acn" push -q origin acn-work
git -C "$acn" switch -q "$branch"
git -C "$acn" config tidy.remote.branchScope all
git -C "$acn" config protocol.ext.allow always
git -C "$acn" config remote.origin.pushurl \
  "ext::sh -c echo% 'remote:% Permission% to% tidy-test/acn.git% denied.'% >&2;% exit% 1"
out_acn="$( (cd "$acn" && run_tidy) 2>&1 )" || true
assert_not "no push-access line when nothing is redundant" \
  quiet grep "push access\|cannot push to origin" <<<"$out_acn"

# A refused push is found before any GitHub lookup: a branch that conflicts
# with the default branch, which would otherwise be looked up, is not.
git init -q --bare "$sandbox/acg-origin.git"
git -C "$dev" push -q "$sandbox/acg-origin.git" "refs/heads/$branch:refs/heads/$branch"
acg="$sandbox/acg"
git clone -q "$sandbox/acg-origin.git" "$acg" 2>/dev/null
git -C "$acg" config user.email tidy-test@example.invalid
git -C "$acg" config user.name tidy-test
echo base >"$acg/acg.txt"
git -C "$acg" add acg.txt
git -C "$acg" commit -q -m "acg base"
git -C "$acg" push -q origin "HEAD:refs/heads/$branch"
git -C "$acg" switch -q -c acg-conflict
echo theirs >"$acg/acg.txt"
git -C "$acg" commit -q -am "acg conflicting work"
git -C "$acg" push -q origin acg-conflict
git -C "$acg" switch -q "$branch"
git -C "$acg" branch -q -D acg-conflict
echo ours >"$acg/acg.txt"
git -C "$acg" commit -q -am "acg default moves on"
git -C "$acg" push -q origin "HEAD:refs/heads/$branch"
git -C "$acg" remote set-url origin https://github.com/tidy-test/acg.git
git -C "$acg" config url."$sandbox/acg-origin.git".insteadOf https://github.com/tidy-test/acg.git
git -C "$acg" config tidy.remote.branchScope all
git -C "$acg" config protocol.ext.allow always
git -C "$acg" config remote.origin.pushurl \
  "ext::sh -c echo% 'remote:% Permission% to% tidy-test/acg.git% denied.'% >&2;% exit% 1"
mkdir -p "$sandbox/ghstub-log"
cat >"$sandbox/ghstub-log/gh" <<STUB
#!/bin/sh
[ "\$1" = "auth" ] && exit 0
echo "\$*" >>"$sandbox/acg-gh.log"
STUB
chmod +x "$sandbox/ghstub-log/gh"
: >"$sandbox/acg-gh.log"
out_acg="$( (cd "$acg" && PATH="$sandbox/ghstub-log:$PATH" run_tidy) 2>&1 )" || true
assert "refused push skips cleanup before a GitHub lookup" \
  quiet grep "skipping remote branch cleanup (no push access to origin)" <<<"$out_acg"
assert_not "  … and no lookup was made" quiet grep "commits/" "$sandbox/acg-gh.log"
assert "  … and the branch is kept on origin" \
  quiet grep "refs/heads/acg-conflict$" <<<"$(git ls-remote --heads "$sandbox/acg-origin.git")"

# A refusal naming a deploy key keeps both words.
git -C "$acc" config remote.origin.pushurl \
  "ext::sh -c echo% 'ERROR:% Permission% to% tidy-test/acc.git% denied% to% deploy% key'% >&2;% exit% 1"
out_acc="$( (cd "$acc" && run_tidy) 2>&1 )" || true
assert "refusal names a deploy key in full" \
  quiet grep "skipping remote branch cleanup (no push access to origin as deploy key)$" <<<"$out_acc"

# An ssh key that isn't loaded is not a refusal: it needs a look.
git -C "$acc" config remote.origin.pushurl \
  "ext::sh -c echo% 'git@github.com:% Permission% denied% (publickey).'% >&2;% exit% 1"
out_acc="$( (cd "$acc" && run_tidy) 2>&1 )" || true
assert "remote cleanup skipped with git's error when the ssh key is refused" \
  quiet grep "skipping remote branch cleanup (cannot push to origin: .*publickey" <<<"$out_acc"
assert "  … printed as attention" printed_as attention "skipping remote branch cleanup (cannot push"

# Any other push failure (an expired token, the network) needs a look.
git -C "$acc" config remote.origin.pushurl "$sandbox/no-such-origin.git"
out_acc="$( (cd "$acc" && run_tidy) 2>&1 )" || true
assert "remote cleanup skipped when origin cannot be pushed to" \
  quiet grep "skipping remote branch cleanup (cannot push to origin: " <<<"$out_acc"
assert "  … printed as attention" printed_as attention "skipping remote branch cleanup (cannot push"

# --- several questions in a section: all / none / each first ---------------
# Runs on a pseudo-terminal; answers are typed in order, one per question.
tidy_at_terminal() {
  local dir="$1" answers="$2"
  shift 2
  (cd "$dir" && python3 "$tidy_dir/test/at-terminal.py" "$answers" \
     "$TIDY_BASH" "$tidy_dir/git-tidy" "$@") 2>&1 || true
}
# An origin of their own: the shared one holds other tests' branches.
git init -q --bare "$sandbox/bat-origin.git"
git -C "$dev" push -q "$sandbox/bat-origin.git" "refs/heads/$branch:refs/heads/$branch"
on_origin() { quiet grep "refs/heads/$1$" <<<"$(git ls-remote --heads "$sandbox/bat-origin.git")"; }

bat="$sandbox/bat"
git clone -q "$sandbox/bat-origin.git" "$bat" 2>/dev/null
git -C "$bat" config tidy.updateCheck false
git -C "$bat" config tidy.remote.branchScope all
git -C "$bat" config tidy.local.branches keep
git -C "$bat" config tidy.local.worktrees keep
git -C "$dev" push -q "$sandbox/bat-origin.git" "refs/heads/$branch:refs/heads/bat-a" \
  "refs/heads/$branch:refs/heads/bat-b" "refs/heads/$branch:refs/heads/bat-c"

# The default answer is none: nothing deleted, each listed once, no y/N.
out_bat="$(tidy_at_terminal "$bat" "" -i)"
assert "batch question asked for several remote branches" \
  quiet grep "delete all 3? \[a\]ll / \[n\]one / \[e\]ach \[n\]" <<<"$out_bat"
assert "batch question lists the branches" quiet grep "^    origin/bat-b" <<<"$out_bat"
assert_not "none asks nothing further" quiet grep "\[y/N\]" <<<"$out_bat"
assert "none says so once" quiet grep "^  skipped all 3$" <<<"$out_bat"
assert_not "none does not repeat each branch" quiet grep "skipped origin/" <<<"$out_bat"
assert "none keeps the branches" on_origin bat-a

# each: asked one by one.
out_bat="$(tidy_at_terminal "$bat" "e,y,n,n" -i)"
assert "each asks per branch" quiet grep "delete origin/bat-c? \[y/N\]" <<<"$out_bat"
assert_not "each deletes the branch answered yes" on_origin bat-a
assert "each keeps the branches answered no" on_origin bat-b

# all: no further questions.
out_bat="$(tidy_at_terminal "$bat" "a" -i)"
assert_not "all asks nothing further" quiet grep "\[y/N\]" <<<"$out_bat"
assert_not "all deletes every branch" on_origin bat-b
assert_not "all deletes every branch (last)" on_origin bat-c

# One question needs no batch.
git -C "$dev" push -q "$sandbox/bat-origin.git" "refs/heads/$branch:refs/heads/bat-d"
out_bat="$(tidy_at_terminal "$bat" "y" -i)"
assert_not "a single question is not batched" quiet grep "\[a\]ll" <<<"$out_bat"
assert_not "the single question is still asked" on_origin bat-d

# Local branches and worktrees: one batch for the section, listing only
# what would be asked about — not a worktree with unsaved work.
loc="$sandbox/loc"
git clone -q "$sandbox/bat-origin.git" "$loc" 2>/dev/null
git -C "$loc" config tidy.updateCheck false
git -C "$loc" config tidy.remote.branches keep
git -C "$loc" branch -q loc-plain "origin/$branch"
git -C "$loc" worktree add -q "$loc/.worktrees/loc-wt" -b loc-wt "origin/$branch"
git -C "$loc" worktree add -q "$loc/.worktrees/loc-dirty" -b loc-dirty "origin/$branch"
echo unsaved > "$loc/.worktrees/loc-dirty/unsaved.txt"
out_loc="$(tidy_at_terminal "$loc" "a" -i)"
assert "local batch question covers branches and worktrees" \
  quiet grep "clean up all 2? \[a\]ll" <<<"$out_loc"
assert "local batch lists the worktree" quiet grep "^    loc-wt (worktree .*loc-wt)" <<<"$out_loc"
assert_not "local batch leaves out the unclean worktree" quiet grep "^    loc-dirty" <<<"$out_loc"
assert_not "all removes the worktree" test -e "$loc/.worktrees/loc-wt"
assert_not "all deletes the worktree's branch" quiet git -C "$loc" show-ref --verify refs/heads/loc-wt
assert_not "all deletes the plain branch" quiet git -C "$loc" show-ref --verify refs/heads/loc-plain
assert "the unclean worktree stays" test -f "$loc/.worktrees/loc-dirty/unsaved.txt"

# none on local branches prints nothing per branch: no empty headers.
git -C "$loc" branch -q loc-none-a "origin/$branch"
git -C "$loc" branch -q loc-none-b "origin/$branch"
out_loc="$(tidy_at_terminal "$loc" "n" -i)"
assert "none on local branches says so once" quiet grep "^  skipped all 2$" <<<"$out_loc"
assert_not "none on local branches prints no branch header" quiet grep "^  loc-none-a:" <<<"$out_loc"
assert "none keeps the local branches" quiet git -C "$loc" show-ref --verify refs/heads/loc-none-a

# A worktree removed by its own delete decision is not named in the list.
git -C "$loc" worktree add -q "$loc/.worktrees/loc-wt2" -b loc-wt2 "origin/$branch"
out_loc="$(GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=tidy.local.branches GIT_CONFIG_VALUE_0=prompt \
             GIT_CONFIG_KEY_1=tidy.local.worktrees GIT_CONFIG_VALUE_1=delete \
             tidy_at_terminal "$loc" "n")"
assert "the list names no worktree its decision removes anyway" quiet grep "^    loc-wt2$" <<<"$out_loc"

# A y at the batch question is asked again, not taken as none.
git -C "$loc" branch -q loc-y-a "origin/$branch"
out_loc="$(tidy_at_terminal "$loc" "y,a" -i)"
assert "an unrecognized batch answer is asked again" \
  test "$(grep -c "clean up all .*\[a\]ll" <<<"$out_loc")" -eq 2
assert_not "the answer asked again is taken" quiet git -C "$loc" show-ref --verify refs/heads/loc-y-a

# Detached folders: listed without the one holding unsaved work.
mkdir -p "$loc/.worktrees/gone-a" "$loc/.worktrees/gone-b" "$loc/.worktrees/gone-c"
echo unsaved > "$loc/.worktrees/gone-c/notes.txt"
out_loc="$(tidy_at_terminal "$loc" "n" -i)"
assert "detached batch lists only removable folders" quiet grep "remove all 2? \[a\]ll" <<<"$out_loc"
assert "none keeps the detached folders" test -d "$loc/.worktrees/gone-a"

# --- the upgrade offer ------------------------------------------------------
# The offer only runs at a terminal, so every test above is offline by
# construction; these run an installed copy (one in <prefix>/bin) on a
# pseudo-terminal with the cache and the releases URL pointed into the
# sandbox. Run outside a repository, a run that gets past the offer ends on
# "not a git repository".
up="$sandbox/upgrade"
mkdir -p "$up/releases/tag" "$up/notrepo" "$up/local/bin"
touch "$up/releases/tag/v99.0.0"
cp "$tidy_dir/git-tidy" "$up/local/bin/git-tidy"
up_tidy="$up/local/bin/git-tidy"
up_cache="$up/cache/git-tidy"
at_terminal() {
  local answer="$1"
  shift
  (cd "$up/notrepo" && XDG_CACHE_HOME="$up/cache" \
     _GIT_TIDY_RELEASES_URL="${up_releases_url:-file://$up/releases/tag/v99.0.0}" \
     python3 "$tidy_dir/test/at-terminal.py" "$answer" "$@") 2>&1 || true
}
offered() { grep -q "Upgrade now?" <<<"$1"; }
# Poll for the background refresh, giving up after ten seconds.
wait_for_record() {
  local tries=0
  until grep -q "$2" "$1" 2>/dev/null; do
    (( tries++ < 100 )) || return 1
    sleep 0.1
  done
}
now="$(date +%s)"

out_up="$(at_terminal "" "$TIDY_BASH" "$up_tidy")"
assert_not "no offer before anything is cached" offered "$out_up"
assert "first run refreshes the latest release in the background" \
  wait_for_record "$up_cache/latest-release" " 99\.0\.0 "
assert "run went on past the offer" quiet grep "not a git repository" <<<"$out_up"

out_up="$(at_terminal "n" "$TIDY_BASH" "$up_tidy")"
assert "newer cached release offered" offered "$out_up"
assert "offer names both versions" quiet grep "git-tidy upgrade from .* -> 99.0.0 is available" <<<"$out_up"
assert "declining is recorded" quiet grep " 99.0.0$" "$up_cache/declined-upgrade"
assert "run went on after declining" quiet grep "not a git repository" <<<"$out_up"

out_up="$(at_terminal "n" "$TIDY_BASH" "$up_tidy")"
assert_not "declined version not offered again" offered "$out_up"

# Only return or a yes upgrades; any other answer declines.
rm -f "$up_cache/declined-upgrade"
out_up="$(at_terminal "later" "$TIDY_BASH" "$up_tidy")"
assert "an answer other than yes declines" quiet grep " 99.0.0$" "$up_cache/declined-upgrade"

echo "$((now - 31 * 86400)) 99.0.0" >"$up_cache/declined-upgrade"
out_up="$(at_terminal "n" "$TIDY_BASH" "$up_tidy")"
assert "declined version offered again after 30 days" offered "$out_up"

echo "$now 98.0.0" >"$up_cache/declined-upgrade"
out_up="$(at_terminal "n" "$TIDY_BASH" "$up_tidy")"
assert "a release newer than the declined one is offered" offered "$out_up"

rm -f "$up_cache/declined-upgrade"
out_up="$(GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=tidy.updateCheck GIT_CONFIG_VALUE_0=false \
            at_terminal "n" "$TIDY_BASH" "$up_tidy")"
assert_not "tidy.updateCheck=false turns the offer off" offered "$out_up"
out_up="$(cd "$up/notrepo" && XDG_CACHE_HOME="$up/cache" "$TIDY_BASH" "$up_tidy" 2>&1 </dev/null || true)"
assert_not "no offer away from a terminal" offered "$out_up"
out_up="$(at_terminal "n" "$TIDY_BASH" "$up_tidy" --offline)"
assert_not "no offer with --offline" offered "$out_up"

echo "$((now - 2 * 86400)) 1.0.0" >"$up_cache/latest-release"
out_up="$(at_terminal "n" "$TIDY_BASH" "$up_tidy")"
assert_not "a stale cache's older version is not offered" offered "$out_up"
assert "a stale cache is refreshed" wait_for_record "$up_cache/latest-release" " 99\.0\.0 "

running_version="$(sed -n 's/^VERSION="\(.*\)"$/\1/p' "$up_tidy")"
# A check made by another version is refreshed at once, however the
# upgrade between them was done, and so is one from before the record
# named its version.
for record in "$now 1.0.0 1.0.0" "$now 99.0.0 1.0.0" "$now 99.0.0"; do
  echo "$record" >"$up_cache/latest-release"
  at_terminal "n" "$TIDY_BASH" "$up_tidy" >/dev/null
  assert "a check recorded as '$record' is refreshed" \
    wait_for_record "$up_cache/latest-release" "^[0-9]* 99\.0\.0 ${running_version//./\\.}$"
done
rm -f "$up_cache/declined-upgrade"

# A failed lookup keeps the last known version, recorded as checked by
# this version, so the next run waits out the day.
echo "$now 1.0.0 1.0.0" >"$up_cache/latest-release"
up_releases_url="file://$up/releases/tag/missing" at_terminal "n" "$TIDY_BASH" "$up_tidy" >/dev/null
assert "a failed lookup records the attempt" \
  wait_for_record "$up_cache/latest-release" " 1\.0\.0 ${running_version//./\\.}$"
echo "$now 99.0.0 $running_version" >"$up_cache/latest-release"

out_up="$(at_terminal "n" "$TIDY_BASH" "$tidy_dir/git-tidy")"
assert_not "no offer to a copy run from a clone" offered "$out_up"

# Root writes through any mode, so a read-only bin/ can only be tested as
# another user.
if [[ "$(id -u)" -ne 0 ]]; then
  chmod 555 "$up/local/bin"
  out_up="$(at_terminal "n" "$TIDY_BASH" "$up_tidy")"
  chmod 755 "$up/local/bin"
  assert_not "no offer to a copy in a directory this user can't write" offered "$out_up"
else
  echo "skip: read-only install test (running as root)"
fi

# A multi-DIR run asks once, not again in each repository's run. A
# directory where the decline record goes keeps the decline from being
# saved, so it is not what stops the second ask.
mkdir -p "$up/many/a" "$up/many/b" "$up_cache/declined-upgrade"
git init -q "$up/many/a"
git init -q "$up/many/b"
out_up="$(at_terminal "n" "$TIDY_BASH" "$up_tidy" "$up/many")"
rm -rf "$up_cache/declined-upgrade"
assert "a multi-DIR run offers once" test "$(grep -c "Upgrade now?" <<<"$out_up")" -eq 1

echo "$((now + 365 * 86400)) 99.0.0" >"$up_cache/declined-upgrade"
out_up="$(at_terminal "n" "$TIDY_BASH" "$up_tidy")"
assert "a decline dated in the future does not hold off asking" offered "$out_up"
rm -f "$up_cache/declined-upgrade"

# Accepting upgrades, then runs the original command again on the new copy.
up_cellar="$up/homebrew/Cellar/git-tidy/1.0.0/bin"
mkdir -p "$up_cellar" "$up/homebrew/bin" "$up/stubbin"
cp "$tidy_dir/git-tidy" "$up_cellar/git-tidy"
ln -s "../Cellar/git-tidy/1.0.0/bin/git-tidy" "$up/homebrew/bin/git-tidy"
# The stub's upgrade writes a copy that reports 99.0.0 and otherwise says
# how it was run; with BREW_STUB_NOOP set, it upgrades nothing.
cat > "$up/stubbin/brew" <<STUB
#!/bin/sh
if [ "\$1" = upgrade ]; then
  echo "brew-stub: \$*"
  [ -n "\$BREW_STUB_NOOP" ] && exit 0
  cat >"$up_cellar/git-tidy" <<'NEW'
if [ "\$1" = --version ]; then echo "git-tidy 99.0.0"; exit; fi
echo "rerun as the new copy: \$_GIT_TIDY_SKIP_UPGRADE_OFFER \$*"
NEW
fi
STUB
chmod +x "$up/stubbin/brew"
out_up="$(PATH="$up/stubbin:$PATH" BREW_STUB_NOOP=1 \
            at_terminal "y" "$TIDY_BASH" "$up/homebrew/bin/git-tidy" "$up/notrepo")"
assert "an upgrade that changed nothing says so" \
  quiet grep "not 99.0.0; the release may not have reached your install channel yet" <<<"$out_up"
assert "  … and holds off asking" quiet grep " 99.0.0$" "$up_cache/declined-upgrade"
assert "  … and the run goes on" quiet grep "no git repositories under: $up/notrepo" <<<"$out_up"
rm -f "$up_cache/declined-upgrade"
# An empty answer, return alone, takes the default: upgrade.
out_up="$(PATH="$up/stubbin:$PATH" at_terminal "" "$TIDY_BASH" "$up/homebrew/bin/git-tidy" "$up/notrepo")"
assert "accepting upgrades through brew" quiet grep "brew-stub: upgrade git-tidy" <<<"$out_up"
assert "the original command runs again on the new copy, without a second offer" \
  quiet grep "rerun as the new copy: 1 $up/notrepo" <<<"$out_up"
assert "accepting records no decline" test ! -e "$up_cache/declined-upgrade"

# --- --completion
# Every option the parser accepts is offered by both scripts, so a new flag
# can't ship without completion.
parser_flags="$(sed -n '/^while \[\[ \$# -gt 0 \]\]; do$/,/^done$/p' "$tidy_dir/git-tidy" \
  | sed -n 's/^ *\(-[-a-zA-Z|]*\)).*/\1/p' | tr '|' '\n')"
completion_bash="$("$TIDY_BASH" "$tidy_dir/git-tidy" --completion bash)"
completion_zsh="$("$TIDY_BASH" "$tidy_dir/git-tidy" --completion zsh)"
assert "the drift guard reads one-line options" quiet grep -x -- --offline <<<"$parser_flags"
assert "the drift guard reads multi-line options" quiet grep -x -- --self-upgrade <<<"$parser_flags"
for flag in $parser_flags; do
  assert "bash completion offers $flag" quiet grep -e "[^-a-z]${flag}[^-a-z]" <<<"$completion_bash"
  assert "zsh completion offers $flag" quiet grep -e "[^-a-z]${flag}[^-a-z]" <<<"$completion_zsh"
done
assert_not "--completion without a shell fails" quiet "$TIDY_BASH" "$tidy_dir/git-tidy" --completion
assert_not "--completion fish fails" quiet "$TIDY_BASH" "$tidy_dir/git-tidy" --completion fish

# complete_as LINE: what the bash script offers for LINE, one per line, with
# the cursor at its end. Through git's own completion when the line starts
# with git and that is installed.
mkdir -p "$sandbox/complete/dir one" "$sandbox/complete/dir2" "$sandbox/complete/d[x]" "$sandbox/complete/dx"
touch "$sandbox/complete/file"
git_completion=""
for f in /opt/homebrew/etc/bash_completion.d/git-completion.bash \
         /usr/share/bash-completion/completions/git; do
  [[ -f "$f" ]] && { git_completion="$f"; break; }
done
complete_as() {
  # shellcheck disable=SC2016 # the script expands in the child bash
  (cd "$sandbox/complete" && GIT_COMPLETION="$git_completion" "$TIDY_BASH" -c '
    [[ -n "$GIT_COMPLETION" ]] && source "$GIT_COMPLETION"
    eval "$1"
    COMP_LINE="$2" COMP_POINT=${#2}
    read -ra COMP_WORDS <<<"$2"
    [[ "$2" == *" " ]] && COMP_WORDS+=("")
    COMP_CWORD=$(( ${#COMP_WORDS[@]} - 1 ))
    if [[ "${COMP_WORDS[0]}" == git && -n "$GIT_COMPLETION" ]]; then
      __git_wrap__git_main
    else
      _git_tidy
    fi
    printf "%s\n" "${COMPREPLY[@]}"' _ "$completion_bash" "$1")
}
assert "git-tidy --self-up completes" quiet grep -x -- "--self-upgrade " <<<"$(complete_as "git-tidy --self-up")"
assert "git tidy --off completes" quiet grep -x -- "--offline " <<<"$(complete_as "git tidy --off")"
long_offered="$(complete_as "git tidy --")"
for flag in $parser_flags; do
  [[ "$flag" == --* ]] || continue
  assert "git tidy -- offers $flag" quiet grep -x -- "$flag " <<<"$long_offered"
done
assert "the shell after --completion completes" quiet grep -x "zsh " <<<"$(complete_as "git tidy --completion z")"
assert "a directory argument offers directories" quiet grep -x "dir one" <<<"$(complete_as "git tidy -i d")"
assert "a directory name is offered as is, not as a glob" quiet grep -x "d\[x\]" <<<"$(complete_as "git-tidy d")"
assert_not "  … and not files" quiet grep -x "file" <<<"$(complete_as "git tidy ")"
if [[ -n "$git_completion" ]]; then
  echo "ok: git tidy completed through $git_completion"
else
  echo "note: no git-completion.bash found; git tidy lines ran _git_tidy directly"
fi
if command -v zsh >/dev/null; then
  assert "the zsh script parses" zsh -n <<<"$completion_zsh"
fi

if (( failures > 0 )); then
  echo "$failures test(s) failed"
  exit 1
fi
echo "all tests passed"
