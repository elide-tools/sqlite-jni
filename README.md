# sqlite-jni

Pre-built SQLite3 static library with Elide's JNI extensions baked into the amalgamation. Produces `libsqlite3elide.a` (Unix) / `sqlite3elide.lib` (Windows) for [Elide](https://github.com/elide-dev/runtime).

## SQLite Version

**3.54.1**, from [`elide-tools/sqlite`](https://github.com/elide-tools/sqlite) branch `elide/3.54.1` (pinned via the git submodule at `sqlite/`): upstream 3.54.1 plus two changes that keep LTO from emitting code references to the byte before a function, which post-link optimizers such as BOLT cannot process. `SQLITE_DYNAMIC` is a non-code sentinel, and destructors pass through an empty asm barrier before the `SQLITE_STATIC`/`SQLITE_TRANSIENT` checks.

The JNI shim (`jni/`) carries two `NativeDB.c` fixes from xerial/sqlite-jdbc 3.54.1.0: an already-open handle is not closed by a second open, and `serialize` releases the pinned array it acquired.

## Supported Platforms

| OS | Architecture | Target Triple | Compiler | Artifact |
|----|-------------|---------------|----------|----------|
| Linux | x86_64 (glibc 2.17+) | `x86_64-unknown-linux-gnu` | elide-toolchain clang | `libsqlite3elide-linux-amd64.tgz` |
| Linux | ARM64 (glibc 2.17+) | `aarch64-unknown-linux-gnu` | elide-toolchain clang | `libsqlite3elide-linux-arm64.tgz` |
| Linux | x86_64 (musl) | `x86_64-unknown-linux-musl` | elide-toolchain clang | `libsqlite3elide-linux-amd64-musl.tgz` |
| Linux | ARM64 (musl) | `aarch64-unknown-linux-musl` | elide-toolchain clang | `libsqlite3elide-linux-arm64-musl.tgz` |
| macOS 11+ | ARM64 | `arm64-apple-darwin` | elide-toolchain clang | `libsqlite3elide-macos-arm64.tgz` |
| macOS 11+ | x86_64 | `x86_64-apple-darwin` | Apple clang | `libsqlite3elide-macos-amd64.tgz` |
| Windows | x86_64 | `x86_64-pc-windows-msvc` | MSVC | `sqlite3elide-windows-amd64.tgz` |

## Build Standard

Linux and macOS ARM64 compile with the [elide-toolchain](https://github.com/elide-dev/toolchain) bundle pinned in `toolchain.env` (the version Elide builds with), downloaded by `scripts/fetch-toolchain.sh`, which checks its SHA-256 and GitHub build attestation. The flags are the toolchain's own component flags (`-O3 -g`, PIC, function/data sections, frame pointers, `-fstack-protector-strong`, `-fstack-clash-protection`, no strict aliasing/overflow). Per target:

- **Linux:** fat ThinLTO objects (`-flto=thin -ffat-lto-objects`: LLVM bitcode in `.llvm.lto` plus machine code), against the bundle's sysroots (glibc 2.17 floor). x86_64: `-march=x86-64-v3 -mtune=znver3 -fcf-protection=full` (CET: IBT and shadow stack). ARM64: `-march=armv8.2-a+crypto+crc+dotprod -mtune=generic -mbranch-protection=standard` (BTI and PAC).
- **macOS ARM64:** `-mcpu=apple-m1 -mbranch-protection=standard`, machine code only: Mach-O has no fat LTO objects, and pure bitcode would break links through Apple's `ld64`.
- **macOS x86_64:** the bundle has no build for this platform, so Apple clang compiles with the same flags and `-march=x86-64-v3`, machine code only.
- **Windows:** MSVC (`/O2 /Z7 /MT /GS /Gy /Gw /guard:cf`), without `/GL`, whose objects link only with the identical toolset.

`make check` (run in CI on every target) links `test/smoke.c` against the archive (with LTO on Linux), fails unless SQLite reports every option in `test/compile-options.txt`, and exercises FTS5, JSON, R-Tree and `ALTER TABLE ... DROP CONSTRAINT`. On Linux, `test/verify-linux.sh` also checks that each archive member carries bitcode and machine code from the toolchain's clang (no GCC), the CET/BTI notes and bitcode module flags, the exported JNI entry points, the glibc floor of the linked program, and that the linked program has no reference to the byte before a function (`test/check-fnref.py`).

## Release Artifact Layout

Each tarball contains:

```
lib/
  libsqlite3elide.a      (or sqlite3elide.lib on Windows)
include/
  sqlite3.h
  sqlite3ext.h
  sqlite3jni.h
```

## Versioning

Tags follow the format `v<sqlite-version>-<YYYYMMDD>`, e.g. `v3.54.1-20261215`. The SQLite version tracks upstream; the date suffix is the release date. Pushing a tag triggers CI to build all platforms and create a GitHub Release with artifacts, Sigstore bundles and SBOMs attached; each tarball also has GitHub build provenance and SBOM attestations.

## Building Locally

Requirements: a JDK (for `jni.h`), and on Linux the elide-toolchain bundle.

```bash
git submodule update --init

# Linux (or macOS ARM64 with darwin-arm64)
export TOOLCHAIN_HOME="$(scripts/fetch-toolchain.sh linux-amd64 /path/to/scratch)"
make install JAVA_HOME=$JAVA_HOME                     # TARGET defaults to the host's gnu triple
make check
make install check TARGET=x86_64-unknown-linux-musl JAVA_HOME=$JAVA_HOME

# macOS x86_64: Apple clang
make install check JAVA_HOME=$JAVA_HOME
```

On Windows, run `./build-windows.ps1` from PowerShell with `JAVA_HOME` set; it builds, packages and runs the smoke test.

Output is in `out/`; intermediate files in `build/<target>/`.

### Build Options

| Variable | Default | Description |
|----------|---------|-------------|
| `JAVA_HOME` | (required for `install`) | Path to JDK installation |
| `TOOLCHAIN_HOME` | (unset) | elide-toolchain bundle root; without it `CC` (default `cc`) compiles |
| `TARGET` | host | One of the target triples above (Unix) |
| `VERBOSE` | `no` | Print commands as they execute |

`make settings` prints the effective compiler and flags.

## SQLite Configure Flags

Matching the elide-toolchain's `sqlite3elide` component:

```
--enable-all --disable-debug --enable-static --disable-shared
--column-metadata --geopoly --memsys5 --scanstatus --update-limit
--with-tempstore=yes --disable-math --disable-tcl
--amalgamation-extra-src=sqlite3jni.c
```

## SQLite Compile Defines

Listed in `defines.txt` and passed to the compiler as `-D` on every platform (sqlite-jdbc's native library options plus `SQLITE_GVM_STATIC`). Math functions stay off (`--disable-math`).

## License

- **Build system** (Makefile, scripts, CI workflow): MIT
- **SQLite**: Public Domain
- **JNI wrapper** (`jni/sqlite3jni.c`, `jni/sqlite3jni.h`): ISC / MIT
