#!/usr/bin/env bash
# Copyright (c) 2026 Elide Technologies, Inc.
# SPDX-License-Identifier: MIT
#
# fetch-toolchain.sh PLATFORM DEST
#
# Downloads the elide-toolchain bundle pinned in toolchain.env for PLATFORM (linux-amd64,
# linux-arm64, darwin-arm64), checks its SHA-256 and GitHub build attestation, and extracts what a
# C build needs (clang, lld, LLVM tools, clang's resource directory, the sysroots) into DEST.
# Prints the bundle root (pass it as TOOLCHAIN_HOME). Set VERIFY_ATTESTATION=no to skip the
# attestation check (needs an authenticated gh).
set -euo pipefail

platform="$1" dest="$2"
here="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=../toolchain.env
. "$here/../toolchain.env"
var="TOOLCHAIN_SHA256_$(printf '%s' "$platform" | tr 'a-z-' 'A-Z_')"
sha256="${!var:?no pin for $platform in toolchain.env}"
name="elide-toolchain-$TOOLCHAIN_VERSION-$platform.tar.xz"
url="https://github.com/elide-dev/toolchain/releases/download/v$TOOLCHAIN_VERSION/$name"

mkdir -p "$dest"
archive="$dest/$name"
if [ ! -f "$archive" ]; then
  curl -fsSL --retry 3 -o "$archive.part" "$url" >&2
  mv "$archive.part" "$archive"
fi
if command -v sha256sum >/dev/null; then
  echo "$sha256  $archive" | sha256sum -c - >&2
else
  echo "$sha256  $archive" | shasum -a 256 -c - >&2
fi
if [ "${VERIFY_ATTESTATION:-yes}" != no ]; then
  gh attestation verify "$archive" --repo elide-dev/toolchain >&2
fi

case "$platform" in
  linux-amd64) triples="x86_64-unknown-linux-gnu x86_64-unknown-linux-musl" ;;
  linux-arm64) triples="aarch64-unknown-linux-gnu aarch64-unknown-linux-musl" ;;
  darwin-arm64) triples="" ;;
  *) echo "unsupported platform: $platform" >&2; exit 1 ;;
esac
members=("elide-toolchain/bin/*" "elide-toolchain/lib/clang/*" "elide-toolchain/share/*")
for t in $triples; do members+=("elide-toolchain/lib/$t/*" "elide-toolchain/sysroot/$t/*"); done
wildcards=()
if tar --version 2>/dev/null | grep -q GNU; then wildcards=(--wildcards); fi
tar -xJf "$archive" -C "$dest" ${wildcards[@]+"${wildcards[@]}"} "${members[@]}" >&2
rm -f "$archive"
echo "$dest/elide-toolchain"
