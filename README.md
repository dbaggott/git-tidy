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

### Homebrew (macOS)

```sh
brew tap dbaggott/tap
brew install git-tidy
```

### Script (Linux / macOS without Homebrew)

```sh
curl -fsSL https://raw.githubusercontent.com/dbaggott/git-tidy/main/install.sh | bash
```

### Tab completion

Homebrew installs it. With the script, add the line for your shell to its rc file:

```sh
eval "$(git-tidy --completion bash)"   # ~/.bashrc
eval "$(git-tidy --completion zsh)"    # ~/.zshrc, after compinit
```

## Usage

```sh
git tidy                                # tidy current repo
git tidy ~/git                          # tidy all repos under ~/git
git tidy ~/git/macelium ~/git/aws-use   # tidy the specified repos 
git tidy -i                             # prompt before each destructive action
```

## Configuration

The defaults are sensible, and unmerged or unsaved work is never deleted.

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

Bump `VERSION=` in the `git-tidy` script, add a matching section at the top of [`CHANGELOG.md`](CHANGELOG.md), and merge to `main`. CI tags the commit `v<VERSION>`, publishes a GitHub Release with generated notes, and updates the Homebrew tap formula.

</details>

## License

MIT — see [LICENSE](LICENSE).
