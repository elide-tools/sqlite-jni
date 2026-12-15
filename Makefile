# Copyright (c) 2024 Elide Technologies, Inc.
#
# Licensed under the MIT license (the "License"); you may not use this file except in compliance
# with the License. You may obtain a copy of the License at
#
#   https://opensource.org/license/mit/
#
# Unless required by applicable law or agreed to in writing, software distributed under the License is distributed on
# an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
# License for the specific language governing permissions and limitations under the License.

#
# Makefile: SQLite3 + JNI (Elide)
#
# Builds libsqlite3elide.a: SQLite with the sqlite-jni shim (jni/) appended to the amalgamation.
# Windows builds with build-windows.ps1 from the same option lists.
#
# Usage:
#   make install JAVA_HOME=/path/to/jdk [TOOLCHAIN_HOME=/path/to/elide-toolchain] [TARGET=triple]
#   make check                    Verify compile options and run the smoke test against out/
#   make clean
#
# TOOLCHAIN_HOME is an extracted elide-toolchain bundle (elide-dev/toolchain); its <triple>-clang
# carries the sysroot, lld and LLVM runtimes. Without it, CC (default: cc) compiles.
#
# TARGET (default: the host):
#   x86_64-unknown-linux-gnu, x86_64-unknown-linux-musl, aarch64-unknown-linux-gnu,
#   aarch64-unknown-linux-musl, arm64-apple-darwin, x86_64-apple-darwin
#

VERBOSE ?= no
REPO_ROOT := $(realpath $(dir $(lastword $(MAKEFILE_LIST))))
JOBS ?= $(shell nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 4)

ifeq ($(VERBOSE),yes)
RULE ?=
else
RULE ?= @
endif

HOST_OS := $(shell uname -s)
HOST_ARCH := $(shell uname -m)
ifeq ($(HOST_OS),Darwin)
  TARGET ?= $(if $(filter arm64,$(HOST_ARCH)),arm64,x86_64)-apple-darwin
else
  TARGET ?= $(if $(filter aarch64 arm64,$(HOST_ARCH)),aarch64,x86_64)-unknown-linux-gnu
endif

# ---- Compiler ----

ifneq ($(TOOLCHAIN_HOME),)
  CC := $(TOOLCHAIN_HOME)/bin/$(TARGET)-clang
  AR := $(TOOLCHAIN_HOME)/bin/llvm-ar
  RANLIB := $(TOOLCHAIN_HOME)/bin/llvm-ranlib
else
  CC ?= cc
  AR ?= ar
  RANLIB ?= ranlib
endif

# ---- Flags ----
# The elide-toolchain component flags (scripts/lib/flags.sh target_cflags at v2026.12.3: the cflags
# profile, cflags.local overlay and arch_flags), minus its warning set: SQLite builds with -w.

CFLAGS_BASE := -Qunused-arguments -g -O3 -fPIC -ffunction-sections -fdata-sections \
  -fstack-protector-strong -fexceptions -fasynchronous-unwind-tables -fno-omit-frame-pointer \
  -fno-strict-aliasing -fno-strict-overflow -fno-delete-null-pointer-checks -DELIDE

LINUX_LDFLAGS := -fuse-ld=lld -Wl,-z,relro -Wl,-z,now -Wl,-z,noexecstack -Wl,-z,separate-code \
  -Wl,--as-needed -Wl,--icf=safe -Wl,--build-id=sha1 -Wl,--hash-style=gnu -Wl,-O2

# Linux objects are fat ThinLTO (bitcode plus machine code). Darwin objects are machine code: the
# toolchain's darwin archives are pure bitcode, which Apple's ld64 rejects, and Elide's macOS
# links (cargo tests among them) do not all go through the bundle's ld64.lld.
LTO_FLAGS :=
TARGET_LDFLAGS :=
ifneq (,$(findstring -linux-,$(TARGET)))
  LTO_FLAGS := -flto=thin -ffat-lto-objects
  CFLAGS_BASE += $(LTO_FLAGS) -fstack-clash-protection -Wa,--noexecstack
  TARGET_LDFLAGS := $(LINUX_LDFLAGS)
endif
ifneq (,$(findstring -linux-musl,$(TARGET)))
  TARGET_LDFLAGS += -static
endif

ifneq (,$(filter x86_64-%-linux-gnu x86_64-%-linux-musl,$(TARGET)))
  CFLAGS_BASE += -march=x86-64-v3 -mtune=znver3 -fcf-protection=full
else ifneq (,$(filter aarch64-%-linux-gnu aarch64-%-linux-musl,$(TARGET)))
  CFLAGS_BASE += -march=armv8.2-a+crypto+crc+dotprod -mtune=generic -mbranch-protection=standard
else ifeq ($(TARGET),arm64-apple-darwin)
  CFLAGS_BASE += -mcpu=apple-m1 -mbranch-protection=standard -mmacosx-version-min=11.0
else ifeq ($(TARGET),x86_64-apple-darwin)
  CFLAGS_BASE += -march=x86-64-v3 -maes -mpclmul -mrdrnd -mmacosx-version-min=11.0
else
  $(error unsupported TARGET: $(TARGET))
endif

ifneq (,$(findstring -apple-darwin,$(TARGET)))
  export MACOSX_DEPLOYMENT_TARGET := 11.0
  LIBM :=
else
  LIBM := -lm
endif

# ---- SQLite options ----
# Configure options and SQLITE_* defines match the toolchain's sqlite3elide component and the
# compile options of sqlite-jdbc's native library; build-windows.ps1 reads defines.txt too.

