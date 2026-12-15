# Copyright (c) 2026 Elide Technologies, Inc.
# SPDX-License-Identifier: MIT
#
# build-windows.ps1: sqlite3elide.lib for x86_64-pc-windows-msvc, with MSVC (Elide's Rust build
# targets the MSVC ABI and the elide-toolchain has no Windows bundle). Generates the amalgamation
# with Makefile.msc, then compiles it with the options the Unix Makefile uses, packages out/ and
# runs test/smoke.c against the result. Needs JAVA_HOME and Visual Studio with the C++ workload.

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
$top = Join-Path $root "sqlite"
$build = Join-Path $root "build\windows"
$out = Join-Path $root "out"

function Invoke-Checked([string]$exe, [string[]]$argv) {
  & $exe @argv
  if ($LASTEXITCODE -ne 0) { throw "$exe failed with exit code $LASTEXITCODE" }
}

if (-not (Get-Command cl.exe -ErrorAction SilentlyContinue)) {
  $vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -property installationPath
  Import-Module "$vs\Common7\Tools\Microsoft.VisualStudio.DevShell.dll"
  Enter-VsDevShell -VsInstallPath $vs -SkipAutomaticLocation -Arch amd64 -HostArch amd64
}
if (-not $env:JAVA_HOME) { throw "JAVA_HOME is required (for jni.h)" }

Remove-Item -Recurse -Force $build, $out -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force -Path $build, "$out\lib", "$out\include" | Out-Null
Copy-Item "$root\jni\sqlite3jni.c", "$root\jni\sqlite3jni.h", "$env:JAVA_HOME\include\jni.h", `
  "$env:JAVA_HOME\include\win32\jni_md.h" $build

Push-Location $build
try {
  # defines.txt, then what the Unix configure options define (--enable-all, --geopoly, --memsys5,
  # --scanstatus, --update-limit, --with-tempstore=yes, --disable-debug; math stays off).
  $defines = @(Get-Content "$root\defines.txt" | Where-Object { $_ -and -not $_.StartsWith("#") })
  $defines += "SQLITE_ENABLE_BYTECODE_VTAB", "SQLITE_ENABLE_CARRAY", "SQLITE_ENABLE_DBPAGE_VTAB",
    "SQLITE_ENABLE_FTS4", "SQLITE_ENABLE_GEOPOLY", "SQLITE_ENABLE_MEMSYS5", "SQLITE_ENABLE_PREUPDATE_HOOK",
    "SQLITE_ENABLE_SESSION", "SQLITE_ENABLE_STMT_SCANSTATUS", "SQLITE_ENABLE_UPDATE_DELETE_LIMIT",
    "SQLITE_TEMP_STORE=2"
  $defineFlags = @($defines | ForEach-Object { "-D$_" })

  # The parser and keyword hash are generated for the same feature flags the library compiles with.
  Invoke-Checked nmake @("/nologo", "/f", "$top\Makefile.msc", "TOP=$top", "NO_LINEMACROS=1",
    "EXTRA_SRC=sqlite3jni.c", "OPT_FEATURE_FLAGS=$($defineFlags -join ' ')", "sqlite3.c")

  # Static CRT as before; /Gy /Gw are function and data sections, /Z7 keeps debug info in the object,
  # /GS and /guard:cf are MSVC's stack protector and control-flow guard. No /GL: LTCG objects only
  # link with the identical MSVC toolset.
  $cflags = @("/nologo", "/c", "/O2", "/Oy-", "/Z7", "/MT", "/GS", "/Gy", "/Gw", "/guard:cf", "/fp:precise",
    "/W0", "/I.", "-DSQLITE_OS_WIN=1", "-DNDEBUG") + $defineFlags + @("sqlite3.c")
  Invoke-Checked cl.exe $cflags
  Invoke-Checked lib.exe @("/nologo", "/OUT:sqlite3elide.lib", "sqlite3.obj")

  Copy-Item sqlite3elide.lib "$out\lib\"
  Copy-Item sqlite3.h "$out\include\"
  Copy-Item "$top\src\sqlite3ext.h", "$root\jni\sqlite3jni.h" "$out\include\"

  # Smoke test: compile options, FTS5, JSON, R-Tree, ALTER TABLE ... DROP CONSTRAINT.
  Invoke-Checked cl.exe @("/nologo", "/O2", "/MT", "/guard:cf", "/I$out\include", "$root\test\smoke.c",
    "$out\lib\sqlite3elide.lib", "/Fe:smoke.exe")
  Invoke-Checked .\smoke.exe @("$root\test\compile-options.txt", "$build\smoke.db")
  $symbols = & dumpbin.exe /nologo /linkermember:1 "$out\lib\sqlite3elide.lib" | Out-String
  foreach ($s in "sqlite_set_1authorizer", "sqlite_clear_1authorizer", "sqlite__1open_1utf8") {
    if ($symbols -notmatch "\b$s\b") { throw "sqlite3elide.lib does not export $s" }
  }
} finally {
  Pop-Location
}
Write-Host "Installed to $out"
