#!/usr/bin/env bash
# Rebuild the whole APT index (Packages, Packages.gz, Release, and optionally
# the signatures) from the .deb files that are in pool/.
#
# Why this exists: the old CI used `reprepro includedeb`, which keeps its state
# in db/. db/ is in .gitignore, so every CI run started from an empty database
# and wrote a Packages file that only listed the package it had just added.
# Older packages stayed in pool/ but vanished from the index.
# This script has no state: the index is always derived from pool/, so
# publishing one package can never remove another.
#
# Channels (two suites share one pool/):
#   stable  - newest release of each package, pre-release builds excluded
#   insider - newest build of each package, pre-releases included
# A version is a pre-release when it contains "~" or the word "insider"
# (case-insensitive), e.g. 3.5.7~Insider.10 or 4.1.0-insider.1-1.
#
# Usage:
#   scripts/rebuild-index.sh [--add FILE.deb ...] [--no-sign]
#
#   --add FILE...  copy these .deb files into pool/ first (pool/main/<l>/<pkg>/)
#   --no-sign      do not sign Release (CI signs in a separate step)
#
# Environment:
#   RETAIN_VERSIONS=N  after adding, delete older .deb files from pool/ and keep, for each
#                      package and architecture, the newest N versions plus the newest
#                      stable one (default 0 = keep everything). Only the newest version
#                      is indexed anyway, and GitHub Pages sites are limited to 1 GB.
#
# GitHub refuses any file of 100 MiB or more, so --add rejects bigger .deb files.
#
# Signing (default) needs GPG_KEY_ID in the environment. GPG_PASSPHRASE is
# optional: when it is unset gpg asks for the passphrase on the terminal.
# Requires: dpkg-dev (dpkg-scanpackages, dpkg-deb), apt-utils (apt-ftparchive).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

SUITES=(stable insider)
COMPONENT="main"
ARCHES=(amd64 arm64 armhf)
ORIGIN="Hyggshi OS"
LABEL="Hyggshi OS"
DESCRIPTION="Official APT repository for Hyggshi OS"

is_prerelease() {   # $1 = package version
  local v="${1,,}"
  [[ "$v" == *"~"* || "$v" == *insider* ]]
}

SIGN=1
ADD=()
while [ $# -gt 0 ]; do
  case "$1" in
    --no-sign) SIGN=0 ;;
    --add)
      shift
      while [ $# -gt 0 ] && [[ "$1" != --* ]]; do ADD+=("$1"); shift; done
      continue ;;
    -h|--help) sed -n '2,40p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

for tool in dpkg-scanpackages dpkg-deb apt-ftparchive gzip; do
  command -v "$tool" >/dev/null || { echo "ERROR: $tool not found (install dpkg-dev apt-utils)" >&2; exit 1; }
done

# ---- 0. GitHub rejects files of 100 MiB or more: check before touching pool/ ----
LIMIT=$((100 * 1024 * 1024))
too_big=0
for deb in "${ADD[@]+"${ADD[@]}"}"; do
  size="$(stat -c %s "$deb")"
  if [ "$size" -ge "$LIMIT" ]; then
    printf 'ERROR: %s is %d.%02d MiB, GitHub refuses files of 100 MiB or more (git push would fail).\n' \
      "$(basename "$deb")" "$((size / 1048576))" "$((size % 1048576 * 100 / 1048576))" >&2
    too_big=1
  fi
done
if [ "$too_big" -eq 1 ]; then
  echo "Make the package smaller (for example fewer locales or a smaller runtime) and publish again." >&2
  exit 1
fi

# ---- 1. copy new packages into the pool (same layout reprepro used) ----
for deb in "${ADD[@]+"${ADD[@]}"}"; do
  [ -f "$deb" ] || { echo "ERROR: $deb not found" >&2; exit 1; }
  pkg="$(dpkg-deb -f "$deb" Package)"
  case "$pkg" in lib*) prefix="${pkg:0:4}" ;; *) prefix="${pkg:0:1}" ;; esac
  dest="pool/$COMPONENT/$prefix/$pkg"
  mkdir -p "$dest"
  [ "$deb" -ef "$dest/$(basename "$deb")" ] || cp -f "$deb" "$dest/$(basename "$deb")"
  echo "Added $(basename "$deb") -> $dest/"
done

# ---- 1c. optionally drop old versions from pool/ ----
if [ "${RETAIN_VERSIONS:-0}" -gt 0 ]; then
  while IFS= read -r deb; do
    printf '%s\t%s\t%s\t%s\n' "$(dpkg-deb -f "$deb" Package)" "$(dpkg-deb -f "$deb" Architecture)" "$(dpkg-deb -f "$deb" Version)" "$deb"
  done < <(find "pool/$COMPONENT" -name '*.deb' | sort) \
  | python3 -I -c '
import subprocess, sys, functools, collections
keep_n = int(sys.argv[1])
groups = collections.defaultdict(list)
for line in sys.stdin:
    pkg, arch, ver, path = line.rstrip("\n").split("\t")
    groups[(pkg, arch)].append((ver, path))
def cmp(a, b):
    if a[0] == b[0]: return 0
    return 1 if subprocess.run(["dpkg", "--compare-versions", a[0], "gt", b[0]]).returncode == 0 else -1
def pre(v): return "~" in v or "insider" in v.lower()
for items in groups.values():
    items.sort(key=functools.cmp_to_key(cmp), reverse=True)
    keep = {p for _, p in items[:keep_n]}
    stable = [p for v, p in items if not pre(v)]
    if stable: keep.add(stable[0])
    for _, p in items:
        if p not in keep: print(p)
