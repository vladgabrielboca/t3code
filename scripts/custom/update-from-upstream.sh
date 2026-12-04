#!/usr/bin/env bash
# Rebase the local T3 Code customizations onto a newer upstream revision,
# rebuild the Linux AppImage, and install it beside the official app.
#
# Usage:
#   scripts/custom/update-from-upstream.sh                  # track upstream/main, build + install
#   scripts/custom/update-from-upstream.sh --track stable   # track the latest stable release tag
#   scripts/custom/update-from-upstream.sh --track nightly  # track the latest nightly tag
#   scripts/custom/update-from-upstream.sh --tag v0.1.13    # pin a specific tag
#   scripts/custom/update-from-upstream.sh --check          # only report whether something is new
#   scripts/custom/update-from-upstream.sh --no-build       # rebase only
#   scripts/custom/update-from-upstream.sh --no-install     # build but keep the current install
#   scripts/custom/update-from-upstream.sh --push           # also force-push the branch to the fork
#
# Environment overrides:
#   T3CODE_CUSTOM_BRANCH   branch to rebase (default: labs/working-shelf-top)
#   T3CODE_CUSTOM_TRACK    default track (default: main)
#   T3CODE_CUSTOM_DIR      install directory (default: ~/.local/share/t3code-custom)
#   T3CODE_CUSTOM_BIN_DIR  wrapper directory (default: ~/.local/bin)
#   T3CODE_CUSTOM_APPS_DIR desktop-entry directory (default: ~/.local/share/applications)

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

BRANCH="${T3CODE_CUSTOM_BRANCH:-labs/working-shelf-top}"
TRACK="${T3CODE_CUSTOM_TRACK:-main}"
TAG=""
DO_BUILD=1
DO_INSTALL=1
DO_PUSH=0
DO_DEPS=1
CHECK_ONLY=0
ALLOW_DOWNGRADE=0
INSTALL_DIR="${T3CODE_CUSTOM_DIR:-$HOME/.local/share/t3code-custom}"
BIN_DIR="${T3CODE_CUSTOM_BIN_DIR:-$HOME/.local/bin}"
APPS_DIR="${T3CODE_CUSTOM_APPS_DIR:-$HOME/.local/share/applications}"

usage() {
  sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'
}

while (($# > 0)); do
  case "$1" in
    --track)
      TRACK="${2:?--track needs stable, nightly, or main}"
      shift 2
      ;;
    --tag)
      TAG="${2:?--tag needs a git tag}"
      shift 2
      ;;
    --check)
      CHECK_ONLY=1
      shift
      ;;
    --no-build)
      DO_BUILD=0
      DO_INSTALL=0
      shift
      ;;
    --no-install)
      DO_INSTALL=0
      shift
      ;;
    --no-deps)
      DO_DEPS=0
      shift
      ;;
    --push)
      DO_PUSH=1
      shift
      ;;
    --allow-downgrade)
      ALLOW_DOWNGRADE=1
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

fail() {
  echo "error: $*" >&2
  exit 1
}

latest_tag() {
  local pattern="$1"
  git tag --list 'v*' --sort=-v:refname | grep -E "$pattern" | head -n 1
}

resolve_target() {
  if [[ -n "$TAG" ]]; then
    git rev-parse --verify --quiet "$TAG^{commit}" >/dev/null ||
      fail "tag not found: $TAG (run: git fetch upstream --tags)"
    printf '%s\n' "$TAG"
    return
  fi
  case "$TRACK" in
    main)
      printf '%s\n' "upstream/main"
      ;;
    stable)
      local tag
      tag="$(latest_tag '^v[0-9]+\.[0-9]+\.[0-9]+$')"
      [[ -n "$tag" ]] || fail "no stable tag found"
      printf '%s\n' "$tag"
      ;;
    nightly)
      local tag
      tag="$(latest_tag '-nightly\.')"
      [[ -n "$tag" ]] || fail "no nightly tag found"
      printf '%s\n' "$tag"
      ;;
    *)
      fail "--track must be stable, nightly, or main"
      ;;
  esac
}

git rev-parse --git-dir >/dev/null 2>&1 || fail "not inside a git checkout"

if ! git diff --quiet || ! git diff --cached --quiet; then
  fail "working tree has uncommitted tracked changes; commit or stash them before updating"
fi

echo "Fetching upstream..."
git fetch upstream --tags --prune --quiet

TARGET="$(resolve_target)"
TARGET_SHA="$(git rev-parse "$TARGET^{commit}")"
CURRENT_SHA="$(git rev-parse "$BRANCH^{commit}")"

# The last upstream commit this branch was rebased onto. Persisted in git config
# so a later --track stable cannot silently replay old upstream history.
BASE_KEY="branch.$BRANCH.customBase"
LAST_BASE="$(git config --get "$BASE_KEY" || true)"
if [[ -z "$LAST_BASE" ]]; then
  LAST_BASE="$(git merge-base "$BRANCH" upstream/main)"
fi
LAST_BASE_SHA="$(git rev-parse "$LAST_BASE^{commit}")"

if [[ "$TARGET_SHA" == "$LAST_BASE_SHA" ]]; then
  echo "Already based on $TARGET ($(git rev-parse --short "$TARGET_SHA"))."
else
  if git merge-base --is-ancestor "$TARGET_SHA" "$LAST_BASE_SHA"; then
    if ((ALLOW_DOWNGRADE == 0)); then
      fail "$TARGET is older than the current base $(git rev-parse --short "$LAST_BASE_SHA"); pass --allow-downgrade to rebase anyway"
    fi
  fi
  echo "Rebasing $BRANCH from $(git rev-parse --short "$LAST_BASE_SHA") onto $TARGET ($(git rev-parse --short "$TARGET_SHA"))..."
