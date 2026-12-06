# git-tidy

## Every user-facing change is a release

A PR that changes what a user gets (the `git-tidy` script, `install.sh`, the
Homebrew formula `release.yml` writes) bumps `VERSION=` in the script and adds a section for that
version at the top of `CHANGELOG.md`, saying what changed for the user.
Merging it releases it. A PR that changes only tests, CI or contributor docs
does neither.

Bump by semver: major for a change that breaks an existing flag, config or
output a script could rely on; minor for a new feature; patch for a fix. When
`main`'s version moves while the PR is open, rebase and take the next version
above it, moving the changelog section to match.
