# git-tidy

Deletes all the cruft without losing any work.

A fully configurable `git` subcommand that cleans up a repository: deletes remote and local branches whose work is redundant, removes their worktrees, cleans up detached worktree folders, fast-forwards the default branch, and runs `git gc`.

```
$ git tidy
==> git fetch --all --prune
==> git worktree prune
==> cleaning 1 detached worktree folder(s)
  removed /path/to/repo/.worktrees/abandoned-spike
==> cleaning 2 redundant remote branch(es)
  deleted origin/old-feature
  deleted origin/squashed-feature
==> cleaning 2 redundant local branch(es)
  old-feature:
    removed worktree .worktrees/old-feature
    deleted branch
  squashed-feature:
    switched /path/to/repo to main
    deleted branch
==> git pull --ff-only
==> git gc
==> done
```

Run with `-i` for an interactive prompt before each destructive action, or pass directories to tidy every repo found at or beneath them — `git tidy ~/git/*`, or `git tidy ~/git/app ~/git/infra` — ending with a summary of what needs attention in each.

At a terminal the output is colored so the unusual stands out: yellow for what needs a look (an upstream gone with unmerged work, a leftover worktree folder holding unsaved files), red for failures, green for changes made. `color.tidy` (falling back to `color.ui`) set to `auto`, `always` or `never` controls it, and `NO_COLOR` turns `auto` off.

## Configuration

Each cleanup decision is configurable via `git config` (per repo, or `--global` for your default workflow). Every decision accepts `delete`, `keep` (leave as-is — no per-item narration, just a one-line summary when candidates are being held back), or `prompt`; the default is `delete`. Work at risk is always reported regardless of configuration: branches whose upstream vanished with unmerged work, and detached folders holding unsaved files.

| Key | Values | Decides what happens to |
|-----|--------|------------------------|
| `tidy.local.worktreeDirs` | `.worktree:.worktrees:worktrees` (default) | where worktree folders live |
| `tidy.remote.branches` | `delete` (default) \| `keep` \| `prompt` | redundant branches on origin |
| `tidy.remote.branchScope` | `tracked` (default) \| `all` | which origin branches are candidates |
| `tidy.local.branches` | `delete` (default) \| `keep` \| `prompt` | redundant local branches |
| `tidy.local.worktrees` | `delete` (default) \| `keep` \| `prompt` | worktrees checked out on a redundant branch |
| `tidy.local.detachedFolders` | `delete` (default) \| `keep` \| `prompt` | detached folders under the worktree dirs |
| `tidy.updateCheck` | `true` (default) \| `false` | whether git tidy offers an upgrade when a newer release is out |

`tidy.local.worktreeDirs` is a colon-separated list of directories whose immediate children are treated as worktree folders for the detached-folder cleanup. Relative entries resolve against the main checkout (`.wt`, `worktrees`); absolute entries are used as-is (a centralized `~/worktrees/myrepo`). A configured value replaces the default rather than extending it. Point it only at dedicated worktree containers — anything under these directories that git doesn't list as a worktree is a removal candidate, though folders holding tracked files or unsaved work are never touched.

`tidy.remote.branchScope` controls which origin branches are candidates: `tracked` (default) considers only branches some local branch tracks — i.e. yours — while `all` considers every branch on origin (for repos where you want one tidy run to sweep everything). Either way, a remote branch is left alone while a local branch is still building on it with unmerged work of its own, and deletion is lease-protected: if origin moved after git-tidy's fetch, the delete is refused rather than destroying the newer push. Before offering any remote deletion, git-tidy checks with a dry-run push that origin accepts pushes from you; on a clone of someone else's repository it skips the section in one line rather than asking about branches it cannot delete.

```sh
# Example: never touch origin, ask before removing worktrees
git config --global tidy.remote.branches keep
git config --global tidy.local.worktrees prompt

# See every tidy setting in effect (all scopes)
git config --get-regexp '^tidy\.'
```

`-i` upgrades every configured `delete` to `prompt` for that run; `keep` stays `keep`.

When a section would ask about two or more items, it lists them and asks once first: `[a]ll` acts on every one without further questions, `[n]one` (the default) leaves them all, and `[e]ach` asks y/N about each in turn.

## Install

Pick one. Homebrew and the one-liner both install the latest [release](https://github.com/dbaggott/git-tidy/releases); from source installs whatever you have checked out.

### Homebrew (recommended on macOS)

```sh
brew tap dbaggott/tap
brew install git-tidy
```

Upgrade with `git tidy --self-upgrade` — it detects the Homebrew install, refreshes the tap (so a release published minutes ago is visible), and runs `brew upgrade git-tidy`. Running brew directly works too.

### One-liner installer

```sh
curl -fsSL https://raw.githubusercontent.com/dbaggott/git-tidy/main/install.sh | bash
```

Installs the latest release to `~/.local/bin/git-tidy`. Override the install prefix with `PREFIX=/usr/local`, or pin a version with `REF=v0.2.0` (`REF=main` installs unreleased work). Upgrade with `git tidy --self-upgrade`.

### From source

```sh
git clone https://github.com/dbaggott/git-tidy.git
cd git-tidy
make install                        # installs to ~/.local/bin
# or: make install PREFIX=/usr/local
```

Upgrade with `git pull && make install`.

### Upgrading

At a terminal, git tidy offers to upgrade when a newer release is out, then runs your command again on the new version. A run never waits on the network for this: the latest release is checked in the background at most once a day, and the next run acts on what it found. Answering no holds off asking until a newer release is out or 30 days pass. It asks only of a Homebrew or installer install that you can write to, which an upgrade replaces in place, and never when output isn't a terminal, with `--offline`, or with `git config --global tidy.updateCheck false`. The check's state lives in `${XDG_CACHE_HOME:-~/.cache}/git-tidy/`.

## Releasing

Bump `VERSION=` in the `git-tidy` script, add a matching section at the top
of [`CHANGELOG.md`](CHANGELOG.md), and merge to main. CI tags the
commit `v<VERSION>`, publishes a GitHub Release with generated notes, and
updates the Homebrew tap formula — merging the bump is the whole release.

## Requirements

Bash 3.2+ and git ≥ 2.23; git ≥ 2.38 additionally enables squash/rebase-merge detection by content (older git falls back to ancestry plus the GitHub PR lookup). macOS ships bash 3.2, which is supported — no separate `brew install bash` needed.

## License

MIT — see [LICENSE](LICENSE).