fi

if ((CHECK_ONLY == 1)); then
  if [[ "$TARGET_SHA" == "$LAST_BASE_SHA" ]]; then
    echo "Up to date."
    exit 0
  fi
  echo "Update available: $TARGET ($(git rev-parse --short "$TARGET_SHA"))"
  exit 10
fi

git checkout --quiet "$BRANCH"
if [[ "$TARGET_SHA" != "$LAST_BASE_SHA" ]]; then
  if ! git rebase --onto "$TARGET" "$LAST_BASE" "$BRANCH"; then
    cat >&2 <<EOF

Rebase stopped with conflicts. Resolve them, then run:
  git rebase --continue
  scripts/custom/update-from-upstream.sh --no-build
or abort with:
  git rebase --abort
EOF
    exit 1
  fi
  git config "$BASE_KEY" "$TARGET_SHA"
else
  echo "No rebase needed."
fi

if ((DO_DEPS == 1)); then
  if ! git diff --quiet "$LAST_BASE" "$TARGET" -- pnpm-lock.yaml pnpm-workspace.yaml package.json apps/*/package.json packages/*/package.json 2>/dev/null; then
    echo "Dependency files changed; running vp i..."
    vp i
  else
    echo "Dependency files unchanged; skipping vp i."
  fi
fi

if ((DO_BUILD == 1)); then
  # Native modules such as node-pty are rebuilt against the host glibc. The
  # upstream ceiling (2.39) makes local builds fail on newer distros even though
  # the resulting AppImage is only meant for this machine.
  if [[ -z "${T3CODE_LINUX_GLIBC_CEILING:-}" ]] && command -v getconf >/dev/null 2>&1; then
    host_glibc="$(getconf GNU_LIBC_VERSION 2>/dev/null | awk '{print $2}')"
    if [[ -n "$host_glibc" ]]; then
      export T3CODE_LINUX_GLIBC_CEILING="$host_glibc"
    fi
  fi
  echo "Building the Linux AppImage${T3CODE_LINUX_GLIBC_CEILING:+ (glibc ceiling $T3CODE_LINUX_GLIBC_CEILING)}..."
  vp run dist:desktop:linux
fi

backup_state() {
  local backup_dir="$INSTALL_DIR/backups"
  local stamp
  stamp="$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$backup_dir"
  if command -v sqlite3 >/dev/null 2>&1 && [[ -f "$HOME/.t3/userdata/statev2.sqlite" ]]; then
    sqlite3 "$HOME/.t3/userdata/statev2.sqlite" ".backup '$backup_dir/statev2-$stamp.sqlite'" ||
      echo "warning: could not back up the T3 database" >&2
  else
    echo "warning: sqlite3 not found; skipping the T3 database backup" >&2
  fi
  local file
  for file in settings.json client-settings.json desktop-settings.json keybindings.json; do
    if [[ -f "$HOME/.t3/userdata/$file" ]]; then
      cp -a "$HOME/.t3/userdata/$file" "$backup_dir/${file%.json}-$stamp.json"
    fi
  done
  # Keep the five newest database snapshots.
  find "$backup_dir" -maxdepth 1 -type f -name 'statev2-*.sqlite' -printf '%T@ %p\n' 2>/dev/null |
    sort -nr |
    tail -n +6 |
    cut -d' ' -f2- |
    xargs -r rm -f
}

if ((DO_INSTALL == 1)); then
  ARTIFACT="$(find release -maxdepth 1 -type f -name 'T3-Code-*-x86_64.AppImage' -printf '%T@ %p\n' 2>/dev/null | sort -nr | head -n 1 | cut -d' ' -f2-)"
  [[ -n "$ARTIFACT" && -f "$ARTIFACT" ]] || fail "no AppImage found under release/"

  mkdir -p "$INSTALL_DIR" "$BIN_DIR" "$APPS_DIR"
  backup_state
  install -m 0755 "$ARTIFACT" "$INSTALL_DIR/T3-Code.AppImage"
  printf '%s\n' "$(git rev-parse --short HEAD) $TARGET" >"$INSTALL_DIR/version.txt"

  WRAPPER="$BIN_DIR/t3code-custom"
  cat >"$WRAPPER" <<EOF
#!/bin/sh
exec env T3CODE_DISABLE_AUTO_UPDATE=1 "$INSTALL_DIR/T3-Code.AppImage" "\$@"
EOF
  chmod 0755 "$WRAPPER"

  DESKTOP="$APPS_DIR/t3code-custom.desktop"
  cat >"$DESKTOP" <<EOF
[Desktop Entry]
Type=Application
Name=T3 Code (Custom)
Comment=T3 Code with the Working shelf placement toggle
Exec=$WRAPPER %U
Icon=$HOME/.local/share/icons/com.t3tools.T3Code.desktop.png
Terminal=false
NoDisplay=false
StartupNotify=false
Categories=Development;
EOF
  chmod 0644 "$DESKTOP"

  echo "Installed: $INSTALL_DIR/T3-Code.AppImage"
  echo "Launcher:  $WRAPPER"
  echo "Desktop:   $DESKTOP"
  echo "The custom build shares ~/.t3 with the official app. Do not run both at once,"
  echo "and do not launch the older official app after this one upgrades the database."
fi

if ((DO_PUSH == 1)); then
  echo "Pushing $BRANCH to origin..."
  # This clone only auto-fetches main, so refresh the remote-tracking ref before
  # a lease-checked force push.
  git fetch origin "refs/heads/$BRANCH:refs/remotes/origin/$BRANCH" --quiet 2>/dev/null || true
  git push --force-with-lease -u origin "$BRANCH"
fi

echo "Done at $(git rev-parse --short HEAD) on $TARGET."
