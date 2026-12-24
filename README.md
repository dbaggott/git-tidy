# git-tidy

Thoughtlessly perform thoughtful cleanup of your git repos.

```console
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

## Install

On macOS with Homebrew:

```sh
brew tap dbaggott/tap
brew install git-tidy
```

On Linux (or macOS without Homebrew):

```sh
curl -fsSL https://raw.githubusercontent.com/dbaggott/git-tidy/main/install.sh | bash
```

## Usage

```sh
git tidy                                # tidy current repo
git tidy ~/git                          # tidy all repos under ~/git
git tidy ~/git/macelium ~/git/aws-use   # tidy the specified repos 
git tidy -i                             # interactive with prompts (for before you learn to trust it)
```

## Configuration

The defaults are sensible, and work that exists nowhere else is never deleted. A branch is redundant when its work was merged. A local branch is also redundant, with its worktree, when its GitHub pull request into the default branch was closed unmerged and nothing was committed since; its branch on `origin` stays. GitHub keeps the pull request's commits: bring them back with `git fetch origin pull/<number>/head:<branch>`.

| Key | Default | Decides what happens to |
| :--- | :--- | :--- |
| `tidy.local.branches` | `delete` | Redundant local branches |
| `tidy.local.worktrees` | `delete` | Worktrees on a redundant branch |
| `tidy.local.detachedFolders` | `delete` | Detached folders in worktree dirs |
| `tidy.local.worktreeDirs` | `.worktree:.worktrees:worktrees` | Colon-separated worktree container dirs |
| `tidy.remote.branches` | `delete` | Redundant branches on `origin` |
| `tidy.remote.branchScope` | `tracked` | Candidate scope (`tracked` or `all`) |
| `tidy.updateCheck` | `true` | Background release update prompts (`true` or `false`) |

```sh
# Example: leave origin alone, ask before removing worktrees
git config --global tidy.remote.branches keep
git config --global tidy.local.worktrees prompt

# See active settings
git config --get-regexp '^tidy\.'
```

<details>
<summary>Development & Releasing</summary>

### Install from source

```sh
git clone https://github.com/dbaggott/git-tidy.git
cd git-tidy
make install                        # installs to ~/.local/bin
# or: make install PREFIX=/usr/local
```

### Releasing

A PR that changes what users get adds a changelog fragment ([`changelog.d/README.md`](changelog.d/README.md)). After it merges to `main` and CI passes on its code, on the PR itself or else on `main`, the `release-pr` workflow takes the next version, writes it to `VERSION=` in the `git-tidy` script, folds the fragments into [`CHANGELOG.md`](CHANGELOG.md), and opens a release PR that merges itself once its checks pass. That merge is the release: CI tags the commit `v<VERSION>`, publishes a GitHub Release whose notes are the version's `CHANGELOG.md` section, and updates the Homebrew tap formula. If another PR merges first, that release PR is closed and the run the second merge starts releases both.

If a release doesn't go out, its fragments stay on `main` and the next merge releases them; `gh workflow run release-pr.yml` releases them now, and the comment at the top of [`.github/workflows/release.yml`](.github/workflows/release.yml) says how to finish a release that failed partway.

</details>

## License

MIT — see [LICENSE](LICENSE).
