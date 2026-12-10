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
# Usage:
#   scripts/rebuild-index.sh [--add FILE.deb ...] [--no-sign]
#
#   --add FILE...  copy these .deb files into pool/ first (pool/main/<l>/<pkg>/)
#   --no-sign      do not sign Release (CI signs in a separate step)
#
# Signing (default) needs: GPG_KEY_ID and GPG_PASSPHRASE in the environment.
# Requires: dpkg-dev (dpkg-scanpackages, dpkg-deb), apt-utils (apt-ftparchive).

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

CODENAME="stable"
COMPONENT="main"
ARCHES=(amd64 arm64 armhf)
ORIGIN="Hyggshi OS"
LABEL="Hyggshi OS"
DESCRIPTION="Official APT repository for Hyggshi OS"

SIGN=1
ADD=()
while [ $# -gt 0 ]; do
  case "$1" in
    --no-sign) SIGN=0 ;;
    --add)
      shift
      while [ $# -gt 0 ] && [[ "$1" != --* ]]; do ADD+=("$1"); shift; done
      continue ;;
    -h|--help) sed -n '2,22p' "$0"; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; exit 2 ;;
  esac
  shift
done

for tool in dpkg-scanpackages dpkg-deb apt-ftparchive gzip; do
  command -v "$tool" >/dev/null || { echo "ERROR: $tool not found (install dpkg-dev apt-utils)" >&2; exit 1; }
done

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

# ---- 2. refuse to continue if the pool is empty (never publish an empty index) ----
if [ -z "$(find "pool/$COMPONENT" -name '*.deb' -print -quit 2>/dev/null)" ]; then
  echo "ERROR: no .deb files under pool/$COMPONENT, refusing to write an empty index" >&2
  exit 1
fi

# ---- 3. Packages / Packages.gz for every architecture ----
DIST="dists/$CODENAME"
for arch in "${ARCHES[@]}"; do
  dir="$DIST/$COMPONENT/binary-$arch"
  mkdir -p "$dir"
  # --arch matches *_<arch>.deb and *_all.deb; duplicates of one package keep the newest version
  dpkg-scanpackages --arch "$arch" "pool/$COMPONENT" /dev/null > "$dir/Packages.new" 2> "$dir/scan.log" || {
    cat "$dir/scan.log" >&2; exit 1; }
  # old versions of a package stay in pool/ on purpose; only the newest is indexed, so hide that warning
  grep -v -E 'dpkg-scanpackages: (warning|info)' "$dir/scan.log" >&2 || true
  rm -f "$dir/scan.log"
  mv "$dir/Packages.new" "$dir/Packages"
  gzip -9nc "$dir/Packages" > "$dir/Packages.gz"
  cat > "$dir/Release" <<EOF
Component: $COMPONENT
Origin: $ORIGIN
Label: $LABEL
Architecture: $arch
Description: $DESCRIPTION
EOF
  echo "binary-$arch: $(grep -c '^Package: ' "$dir/Packages") package(s)"
done

# empty source index, kept for compatibility with the previous layout
mkdir -p "$DIST/$COMPONENT/source"
: > "$DIST/$COMPONENT/source/Sources"
gzip -9nc "$DIST/$COMPONENT/source/Sources" > "$DIST/$COMPONENT/source/Sources.gz"
cat > "$DIST/$COMPONENT/source/Release" <<EOF
Component: $COMPONENT
Origin: $ORIGIN
Label: $LABEL
Architecture: source
Description: $DESCRIPTION
EOF

# ---- 4. Release ----
rm -f "$DIST/Release" "$DIST/Release.gpg" "$DIST/InRelease"
apt-ftparchive \
  -o "APT::FTPArchive::Release::Origin=$ORIGIN" \
  -o "APT::FTPArchive::Release::Label=$LABEL" \
  -o "APT::FTPArchive::Release::Codename=$CODENAME" \
  -o "APT::FTPArchive::Release::Architectures=${ARCHES[*]}" \
  -o "APT::FTPArchive::Release::Components=$COMPONENT" \
  -o "APT::FTPArchive::Release::Description=$DESCRIPTION" \
  release "$DIST" > "$DIST/Release.new"
mv "$DIST/Release.new" "$DIST/Release"
echo "Wrote $DIST/Release"

# ---- 5. sign ----
if [ "$SIGN" -eq 1 ]; then
  : "${GPG_KEY_ID:?set GPG_KEY_ID (or use --no-sign)}"
  : "${GPG_PASSPHRASE:?set GPG_PASSPHRASE (or use --no-sign)}"
  gpgargs=(--batch --yes --pinentry-mode loopback --passphrase "$GPG_PASSPHRASE" --local-user "$GPG_KEY_ID" --armor)
  gpg "${gpgargs[@]}" --detach-sign --output "$DIST/Release.gpg" "$DIST/Release"
  gpg "${gpgargs[@]}" --clearsign   --output "$DIST/InRelease"   "$DIST/Release"
  gpg --verify "$DIST/Release.gpg" "$DIST/Release"
  gpg --verify "$DIST/InRelease"
  echo "Signed with $GPG_KEY_ID"
else
  echo "NOTE: Release is NOT signed. Sign it before publishing or apt will reject the repo."
fi
