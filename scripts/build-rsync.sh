#!/usr/bin/env bash
# Build rsync from a release tarball into a prefix dir.
# Usage: build-rsync.sh <version> <tarball> <prefix>  ->  produces <prefix>/rsync
#
# IMPORTANT: extended-attribute support must be compiled in (it is, in every
# distro build of rsync). The 3.4.3 --compare-dest re-copy symptom only appears
# when xattr support is present, because the regression makes the attribute
# comparison against the relative (../) basis path fail. We therefore leave
# acl/xattr enabled and only disable optional compression/checksum/doc bits to
# keep the build dependencies minimal (rsync bundles zlib + popt).
set -euo pipefail

VERSION="$1"
TARBALL="$2"
PREFIX="$3"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

tar -xzf "$TARBALL" -C "$work"
src="$work/rsync-$VERSION"
[ -d "$src" ] || src="$(find "$work" -maxdepth 1 -type d -name 'rsync-*' | head -1)"

cd "$src"
./configure \
  --disable-md2man \
  --disable-zstd \
  --disable-lz4 \
  --disable-xxhash \
  --disable-openssl \
  >configure.out 2>&1 || { echo "configure failed:"; tail -20 configure.out; exit 1; }

# Fail loudly if xattr support did not get compiled in — otherwise the
# demonstration would silently under-report the bug.
if ! grep -qi 'support extended attributes... Using' configure.out; then
  echo "ERROR: rsync $VERSION was configured WITHOUT xattr support;" >&2
  echo "       the --compare-dest symptom needs it. Install libc6-dev" >&2
  echo "       (and optionally libacl1-dev/libattr1-dev) and retry." >&2
  grep -i 'extended attributes' configure.out >&2 || true
  exit 1
fi

make -j"$(nproc 2>/dev/null || echo 2)" rsync >make.out 2>&1 || { echo "make failed:"; tail -20 make.out; exit 1; }

mkdir -p "$PREFIX"
cp rsync "$PREFIX/rsync"
echo "built: $("$PREFIX/rsync" --version | head -1)  [$(grep -i 'extended attributes' configure.out | sed 's/^checking //')]"
