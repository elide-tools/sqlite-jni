#!/usr/bin/env bash
# Copyright (c) 2026 Elide Technologies, Inc.
# SPDX-License-Identifier: MIT
#
# verify-linux.sh TARGET ARCHIVE PROGRAM
#
# Checks a Linux libsqlite3elide.a against the elide-toolchain standard, and PROGRAM (the smoke
# test, LTO-linked against it): fat ThinLTO members built by the toolchain's clang, control-flow
# markers, exported JNI authorizer entry points, the glibc floor, and no function-1 references.
# Needs TOOLCHAIN_HOME.
set -euo pipefail

target="$1" archive="$2" program="$3"
bin="${TOOLCHAIN_HOME:?TOOLCHAIN_HOME is required}/bin"
here="$(cd "$(dirname "$0")" && pwd)"
glibc_floor=2.17
failed=0

fail() { echo "FAIL: $*" >&2; failed=1; }
pass() { echo "ok: $*"; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
(cd "$work" && "$bin/llvm-ar" x "$archive")
members=("$work"/*.o)
[ -e "${members[0]}" ] || { echo "FAIL: no members in $archive" >&2; exit 1; }

for o in "${members[@]}"; do
  m="$(basename "$o")"
  sections="$("$bin/llvm-readelf" -S --wide "$o")"
  grep -q ' \.llvm\.lto ' <<< "$sections" && pass "$m: ThinLTO bitcode (.llvm.lto)" || fail "$m: no .llvm.lto bitcode"
  text="$(sed 's/^ *\[ *[0-9]*\]//' <<< "$sections" | awk '$1 ~ /^\.text/ && $5 !~ /^0+$/ {n++} END {print n+0}')"
  [ "$text" -gt 0 ] && pass "$m: machine code ($text .text sections)" || fail "$m: no machine code"

  comment="$("$bin/llvm-readelf" -p .comment "$o" 2>/dev/null || true)"
  if grep -q 'GCC' <<< "$comment"; then fail "$m: GCC in .comment"; fi
  grep -q 'clang version 23' <<< "$comment" && pass "$m: $(grep -o 'clang version [^ ]*' <<< "$comment" | head -1)" \
    || fail "$m: not built by the toolchain's clang (.comment: $comment)"

  notes="$("$bin/llvm-readelf" -n "$o")"
  case "$target" in
    x86_64-*) want="IBT SHSTK" ;;
    aarch64-*) want="BTI PAC" ;;
  esac
  for f in $want; do
    grep -Eq "(feature|AArch64 feature): .*\b$f\b" <<< "$notes" && pass "$m: $f marker" || fail "$m: no $f marker"
  done

  # LTO links use the bitcode: it must carry the module flags that become the same markers.
  "$bin/llvm-objcopy" --dump-section ".llvm.lto=$o.bc" "$o" "$work/discard"
  flags="$("$bin/llvm-dis" "$o.bc" -o - | grep -Eo '"(cf-protection-(branch|return)|branch-target-enforcement|sign-return-address)", i32 [1-9]' | sort -u | xargs || true)"
  case "$target" in
    x86_64-*) wantbc="cf-protection-branch cf-protection-return" ;;
    aarch64-*) wantbc="branch-target-enforcement sign-return-address" ;;
  esac
  for f in $wantbc; do
    grep -q "$f" <<< "$flags" && pass "$m: bitcode $f" || fail "$m: bitcode lacks $f"
  done
done

symbols="$("$bin/llvm-nm" --defined-only --extern-only --just-symbol-name "$archive")"
for s in sqlite_set_1authorizer sqlite_clear_1authorizer sqlite__1open_1utf8 sqlite3_open_v2; do
  grep -Fxq "$s" <<< "$symbols" && pass "exports $s" || fail "missing $s"
done

case "$target" in
  x86_64-*) cf=(--require shstk --require ibt) ;;
  aarch64-*) cf=(--require bti) ;;
esac
if [[ "$target" == *-linux-gnu ]]; then
  # musl's libc.a and startup objects carry no markers (toolchain docs/reference.md), so only gnu
  # programs can keep them.
  "$bin/elide-toolchain" check-cf "${cf[@]}" "$program" || fail "control-flow markers lost in $program"

  newest="$("$bin/llvm-readelf" -V --wide "$program" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/GLIBC_//' | sort -V | tail -1)"
  if [ -z "$newest" ]; then
    fail "$program: no glibc version needs"
  elif [ "$(printf '%s\n%s\n' "$newest" "$glibc_floor" | sort -V | tail -1)" != "$glibc_floor" ]; then
    fail "$program needs GLIBC_$newest (floor $glibc_floor)"
  else
    pass "$program: newest glibc symbol version GLIBC_$newest (floor $glibc_floor)"
  fi
fi

python3 -I "$here/check-fnref.py" "$bin/llvm-objdump" "$bin/llvm-nm" "$bin/llvm-readelf" "$program" \
  || fail "function-1 references in $program"

[ "$failed" = 0 ] && echo "verify-linux: $target ok" || { echo "verify-linux: $target FAILED" >&2; exit 1; }