SQLITE3_CONFIGURE := --enable-all --disable-debug --enable-static --disable-shared \
  --column-metadata --geopoly --memsys5 --scanstatus --update-limit --with-tempstore=yes \
  --amalgamation-extra-src=sqlite3jni.c --disable-math --disable-tcl

SQLITE3_DEFINES := $(addprefix -D,$(shell grep -v '^\#' $(REPO_ROOT)/defines.txt))

# ---- Directories ----

SRC_DIR := $(REPO_ROOT)/sqlite
BUILD_DIR := $(REPO_ROOT)/build/$(TARGET)
OUTPUT_DIR := $(REPO_ROOT)/out
CHECK_DIR := $(BUILD_DIR)/check

CFLAGS_SQLITE3 := $(CFLAGS_BASE) -w -I$(BUILD_DIR) $(SQLITE3_DEFINES)
LDFLAGS_SQLITE3 := $(CFLAGS_BASE) $(TARGET_LDFLAGS)

# ---- Targets ----

.PHONY: all install check clean distclean help settings

all: $(BUILD_DIR)/libsqlite3.a

$(BUILD_DIR)/Makefile: $(REPO_ROOT)/Makefile $(REPO_ROOT)/defines.txt $(REPO_ROOT)/jni/sqlite3jni.c $(REPO_ROOT)/jni/sqlite3jni.h
	@test -n "$(JAVA_HOME)" || { echo "JAVA_HOME is required (for jni.h)"; exit 1; }
	@echo "Configuring sqlite3 for $(TARGET)..."
	$(RULE)rm -rf $(BUILD_DIR) && mkdir -p $(BUILD_DIR)
	$(RULE)cp -f $(REPO_ROOT)/jni/sqlite3jni.c $(REPO_ROOT)/jni/sqlite3jni.h $(BUILD_DIR)/
	$(RULE)cp -f $(JAVA_HOME)/include/jni.h $(JAVA_HOME)/include/*/jni_md.h $(BUILD_DIR)/
	$(RULE)cd $(BUILD_DIR) && CC="$(CC)" AR="$(AR)" RANLIB="$(RANLIB)" \
		CFLAGS="$(CFLAGS_SQLITE3)" LDFLAGS="$(LDFLAGS_SQLITE3)" \
		$(SRC_DIR)/configure --prefix=$(BUILD_DIR)/install $(SQLITE3_CONFIGURE)

$(BUILD_DIR)/libsqlite3.a: $(BUILD_DIR)/Makefile
	@echo "Building sqlite3 for $(TARGET)..."
	$(RULE)$(MAKE) -C $(BUILD_DIR) -j$(JOBS) libsqlite3.a

install: $(BUILD_DIR)/libsqlite3.a
	$(RULE)rm -rf $(OUTPUT_DIR) && mkdir -p $(OUTPUT_DIR)/lib $(OUTPUT_DIR)/include
	$(RULE)cp -f $(BUILD_DIR)/libsqlite3.a $(OUTPUT_DIR)/lib/libsqlite3elide.a
	$(RULE)cp -f $(BUILD_DIR)/sqlite3.h $(SRC_DIR)/src/sqlite3ext.h $(REPO_ROOT)/jni/sqlite3jni.h $(OUTPUT_DIR)/include/
	@echo "Installed to $(OUTPUT_DIR)"

# Links the smoke test against out/ the way Elide does (LTO on Linux), runs it, and on Linux
# verifies the archive and the linked program (test/verify-linux.sh).
check: $(OUTPUT_DIR)/lib/libsqlite3elide.a
	$(RULE)mkdir -p $(CHECK_DIR)
	$(RULE)$(CC) $(CFLAGS_BASE) -I$(OUTPUT_DIR)/include -o $(CHECK_DIR)/smoke $(REPO_ROOT)/test/smoke.c \
		$(TARGET_LDFLAGS) $(if $(LTO_FLAGS),-rdynamic) -Wl,$(if $(findstring -apple-,$(TARGET)),-force_load,--whole-archive) \
		$(OUTPUT_DIR)/lib/libsqlite3elide.a $(if $(findstring -apple-,$(TARGET)),,-Wl,--no-whole-archive) -lpthread $(LIBM)
	$(RULE)$(CHECK_DIR)/smoke $(REPO_ROOT)/test/compile-options.txt $(CHECK_DIR)/smoke.db
ifneq (,$(findstring -linux-,$(TARGET)))
	$(RULE)TOOLCHAIN_HOME="$(TOOLCHAIN_HOME)" bash $(REPO_ROOT)/test/verify-linux.sh $(TARGET) \
		$(OUTPUT_DIR)/lib/libsqlite3elide.a $(CHECK_DIR)/smoke
endif

clean:
	$(RULE)rm -rf $(REPO_ROOT)/build $(OUTPUT_DIR)

distclean: clean

settings:
	@echo "TARGET:   $(TARGET)"
	@echo "CC:       $(CC)"
	@echo "CFLAGS:   $(CFLAGS_SQLITE3)"
	@echo "LDFLAGS:  $(LDFLAGS_SQLITE3)"

help:
	@echo "SQLite3 + JNI build system (Elide)"
	@echo ""
	@echo "  make install JAVA_HOME=... [TOOLCHAIN_HOME=...] [TARGET=...]   Build and package to out/"
	@echo "  make check [TOOLCHAIN_HOME=...] [TARGET=...]                   Verify out/"
	@echo "  make clean                                                     Remove build/ and out/"
	@echo "  make settings                                                  Print effective settings"
