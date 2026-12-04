# Custom builds

This fork carries one local change on top of upstream:

- **Settings → Labs → Working section below pinned** moves the Working shelf from
  the bottom of the sidebar to directly below pinned threads. It is a per-device
  client setting and defaults to off.

The behavior comes from upstream PR
[#48316](https://github.com/pingdotgg/t3code/pull/48316) (with
[#44054](https://github.com/pingdotgg/t3code/pull/44054) as the earlier
proposal). Upstream also has discussion
[#33788](https://github.com/pingdotgg/t3code/discussions/33788). We put the
toggle in Labs instead of General settings because that is where the other
sidebar experiments live.

The branch is `labs/working-shelf-top` and the fork is
`vladgabrielboca/t3code`.

## Update from upstream

```sh
scripts/custom/update-from-upstream.sh
```

By default this fetches `upstream/main`, rebases the custom commits onto it,
rebuilds the Linux AppImage, and installs it at
`~/.local/share/t3code-custom/T3-Code.AppImage` with a `t3code-custom` wrapper.

Useful variants:

```sh
# Rebase only, no build or install
scripts/custom/update-from-upstream.sh --no-build

# Build but keep the current install
scripts/custom/update-from-upstream.sh --no-install

# Check whether upstream has moved, without changing anything
scripts/custom/update-from-upstream.sh --check

# Follow releases instead of every main commit
scripts/custom/update-from-upstream.sh --track stable
scripts/custom/update-from-upstream.sh --track nightly

# Pin a tag
scripts/custom/update-from-upstream.sh --tag v0.1.14

# Mirror the rebased branch back to the fork
scripts/custom/update-from-upstream.sh --push
```

The last rebased upstream commit is stored in the branch config as
`branch.labs/working-shelf-top.customBase`, so a later `--track stable` cannot
silently replay old upstream history. Pass `--allow-downgrade` if you really
want to rebase onto an older tag.

If upstream merges the feature (or an equivalent setting), the custom commits
become redundant and the rebase will conflict. At that point, reset the branch
to upstream and use the built-in setting instead:

```sh
git checkout labs/working-shelf-top
git reset --hard upstream/main
```

If the rebase conflicts, resolve it and continue:

```sh
git status
# edit the conflicted files
git add <files>
git rebase --continue
scripts/custom/update-from-upstream.sh --no-build
```

## Install layout

| Path                                                | Purpose                                     |
| --------------------------------------------------- | ------------------------------------------- |
| `~/.local/share/t3code-custom/T3-Code.AppImage`     | Custom build                                |
| `~/.local/share/t3code-custom/backups/`             | Five newest database snapshots              |
| `~/.local/bin/t3code-custom`                        | Launcher that disables the official updater |
| `~/.local/share/applications/t3code-custom.desktop` | “T3 Code (Custom)” launcher entry           |

The desktop entry appears as **T3 Code (Custom)**. Quit the official app before
starting the custom one: they share `~/.config/t3code-v2` and `~/.t3`, so both
see the same window state, threads, and projects. Do not run them at the same
time, and do not launch an older official build after the custom build has
upgraded the database.

`T3CODE_DISABLE_AUTO_UPDATE=1` keeps the official updater from replacing the
custom AppImage with an upstream release.

## Host glibc

The upstream AppImage builder enforces a glibc 2.39 ceiling. Native modules
such as `node-pty` are compiled against the host, so on a newer distro the
local build fails the compatibility scan. This fork lets
`T3CODE_LINUX_GLIBC_CEILING` override the ceiling, and the update script sets it
to the host glibc. The resulting AppImage is meant for this machine, not for
redistribution.

## Reverting

Launch the official T3 Code entry. If it cannot open the database because the
custom build migrated it, restore a backup of `~/.t3/userdata` taken before the
first custom launch.