' "$RETAIN_VERSIONS" \
  | while IFS= read -r old; do
      # never delete a file that was just added
      if printf '%s\n' "${ADD[@]+"${ADD[@]}"}" | xargs -r -n1 basename | grep -qxF "$(basename "$old")"; then continue; fi
      echo "Pruned $old"
      rm -f "$old"
    done
fi

# ---- 2. refuse to continue if the pool is empty (never publish an empty index) ----
if [ -z "$(find "pool/$COMPONENT" -name '*.deb' -print -quit 2>/dev/null)" ]; then
  echo "ERROR: no .deb files under pool/$COMPONENT, refusing to write an empty index" >&2
  exit 1
fi

# ---- 3. build every suite ----
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

for SUITE in "${SUITES[@]}"; do
  DIST="dists/$SUITE"
  SUITE_DESC="$DESCRIPTION"
  [ "$SUITE" = "insider" ] && SUITE_DESC="$DESCRIPTION (Insider channel: pre-release builds)"

  # stage a view of pool/ for this suite; symlinks keep the pool/main/... Filename paths
  root="$STAGE/$SUITE"
  mkdir -p "$root/pool/$COMPONENT"
  while IFS= read -r deb; do
    ver="$(dpkg-deb -f "$deb" Version)"
    if [ "$SUITE" = "stable" ] && is_prerelease "$ver"; then continue; fi
    mkdir -p "$root/$(dirname "$deb")"
    ln -s "$ROOT/$deb" "$root/$deb"
  done < <(find "pool/$COMPONENT" -name '*.deb' | sort)

  for arch in "${ARCHES[@]}"; do
    dir="$DIST/$COMPONENT/binary-$arch"
    mkdir -p "$dir"
    # --arch matches *_<arch>.deb and *_all.deb; duplicates of one package keep the newest version
    (cd "$root" && dpkg-scanpackages --arch "$arch" "pool/$COMPONENT" /dev/null) > "$dir/Packages.new" 2> "$STAGE/scan.log" || {
      cat "$STAGE/scan.log" >&2; exit 1; }
    # old versions of a package stay in pool/ on purpose; only the newest is indexed, so hide that warning
    grep -v -E 'dpkg-scanpackages: (warning|info)' "$STAGE/scan.log" >&2 || true
    mv "$dir/Packages.new" "$dir/Packages"
    gzip -9nc "$dir/Packages" > "$dir/Packages.gz"
    printf 'Archive: %s\nComponent: %s\nOrigin: %s\nLabel: %s\nArchitecture: %s\nDescription: %s\n' \
      "$SUITE" "$COMPONENT" "$ORIGIN" "$LABEL" "$arch" "$SUITE_DESC" > "$dir/Release"
    echo "$SUITE/binary-$arch: $(grep -c '^Package: ' "$dir/Packages") package(s)"
  done

  # empty source index, kept for compatibility with the previous layout
  mkdir -p "$DIST/$COMPONENT/source"
  : > "$DIST/$COMPONENT/source/Sources"
  gzip -9nc "$DIST/$COMPONENT/source/Sources" > "$DIST/$COMPONENT/source/Sources.gz"
  printf 'Archive: %s\nComponent: %s\nOrigin: %s\nLabel: %s\nArchitecture: source\nDescription: %s\n' \
    "$SUITE" "$COMPONENT" "$ORIGIN" "$LABEL" "$SUITE_DESC" > "$DIST/$COMPONENT/source/Release"

  # ---- Release ----
  rm -f "$DIST/Release" "$DIST/Release.gpg" "$DIST/InRelease"
  apt-ftparchive \
    -o "APT::FTPArchive::Release::Origin=$ORIGIN" \
    -o "APT::FTPArchive::Release::Label=$LABEL" \
    -o "APT::FTPArchive::Release::Suite=$SUITE" \
    -o "APT::FTPArchive::Release::Codename=$SUITE" \
    -o "APT::FTPArchive::Release::Architectures=${ARCHES[*]}" \
    -o "APT::FTPArchive::Release::Components=$COMPONENT" \
    -o "APT::FTPArchive::Release::Description=$SUITE_DESC" \
    release "$DIST" > "$DIST/Release.new"
  mv "$DIST/Release.new" "$DIST/Release"
  echo "Wrote $DIST/Release"

  # ---- sign ----
  if [ "$SIGN" -eq 1 ]; then
    : "${GPG_KEY_ID:?set GPG_KEY_ID (or use --no-sign)}"
    if [ -n "${GPG_PASSPHRASE:-}" ]; then
      gpgargs=(--batch --yes --pinentry-mode loopback --passphrase "$GPG_PASSPHRASE" --local-user "$GPG_KEY_ID" --armor)
    else
      gpgargs=(--yes --local-user "$GPG_KEY_ID" --armor)   # gpg prompts for the passphrase
    fi
    gpg "${gpgargs[@]}" --detach-sign --output "$DIST/Release.gpg" "$DIST/Release"
    gpg "${gpgargs[@]}" --clearsign   --output "$DIST/InRelease"   "$DIST/Release"
    gpg --verify "$DIST/Release.gpg" "$DIST/Release"
    gpg --verify "$DIST/InRelease"
    echo "Signed $DIST with $GPG_KEY_ID"
  fi
done

if [ "$SIGN" -ne 1 ]; then
  echo "NOTE: Release files are NOT signed. Sign dists/*/Release before publishing or apt will reject the repo."
fi
