# Changelog

<!-- releases below -->

## 2.6.0 — 2026-12-24

- `git tidy` now cleans up dropped work: a local branch whose tip is the head of a GitHub pull request into the default branch that was closed unmerged is removed with its worktree, and cited as `closed unmerged: <PR URL>`. It stays when anything was committed since, when an open pull request has the same head, and when its worktree has uncommitted changes. The branch on `origin` is left alone, and GitHub keeps the pull request's commits: `git fetch origin pull/<number>/head:<branch>` brings them back. Set `tidy.local.branches` and `tidy.local.worktrees` to `prompt` to be asked first.
- Questions before a local branch or worktree is removed now say which pull request or commit makes it redundant.

## 2.5.1 — 2026-12-18

- Accepting the upgrade offer, or running `git tidy --self-upgrade`, on a Homebrew install no longer has Homebrew ask for confirmation a second time.

## 2.5.0 — 2026-12-18

- On a gitlab.com origin with `glab` installed and logged in, a branch whose merge request was squash-merged with edits, or whose tip is behind a merged MR's head, is now cleaned and cited as `merged as <MR URL>`. A branch whose tip heads an open MR is kept, and a kept branch whose upstream is gone names it (`heads open MR <URL>`).

- The GitHub PR lookup now asks about origin's repository on github.com. Before, a clone with another remote, such as `upstream`, could have `gh` look up PRs in that remote's repository instead.

## 2.4.8 — 2026-12-16

Patch-identical squash merges are cleaned without `gh`, including after later default-branch edits and reversions. Branches whose tip heads an open PR are kept so cleanup does not close that PR.

## 2.4.7 — 2026-12-11

- After an upgrade, git-tidy checks for a newer release on its next run instead of waiting up to a day, so a release that follows soon after is offered sooner.

## 2.4.6 — 2026-12-11

- `git tidy DIR` that finds a single repository no longer ends with a
  "needs attention" summary repeating that repository's output. The summary
  still closes a run over several repositories, and one where a DIR was
  missing.

## 2.4.5 — 2026-12-11

- A branch kept because its upstream is gone now names the open GitHub PR
  its tip heads, when there is one: `kept <branch> (upstream gone; heads
  open PR <url>)`. That happens when the work was pushed under another
  name; such a branch no longer counts toward a multi-repo run's "needs
  attention" summary, since its work is in review.

## 2.4.4 — 2026-12-11

- A release's GitHub Release notes are now its `CHANGELOG.md` section, rather than a generated list of pull requests.

## 2.4.3

- When origin refuses your pushes for lack of permission, the skip line is now `skipping remote branch cleanup (no push access to origin as <account>)`, naming the account that was refused, rather than repeating git's whole error. Any other push failure (an expired token, an ssh key that isn't loaded, the network) still shows git's error and is listed for attention; an ssh `Permission denied (publickey)` used to be mistaken for a refusal.

## 2.4.2

- When a worktree is kept because it has uncommitted changes, the line names one of the files: `skipped (worktree <path> has uncommitted changes, e.g. bin/git-tidy)`. It used to say only `not clean`, and `git status` inside the worktree shows a new folder as one line, so finding what was in the way took a few steps.

## 2.4.1

- When origin won't accept your pushes, remote branch cleanup is skipped before git-tidy asks GitHub which remote branches were merged, rather than after. Those lookups take one or more requests per branch, so on a clone of someone else's repository with many branches the skip used to wait half a minute or more. The line now reads `skipping remote branch cleanup (cannot push to origin: …)`, without a count, since the count is what the lookups were for.

## 2.4.0

- Tab completion for bash and zsh, for both `git tidy` and `git-tidy`: options, the shell after `--completion`, and directories. Homebrew installs it; with the install script, add `eval "$(git-tidy --completion bash)"` (or `zsh`) to your shell's rc file, as the installer says on a fresh install.

## 2.3.0

- The upgrade offer defaults to yes: `Upgrade now? [Y/n]`, and pressing return upgrades. Any answer other than `y` or `yes` declines.
- The offer reads `git-tidy upgrade from <yours> -> <latest> is available`, followed by the changelog link.

## 2.2.0

- Skips remote branch cleanup, in one line, when origin won't accept your pushes (a clone of someone else's repository), rather than offering or attempting deletes that would all be refused.
- When a section would ask about two or more items, it lists them and asks once: all, none (the default), or each.

## 2.1.0

- At a terminal, offers to upgrade when a newer release is out, then runs your command again on the new version. The check runs in the background at most once a day, so no run waits on it. Declining holds off asking until a newer release is out or 30 days pass. `git config --global tidy.updateCheck false` turns it off.
- `--self-upgrade` with an installer install replaces the copy that ran it, in its own prefix (`/usr/local/bin` after `PREFIX=/usr/local`), rather than always installing to `~/.local/bin`.
- `--self-upgrade` fails with a message when the installer can't be downloaded, rather than exiting 0 having done nothing.

## 2.0.0

- Takes several directories: `git tidy ~/git/*` or `git tidy ~/git/app ~/git/infra`. Each repository is tidied once, plain files a glob matches are skipped, and the run ends with a summary of what needs attention in each repository.
- Colored output at a terminal: yellow for what needs a look (a branch whose upstream is gone with unmerged work, a leftover worktree folder holding unsaved files, a redundant branch whose worktree has uncommitted changes, a sync blocked by something other than work in progress), red for failures, green for changes made. `color.tidy` or `color.ui` and `NO_COLOR` control it.
- Says so when branch cleanup is skipped because the default branch can't be determined, rather than skipping it silently.
- Run outside a repository, suggests `git tidy *`.
- **Breaking:** output wording changed. Item lines report outcomes in the past tense (`kept feat (upstream gone)`, `skipped …`) and headings say what tidy is doing (`==> skipping sync to main (…)`), so neither reads as a command.

## 1.5.0

- When the content check hits a conflict, a merged GitHub PR vouches for a branch whose tip is anywhere in the PR's history, not only its head. A tip that heads an open PR is never vouched for.

## 1.4.0

- The GitHub vouch finds a merged PR by the branch's commit, not its name, so a branch fetched under a name of your own is recognized as merged.

## 1.3.0

- An unreachable remote no longer stops the run, and worktree containers are configurable.

## 1.2.2

- Shorter help around a mission statement; "finished" branches are now called "redundant".

## 1.2.1

- `--self-upgrade` refreshes the owning tap before `brew upgrade`.

## 1.2.0

- Asks GitHub about branches the content probe can't vouch for, so a squash-merged branch the default branch has since rewritten is cleaned up.

## 1.1.1

- `--self-upgrade` goes through `brew` for Homebrew installs.

## 1.1.0

- Narrates each branch's outcome and every reason the sync was skipped. Other worktrees no longer block the sync to the default branch.

## 1.0.0

- Cleans up branches, remote and local, whose work the default branch already contains (merged, squash- or rebase-merged, or never started), driven by config.

## 0.3.0

- Other worktrees no longer block the fast-forward pull of the default branch.

## 0.2.0

- Cleans up detached worktree folders under `.worktree/` and `.worktrees/`.
- Releases are tagged automatically and published as GitHub Releases, with a pinned installer.

## 0.1.3

- Supports bash 3.2, so macOS's stock bash works.

## 0.1.2

- Prints usage when run outside a git repository.
- The bash version error points macOS users at `brew install bash`.
- Interactive mode no longer prompts before non-destructive steps.

## 0.1.1

- Fixes the Homebrew formula update on release.

## 0.1.0

- First release.
