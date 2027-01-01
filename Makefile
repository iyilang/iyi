all: ##

-include Makefile.local # for optional local options e.g. threads

hosted ?= ## Build the compiler written in Crystal, which the gates compare with, and not iyi

ifeq ($(strip $(hosted)),)

# iyi is built by an iyi: the release seed.lock names, or the compiler `seed`
# is the path of. No Crystal and no LLVM is asked for.
#
# The seed compiles this source, what comes out compiles it again, and that
# second compiler is the one that is used and packed: its code is written by
# this source and not by the seed. A package is made only when a third one,
# built by the second, is the same byte for byte.
#
# With `hosted=1` everything below the `else` is read instead: the compiler
# written in Crystal, which bench/ compares this one with. It is in no package.

## Build iyi with the release seed.lock names, then run a program with ./bin/iyi
##   $ make
## Build it with a compiler that is here already
##   $ make seed=/path/to/bin/iyi
## Install it
##   $ make && sudo make install_iyi
## Make the archive a release publishes
##   $ make iyi-tarball
## Build the compiler written in Crystal, which the gates compare with
##   $ make hosted=1

seed    ?= ## Path of the iyi that builds this one (default: the release seed.lock names)
threads ?= 4## Threads of each compile (default: 4)
target  ?= ## With iyi_for: the triple of the system it builds iyi for

O       := .build
INSTALL ?= /usr/bin/install
DESTDIR ?=
PREFIX  ?= /usr/local
BINDIR  ?= $(PREFIX)/bin
DATADIR ?= $(PREFIX)/share

IYI_VERSION := $(shell cat src/IYI_VERSION)
# Linux names the processor aarch64 that every archive calls arm64.
IYI_PACKAGE := iyi-$(IYI_VERSION)-$(shell uname -s | tr A-Z a-z)-$(shell uname -m | sed s/aarch64/arm64/)

LIBRARY_SOURCES  := $(shell find src/iyi src/std -type f)
COMPILER_SOURCES := $(shell find src/compiler -name '*.iyi' -o -name '*.ir') $(wildcard src/compiler/command/guide/*.md) src/IYI_VERSION

export THREADS := $(threads)

.PHONY: all iyi iyi-fetch iyi-perf
all: iyi iyi-fetch iyi-perf

iyi: $(O)/iyi ## Build iyi, runnable as ./bin/iyi [default, with iyi-fetch]

iyi-fetch: $(O)/iyi-fetch ## Build the HTTPS fetch helper

iyi-perf: $(O)/iyi-perf ## Build the allocation comparison helper

$(O)/stage1/iyi: $(COMPILER_SOURCES) seed.lock
	sh scripts/stage.sh "$(strip $(seed))" $@ src/compiler/stage1.iyi seed

$(O)/stage2/iyi: $(O)/stage1/iyi $(LIBRARY_SOURCES)
	sh scripts/stage.sh $(CURDIR)/$< $@ src/compiler/stage1.iyi

$(O)/stage3/iyi: $(O)/stage2/iyi
	sh scripts/stage.sh $(CURDIR)/$< $@ src/compiler/stage1.iyi

# Moved into place, so that one that runs goes on as it was. The compiler
# written in Crystal stands there after a `hosted=1`: whatever is not stage
# two is replaced, however new it is.
ifneq ($(shell cmp -s $(O)/stage2/iyi $(O)/iyi && echo same),same)
.PHONY: $(O)/iyi
endif
$(O)/iyi: $(O)/stage2/iyi
	cp "$<" "$@.new" && mv -f "$@.new" "$@"
	@echo "built $@: run it as ./bin/iyi"

$(O)/fetch/iyi-fetch: $(O)/stage2/iyi tools/iyi-fetch/fetch.iyi
	sh scripts/stage.sh $(CURDIR)/$< $@ tools/iyi-fetch/fetch.iyi

$(O)/iyi-fetch: $(O)/fetch/iyi-fetch
	cp "$<" "$@.new" && mv -f "$@.new" "$@"

$(O)/perf/iyi-perf: $(O)/stage2/iyi tools/iyi-perf/perf.iyi $(LIBRARY_SOURCES)
	sh scripts/stage.sh $(CURDIR)/$< $@ tools/iyi-perf/perf.iyi

$(O)/iyi-perf: $(O)/perf/iyi-perf
	cp "$<" "$@.new" && mv -f "$@.new" "$@"

.PHONY: fixed_point
fixed_point: $(O)/stage3/iyi ## Check that iyi, built by itself, is the same byte for byte
	cmp "$(O)/stage2/iyi" "$(O)/stage3/iyi"
	@echo "fixed point: iyi, built by itself, is the same byte for byte"

.PHONY: iyi_for
iyi_for: $(O)/iyi ## Build iyi for another system (target=TRIPLE), to be the seed of the first build there
	@test -n "$(strip $(target))" || { echo "iyi_for needs the system: make iyi_for target=aarch64-linux-gnu"; exit 1; }
	STAGE_TARGET="$(strip $(target))" sh scripts/stage.sh $(CURDIR)/$(O)/stage2/iyi $(O)/for/$(strip $(target))/iyi src/compiler/stage1.iyi

.PHONY: test iyi_test
test: iyi_test

iyi_test: $(O)/iyi ## Run iyi's own tests (test/)
	$(O)/iyi test test/

.PHONY: format
format: $(O)/iyi ## Format sources (check=1: only say what would change)
# bench/fixtures holds texts a formatter would spoil: hosted=1's `format` names them.
	git -c safe.directory='*' ls-files -z --cached --others --exclude-standard '*.iyi' ':!:bench/fixtures/**' \
	  | xargs -0 $(O)/iyi fmt$(if $(check), --check)

.PHONY: install_iyi
install_iyi: $(O)/iyi $(O)/iyi-fetch $(O)/iyi-perf ## Install iyi and its library at DESTDIR
# The library is replaced, not merged into: a file an older install left is
# still found by an import. What installs before 0.23.0 had beside `iyi`, the
# build daemon and the other compiler, go with them.
	rm -rf "$(DESTDIR)$(DATADIR)/iyi"
	rm -f "$(DESTDIR)$(BINDIR)/iyi-daemon" "$(DESTDIR)$(BINDIR)/iyi-native" "$(DESTDIR)$(BINDIR)/iyi-hosted"
	$(INSTALL) -d -m 0755 "$(DESTDIR)$(BINDIR)" "$(DESTDIR)$(DATADIR)/iyi/src" "$(DESTDIR)$(DATADIR)/licenses/iyi"
	$(INSTALL) -m 0755 "$(O)/iyi" "$(DESTDIR)$(BINDIR)/iyi"
	$(INSTALL) -m 0755 "$(O)/iyi-fetch" "$(DESTDIR)$(BINDIR)/iyi-fetch"
	$(INSTALL) -m 0755 "$(O)/iyi-perf" "$(DESTDIR)$(BINDIR)/iyi-perf"
	cp -R -p src/iyi src/std "$(DESTDIR)$(DATADIR)/iyi/src/"
	$(INSTALL) -m 0644 LICENSE NOTICE.md src/compiler/mod/GO_LICENSE "$(DESTDIR)$(DATADIR)/licenses/iyi/"

.PHONY: uninstall_iyi
uninstall_iyi: ## Remove what install_iyi installed
	rm -f "$(DESTDIR)$(BINDIR)/iyi" "$(DESTDIR)$(BINDIR)/iyi-fetch" "$(DESTDIR)$(BINDIR)/iyi-perf"
	rm -rf "$(DESTDIR)$(DATADIR)/iyi" "$(DESTDIR)$(DATADIR)/licenses/iyi"

# The same layout in a file somebody can download. Relocatable, because the
# compiler finds its library relative to itself.
.PHONY: iyi-tarball
iyi-tarball: fixed_point $(O)/iyi $(O)/iyi-fetch $(O)/iyi-perf ## Make the archive a release publishes, at .build
	@commit=$$(git rev-parse --short=10 HEAD 2>/dev/null) || exit 0; $(O)/iyi version | grep -qF "($$commit " || \
	  { echo "$(O)/iyi was built from another commit than $$commit: make clean, then make iyi-tarball"; exit 1; }
	rm -rf "$(O)/iyi-package"
	$(MAKE) install_iyi DESTDIR="$(CURDIR)/$(O)/iyi-package" PREFIX=""
	$(INSTALL) -m 0644 README.md SPEC.md BENCHMARKS.md INSTALL.md "$(O)/iyi-package/share/iyi/"
	cp -R -p samples/iyi "$(O)/iyi-package/share/iyi/samples"
# A sample that was built here left its program beside it, and one with a
# dependency the artifacts of it.
	find "$(O)/iyi-package/share/iyi/samples" \( -name lib -o -name mods \) -type d -prune -exec rm -rf {} +
	find "$(O)/iyi-package/share/iyi/samples" -type f -perm -u+x -delete
	find "$(O)/iyi-package/share/iyi/samples" -type d -empty -delete
	sh scripts/package-closed.sh "$(O)/iyi-package"
# COPYFILE_DISABLE, because Apple's tar otherwise writes the extended attributes of `f` as a file `._f` beside it and does
# not list them: 0.22.0's darwin archive had 2,074.
	COPYFILE_DISABLE=1 tar -czf "$(O)/$(IYI_PACKAGE).tar.gz" -C "$(O)/iyi-package" .
	@echo "wrote $(O)/$(IYI_PACKAGE).tar.gz"

.PHONY: clean
clean: ## Clean up built directories and files
	rm -rf $(O)

.PHONY: help
help: ## Show this help
	@echo
	@printf '\033[34mtargets:\033[0m\n'
	@awk '/^else # hosted/ { exit } /^[a-zA-Z_-]+:.*## / { split($$0, a, ":"); sub(/.*## /, ""); printf "  \033[36m%-15s\033[0m %s\n", a[1], $$0 }' Makefile | sort
	@echo
	@printf '\033[34moptional variables:\033[0m\n'
	@awk '/^else # hosted/ { exit } /^[a-zA-Z_-]+ *\?=.*## / { split($$0, a, " "); sub(/.*## /, ""); printf "  \033[36m%-15s\033[0m %s\n", a[1], $$0 }' Makefile | sort
	@echo
	@printf '\033[34mrecipes:\033[0m\n'
	@awk '/^else # hosted/ { exit } /^## [a-zA-Z]/ { sub(/^## /, ""); printf "  \033[36m%s\033[0m\n", $$0 } /^##  / { sub(/^## /, ""); print }' Makefile

else # hosted

# Populate pinned upstream files before parse-time source and version reads.
ifneq ($(strip $(if $(MAKECMDGOALS),$(filter-out clean clean_crystal clean_man clean_cache help,$(MAKECMDGOALS)),all)),)
ifneq ($(shell sh scripts/crystal-upstream.sh),ok)
$(error the files iyi takes unchanged from Crystal are not in place: the lines above say why and what to do)
endif
endif

# Recipes for this Makefile

## Build the compiler and `iyi`, then run a program with ./bin/iyi
##   $ make
## Build the compiler with progress output
##   $ make progress=1
## Clean up built files then build the compiler
##   $ make clean crystal
## Build the compiler in release mode
##   $ make crystal release=1
## Build all assets for a package install (compiler and manpages)
##   $ make build
## Build and install crystal package
##   $ make build && sudo make install
## Run tests
##   $ make test
## Run stdlib tests
##   $ make std_spec
## Run compiler tests
##   $ make compiler_spec
## Run generators (Unicode, SSL config, ...)
##   $ make -B generate_data

CRYSTAL ?= crystal## which previous crystal compiler use

release            ?= ## Compile in release mode
stats              ?= ## Enable statistics output
progress           ?= ## Enable progress output
threads            ?= ## Maximum number of threads to use
debug              ?= ## Add symbolic debug info
verbose            ?= ## Run specs in verbose mode
junit_output       ?= ## Path to output junit results
static             ?= ## Enable static linking
target             ?= ## Cross-compilation target
check              ?= ## Enable only check when running format
order              ?= random## Enable order for spec execution (values: "default" | "random" | seed number)
deref_symlinks     ?= ## Dereference symbolic links for `make install`
sequential_codegen ?= $(if $(filter 0,$(supports_mt)),true,)## Enforce sequential codegen in compiler builds.

O            := .build
# iyi: the two version files are compiled in with `read_file`, so a build that
# does not depend on them says the old number after the number changes.
SOURCES      := $(shell find src -name '*.cr') src/VERSION src/IYI_VERSION $(wildcard src/compiler/command/guide/*.md)
SPEC_SOURCES := $(shell find spec -name '*.cr')
MAN1PAGES    := $(patsubst doc/man/%.adoc,man/%.1,$(wildcard doc/man/*.adoc))
override FLAGS += -D strict_multi_assign -D preview_overload_order $(if $(release),--release )$(if $(stats),--stats )$(if $(progress),--progress )$(if $(threads),--threads $(threads) )$(if $(debug),-d )$(if $(static),--static )$(if $(LDFLAGS),--link-flags="$(LDFLAGS)" )$(if $(target),--cross-compile --target $(target) )
# iyi: -Dwithout_iconv because iyi's String has no encoding conversion, so the
# compiler asks libiconv for nothing.
#
# -Dgc_none was not viable here for a long time, and the reason was never a
# collector. It was one byte. `String::Builder` grew its buffer to
# `real_bytesize + count` while `to_s` writes the string's terminator at
# `@buffer[real_bytesize]`, so a string whose final size landed exactly on its
# capacity had its terminator written one byte outside its allocation, and the
# reclaiming shrink was skipped because the capacity was not bigger than what
# was needed. bdw-gc rounds a block up and never reissues an address something
# still points at, so under the collector every program was correct. Plain
# `malloc` returns exactly the size asked for, and the next allocation
# overwrote the byte.
#
# What that looked like from outside: a 116-byte mangled function name in a
# 128-byte block, needing 129, clean at `target_def_fun` and corrupt at the
# same address by `check_mod_fun`, LLVM's `strlen` reading into the next
# allocation, and `samples/iyi/collections.iyi` failing to link 10 runs out of
# 10. Four mechanisms were written down before it and all four were wrong:
# invalid IR, a dropped symbol, an empty link line, and parallel codegen. The
# switch two lines below removes the parallel half and changed nothing, 5/5
# either way, which is what finally ruled threading out.
#
# Fixed in src/string/builder.cr, and measured: the same sample now builds 0
# failures in 10 runs with a fresh cache each, every sample builds, and the
# collector-free compiler links libLLVM and libSystem only. bench/collector_
# free_floor.sh is the gate, and it fails if the reservation is removed again.
#
# The compiler still builds with bdw-gc by default, and that is now a trade
# with numbers on it rather than a limit. Collector-free against default, zero
# failures in ten runs each: the 7,207-line generated project 598MB peak
# against 464MB, the compiler's own source 7,430MB against 5,702MB, wall time
# within noise both times. So it is 29% more peak memory for one fewer library
# on a binary whose floor already permits libc, and flipping this is a one-line
# change here whenever that is judged worth taking. What this note no longer
# says is that a collector is required: it is not, and the bug it was hiding
# was in the standard library the whole time.
override COMPILER_FLAGS += -Dwithout_openssl -Dwithout_zlib -Dwithout_iconv$(if $(sequential_codegen), -Dwithout_mt,)

# The collector choice, and it is deliberately not in COMPILER_FLAGS, because
# the shipped binary and the spec harness want opposite answers.
#
# `-Dgc_none` is the default because the objective is a compiler carrying no
# ancestor library, and `libgc` was the last one that was not a deliberate
# toolchain choice. `src/gc/none.cr` never frees, so peak memory is a function
# of how much a process allocates: a compiler invocation compiles one program
# and exits, measured at 598MB against 464MB on the 7,207-line project and
# 7,430MB against 5,702MB self-hosting.
#
# `compiler_spec` is the opposite shape. It compiles thousands of programs
# inside one long-lived process, and with no collector that process was
# `Killed` on CI, `Error 137`, which is the honest upper bound on an allocator
# that never frees rather than a bug. So the harness keeps bdw-gc and the
# binaries do not, which is the same split SPEC.md III.9 draws between the
# compiler and the programs it builds.
#
# `collector=1` puts bdw-gc back on the binaries too, and is the configuration
# every number above was measured against.
BINARY_GC_FLAGS := $(if $(collector),,-Dgc_none)
SPEC_WARNINGS_OFF := --exclude-warnings spec/std --exclude-warnings spec/compiler --exclude-warnings spec/primitives --exclude-warnings src/float/printer --exclude-warnings src/random.cr
override SPEC_FLAGS += $(if $(verbose),-v )$(if $(junit_output),--junit_output $(junit_output) )$(if $(order),--order=$(order) )
IYI_CONFIG_LIBRARY_PATH := '$$ORIGIN/../lib/iyi'
ifndef IYI_CONFIG_BUILD_COMMIT
	IYI_CONFIG_BUILD_COMMIT := $(shell git rev-parse --short HEAD 2> /dev/null)
endif
IYI_CONFIG_PATH := '$$ORIGIN/../share/crystal/src'
ifndef BASE_CRYSTAL_VERSION
	BASE_CRYSTAL_VERSION := $(shell $(CRYSTAL) env CRYSTAL_VERSION)
endif
ifndef CRYSTAL_VERSION
	CRYSTAL_VERSION := $(shell cat src/VERSION)
endif
ifndef SOURCE_DATE_EPOCH
	SOURCE_DATE_EPOCH := $(shell (cat src/SOURCE_DATE_EPOCH || (git show -s --format=%ct HEAD || stat -c "%Y" Makefile ||stat -f "%m" Makefile)) 2> /dev/null)
endif
check_lld := command -v ld.lld >/dev/null && case "$$(uname -s)" in MINGW32*|MINGW64*|Linux) echo 1;; esac
ifeq ($(shell $(check_lld)),1)
  EXPORT_CC ?= CC="$(CC) -fuse-ld=lld"
endif
override EXPORTS += \
  IYI_CONFIG_BUILD_COMMIT="$(IYI_CONFIG_BUILD_COMMIT)" \
  IYI_CONFIG_BUILD_INPUTS="$(IYI_CONFIG_BUILD_INPUTS)" \
  IYI_CONFIG_PATH=$(IYI_CONFIG_PATH) \
  SOURCE_DATE_EPOCH="$(SOURCE_DATE_EPOCH)"
override EXPORTS_BUILD += \
	$(EXPORT_CC) \
	IYI_CONFIG_LIBRARY_PATH=$(IYI_CONFIG_LIBRARY_PATH)
SHELL = sh

manpages_gz := $(patsubst %.1,%.1.gz,$(MAN1PAGES))

ifndef LLVM_CONFIG
  LLVM_CONFIG := $(shell src/llvm/ext/find-llvm-config.sh)
endif
ifeq ($(LLVM_VERSION),)
  LLVM_VERSION := $(if $(LLVM_CONFIG),$(shell "$(LLVM_CONFIG)" --version 2> /dev/null))
endif
ifndef IYI_CONFIG_BUILD_INPUTS
	IYI_CONFIG_BUILD_INPUTS := $(shell python3 scripts/build_inputs.py --llvm-version "$(LLVM_VERSION)" --crystal-version "$(BASE_CRYSTAL_VERSION)" --flags "$(FLAGS) $(COMPILER_FLAGS) $(BINARY_GC_FLAGS)" 2>/dev/null)
endif

# FIXME: Crystal docker images before 1.8 can't build a functional compiler
# with MT because the bundled LLVM version is buggy (roughly LLVM < 15)
# See https://github.com/crystal-lang/crystal/pull/16380
supports_mt := $(if $(filter 1.8.0,$(shell printf "%s\n%s" "1.8.0" "$(BASE_CRYSTAL_VERSION)" | sort -V | tail -n1)),0,1)

LLVM_EXT_DIR = src/llvm/ext
LLVM_EXT_OBJ = $(LLVM_EXT_DIR)/llvm_ext.o
CXXFLAGS     += $(if $(debug),-g -O0)

# MSYS2 support (native Windows should use `Makefile.win` instead)
ifeq ($(OS),Windows_NT)
EXE     := .exe
WINDOWS := 1
else
EXE     :=
WINDOWS :=
endif
CRYSTAL_BIN := crystal$(EXE)
# The build daemon must be single-threaded: it forks a child per build, and only
# the forking thread survives a fork, so a multi-threaded runtime would hand the
# child a broken one. `crystal daemon start` execs this binary.
CRYSTAL_DAEMON_BIN := crystal-daemon$(EXE)
# iyi: its own server, because a daemon is the compiler it was built from. `iyi`
# and `crystal` are one compiler with two preludes and two command surfaces, and
# `iyi daemon start` looks for a sibling named after the binary that was typed.
IYI_DAEMON_BIN := iyi-daemon$(EXE)
IYI_FETCH_BIN := iyi-fetch$(EXE)
# iyi: the compiler written in iyi, built by the one written in Crystal, for the gates that compare the two.
IYI_NATIVE_BIN := iyi-native$(EXE)

DESTDIR ?=
PREFIX  ?= /usr/local
BINDIR  ?= $(PREFIX)/bin
LIBDIR  ?= $(PREFIX)/lib
DATADIR ?= $(PREFIX)/share
DOCDIR  ?= $(DATADIR)/doc/crystal
MANDIR  ?= $(DATADIR)/man
INSTALL ?= /usr/bin/install

ifeq ($(or $(TERM),$(TERM),dumb),dumb)
  colorize = $(shell printf "%s" "$1" >&2)
else
  colorize = $(shell printf "\033[33m%s\033[0m\n" "$1" >&2)
endif

# The C++ runtime is needed for two independent reasons, and dropping it
# requires both to be absent.
#
#   1. `llvm_ext.cc`, the shim, which only has bodies below LLVM 18.
#   2. A statically linked LLVM. `libLLVM*.a` carries its own C++ symbols, so
#      linking the archives pulls in `std::__1::future_error` and a pile of
#      error-category vtables. A shared `libLLVM.dylib` resolves those inside
#      itself and asks nothing of us.
#
# The first version of this checked only the shim and broke CI, which builds
# against a static LLVM: locally the dylib hid the requirement completely.
LLVM_SHARED_MODE := $(if $(LLVM_CONFIG),$(shell "$(LLVM_CONFIG)" --shared-mode 2> /dev/null))

DEPS = $(LLVM_EXT_OBJ)
NEEDS_CXX_RUNTIME = 1
ifneq ($(LLVM_VERSION),)
  ifeq ($(shell test $(firstword $(subst ., ,$(LLVM_VERSION))) -ge 18; echo $$?),0)
    DEPS =
    ifeq ($(LLVM_SHARED_MODE),shared)
      NEEDS_CXX_RUNTIME =
    endif
  endif
endif

check_llvm_config = $(eval \
	check_llvm_config := $(if $(LLVM_VERSION), \
	$(call colorize,Using $(or $(LLVM_CONFIG),externally configured LLVM) [version=$(LLVM_VERSION)]), \
	$(error "Could not locate compatible llvm-config, make sure it is installed and in your PATH, or set LLVM_VERSION / LLVM_CONFIG. Compatible versions: $(shell cat src/llvm/ext/llvm-versions.txt))) \
	)

.PHONY: all
# iyi: both names, because a plain `make` that leaves you with a binary called
# `crystal` and nothing called `iyi` is a confusing way to build iyi.
all: crystal iyi iyi-fetch

.PHONY: test iyi_test
test: spec iyi_test ## Run tests

iyi_test: $(O)/iyi$(EXE) ## Run iyi's own tests (test/)
	$(O)/iyi$(EXE) test test/

.PHONY: spec
spec: std_spec primitives_spec compiler_spec

.PHONY: std_spec
std_spec: $(O)/std_spec$(EXE) ## Run standard library specs
	$(O)/std_spec$(EXE) $(SPEC_FLAGS)

.PHONY: compiler_spec
compiler_spec: $(O)/compiler_spec$(EXE) ## Run compiler specs
	$(O)/compiler_spec$(EXE) $(SPEC_FLAGS)

.PHONY: primitives_spec
primitives_spec: $(O)/primitives_spec$(EXE) ## Run primitives specs
	$(O)/primitives_spec$(EXE) $(SPEC_FLAGS)

# iyi: the daemon refuses a client built from a different compiler, and it is
# right to — it holds an analysed prelude and would serve builds from the old
# one. What it cannot do is say so once: the spec sees nine failures, each
# printing two version strings, and the reason is in none of them.
#
# The mismatch is easy to arrive at and hard to see, because the build commit
# is baked in from git HEAD while make compares file times: commit, rebuild one
# of the two, and they disagree about a commit while agreeing about every line
# of code. Asked here instead, once, before the specs run.
.PHONY: check_daemon_matches
check_daemon_matches: $(O)/crystal$(EXE) $(O)/$(CRYSTAL_DAEMON_BIN)
	@client="$$($(O)/crystal$(EXE) --version | head -1)"; \
	 daemon="$$($(O)/$(CRYSTAL_DAEMON_BIN) --version | head -1)"; \
	 if [ "$$client" != "$$daemon" ]; then \
	   echo "the daemon and the compiler are different builds, so every daemon spec will fail:"; \
	   echo "  compiler: $$client"; \
	   echo "  daemon:   $$daemon"; \
	   echo "rebuild the one that is behind: make -B crystal-daemon"; \
	   exit 1; \
	 fi

.PHONY: cli_spec
# `$(O)/iyi` too: one spec here runs `iyi daemon start` to read the name it
# looks its server up by. Not `iyi-daemon` — that spec is about the lookup
# failing, so a server would be the wrong thing to have.
cli_spec: $(O)/cli_spec$(EXE) check_daemon_matches $(O)/iyi$(EXE) ## Run compiler CLI specs
	$(O)/cli_spec$(EXE) $(SPEC_FLAGS)

.PHONY: simple_smoke_test
simple_smoke_test: ## Build std specs as a smoke test
simple_smoke_test: $(O)/std_spec$(EXE)

.PHONY: smoke_test
smoke_test: ## Build std specs, compiler specs and compiler as a smoke test
smoke_test: $(O)/std_spec$(EXE) $(O)/compiler_spec$(EXE) $(O)/$(CRYSTAL_BIN)

SHELLCHECK_SOURCES := $(wildcard **/*.sh) $(wildcard **/*.bash) bin/crystal bin/check-compiler-flag scripts/git/pre-commit

.PHONY: lint-shellcheck
lint-shellcheck:
	shellcheck --severity=warning $(SHELLCHECK_SOURCES)

.PHONY: all_spec
all_spec: $(O)/all_spec$(EXE) ## Run all specs (note: this builds a huge program; `test` recipe builds individual binaries and is recommended for reduced resource usage)
	$(O)/all_spec$(EXE) $(SPEC_FLAGS)

.PHONY: crystal
crystal: $(O)/$(CRYSTAL_BIN) ## Build the compiler under Crystal's name (specs and bench use this one)

.PHONY: iyi
iyi: $(O)/iyi$(EXE) ## iyi: build `iyi` itself, runnable as ./bin/iyi [default, with crystal]

.PHONY: crystal-front
crystal-front: $(O)/crystal-front$(EXE) ## iyi: build the front end, which links no LLVM

.PHONY: crystal-daemon
crystal-daemon: $(O)/$(CRYSTAL_DAEMON_BIN) ## Build the single-threaded build daemon

.PHONY: iyi-daemon
iyi-daemon: $(O)/$(IYI_DAEMON_BIN) ## iyi: build iyi's own single-threaded build daemon

.PHONY: iyi-native
iyi-native: $(O)/$(IYI_NATIVE_BIN) ## iyi: build the compiler written in iyi

.PHONY: iyi-fetch
iyi-fetch: $(O)/$(IYI_FETCH_BIN) ## Build the HTTPS fetch helper

.PHONY: build
build: ## Build all files for a package install (currently the compiler and manpages)
# bake-format off: Mbake bug with Duplicate target rule https://github.com/EbodShojaei/bake/issues/106
build: release := 1
build: crystal manpages
# bake-format on

.PHONY: manpages
manpage: ## Build the manpages
manpages: $(manpages_gz)

.PHONY: deps llvm_ext
deps: $(DEPS) ## Build dependencies
llvm_ext: $(DEPS)

.PHONY: format
format: ## Format sources
# The files this repository owns, which is not the same as the files under
# these directories: `shards install` in a sample writes other projects'
# source into a `lib/` beside it, and the formatter's own `-e lib` default
# is anchored at the top level, so a vendored tree one directory down was
# walked into and `check=1` failed on code nobody here wrote. Tracked plus
# new-and-not-ignored is the same rule `bench/identity_floor.py` reads for
# the same reason, `safe.directory` included: inside the build image the
# checkout is owned by another user and git 2.35+ refuses `ls-files`
# without it, which would turn this gate into a crash rather than a check.
# Six fixture sets are left out because their text is what they test: the
# formatter deletes a `#<loc:...>` pragma line (magic_names/, the pipeline's
# run-after-pragma fixture), cannot parse a malformed one (pragma_bad), and
# drops the blank line a header-form entry starts with (compile_header_forms/),
# and cannot parse a def without parentheses (compile_def_parens_refused)
# or an entry with a syntax error (compile_entry_first/);
# error_text/ holds programs whose errors, places and spacing are compared,
# fix_edits/ texts `iyi fix` is held to byte for byte: tabs, two statements on a line.
	git -c safe.directory='*' ls-files -z --cached --others --exclude-standard '*.cr' '*.iyi' \
	  ':!:bench/fixtures/magic_names/**' ':!:bench/fixtures/pipeline_macro_run_pragma.iyi' \
	  ':!:bench/fixtures/compile_header_forms/**' \
	  ':!:bench/fixtures/compile_def_parens_refused.iyi' \
	  ':!:bench/fixtures/compile_entry_first/**' \
	  ':!:bench/fixtures/error_text/**' \
	  ':!:bench/fixtures/fix_edits/**' \
	  | xargs -0 ./bin/crystal tool format$(if $(check), --check)

.PHONY: generate_data
generate_data: ## Run generator scripts for Unicode, SSL config, ...
	$(MAKE) -B -f scripts/generate_data.mk

.PHONY: install
install: ## Install the crystal compiler package at DESTDIR
install: install_compiler install_man install_completions

.PHONY: uninstall
uninstall: ## Uninstall the Crystal compiler package from DESTDIR
uninstall: uninstall_compiler uninstall_man uninstall_completions

.PHONY: install_compiler
install_compiler: $(O)/$(CRYSTAL_BIN)
	$(INSTALL) -d -m 0755 "$(DESTDIR)$(BINDIR)/"
	$(INSTALL) -m 0755 "$(O)/$(CRYSTAL_BIN)" "$(DESTDIR)$(BINDIR)/$(CRYSTAL_BIN)"

	$(INSTALL) -d -m 0755 $(DESTDIR)$(DATADIR)/crystal
	cp -R -p $(if $(deref_symlinks),-L,-P) src "$(DESTDIR)$(DATADIR)/crystal/src"
	rm -rf "$(DESTDIR)$(DATADIR)/crystal/$(LLVM_EXT_OBJ)" # Don't install llvm_ext.o

	$(INSTALL) -d -m 0755 "$(DESTDIR)$(DATADIR)/licenses/crystal/"
	$(INSTALL) -m 644 LICENSE "$(DESTDIR)$(DATADIR)/licenses/crystal/LICENSE"

.PHONY: uninstall_compiler
uninstall_compiler:
	rm -f "$(DESTDIR)$(BINDIR)/$(CRYSTAL_BIN)"

	rm -rf "$(DESTDIR)$(DATADIR)/crystal/src"
	rm -f "$(DESTDIR)$(DATADIR)/licenses/crystal/LICENSE"

.PHONY: install_man
install_man: $(manpages_gz)
	$(INSTALL) -d -m 0755 "$(DESTDIR)$(MANDIR)/man1/"
	$(INSTALL) -m 644 $^ "$(DESTDIR)$(MANDIR)/man1/"

.PHONY: uninstall_man
uninstall_man:
	rm -f $(patsubst man/%,$(DESTDIR)$(MANDIR)/man1/%.gz,$(MAN1PAGES))

.PHONY: install_completions
install_completions:
	$(INSTALL) -d -m 0755 "$(DESTDIR)$(DATADIR)/bash-completion/completions/"
	$(INSTALL) -m 644 etc/completion.bash "$(DESTDIR)$(DATADIR)/bash-completion/completions/crystal"
	$(INSTALL) -d -m 0755 "$(DESTDIR)$(DATADIR)/zsh/site-functions/"
	$(INSTALL) -m 644 etc/completion.zsh "$(DESTDIR)$(DATADIR)/zsh/site-functions/_crystal"
	$(INSTALL) -d -m 0755 "$(DESTDIR)$(DATADIR)/fish/vendor_completions.d/"
	$(INSTALL) -m 644 etc/completion.fish "$(DESTDIR)$(DATADIR)/fish/vendor_completions.d/crystal.fish"

.PHONY: uninstall_completions
uninstall_completions:
	rm -f "$(DESTDIR)$(DATADIR)/bash-completion/completions/crystal"
	rm -f "$(DESTDIR)$(DATADIR)/zsh/site-functions/_crystal"
	rm -f "$(DESTDIR)$(DATADIR)/fish/vendor_completions.d/crystal.fish"

ifeq ($(WINDOWS),1)
.PHONY: install_dlls
install_dlls: $(O)/$(CRYSTAL_BIN) ## Install the compiler's dependent DLLs at DESTDIR (Windows only)
	$(INSTALL) -d -m 0755 "$(DESTDIR)$(BINDIR)/"
	@ldd $(O)/$(CRYSTAL_BIN) | grep -iv ' => /c/windows/system32' | sed 's/.* => //; s/ (.*//' | xargs -t -i $(INSTALL) -m 0755 '{}' "$(DESTDIR)$(BINDIR)/"
endif

$(O)/all_spec$(EXE): $(DEPS) $(SOURCES) $(SPEC_SOURCES)
	$(call check_llvm_config)
	@mkdir -p $(O)
	$(EXPORT_CC) $(EXPORTS) ./bin/crystal build $(FLAGS) $(SPEC_WARNINGS_OFF) -o $@ spec/all_spec.cr

$(O)/std_spec$(EXE): $(DEPS) $(SOURCES) $(SPEC_SOURCES)
	$(call check_llvm_config)
	@mkdir -p $(O)
	$(EXPORT_CC) ./bin/crystal build $(FLAGS) $(SPEC_WARNINGS_OFF) -o $@ spec/std_spec.cr
$(O)/compiler_spec$(EXE): $(DEPS) $(SOURCES) $(SPEC_SOURCES)
	$(call check_llvm_config)
	@mkdir -p $(O)
	$(EXPORT_CC) ./bin/crystal build $(FLAGS) $(COMPILER_FLAGS) $(SPEC_WARNINGS_OFF) -o $@ spec/compiler_spec.cr --release

$(O)/primitives_spec$(EXE): $(O)/$(CRYSTAL_BIN) $(DEPS) $(SOURCES) $(SPEC_SOURCES)
	@mkdir -p $(O)
	$(EXPORT_CC) ./bin/crystal build $(FLAGS) $(SPEC_WARNINGS_OFF) -o $@ spec/primitives_spec.cr

$(O)/cli_spec$(EXE): $(O)/$(CRYSTAL_BIN) $(O)/$(IYI_DAEMON_BIN) $(DEPS) $(SOURCES) $(SPEC_SOURCES)
	@mkdir -p $(O)
	$(EXPORT_CC) ./bin/crystal build $(FLAGS) $(SPEC_WARNINGS_OFF) -o $@ spec/cli_spec.cr

$(O)/$(CRYSTAL_BIN): $(DEPS) $(SOURCES)
	$(call check_llvm_config)
	@mkdir -p $(O)
	$(EXPORTS) $(EXPORTS_BUILD) ./bin/crystal build $(FLAGS) $(COMPILER_FLAGS) $(BINARY_GC_FLAGS) -o $(if $(WINDOWS),$(O)/crystal-next.exe,$@) src/compiler/crystal.cr
	@# NOTE: on MSYS2 it is not possible to overwrite a running program, so the compiler must be first built with
	@# a different filename and then moved to the final destination.
	$(if $(WINDOWS),mv $(O)/crystal-next.exe $@)

# iyi: the same compiler under its own name — the commands iyi has, a usage
# line that names them, and a version that says what it is a fork of. It links
# what `crystal` links, because it *is* `crystal`; what differs is the surface.
# It is `.build/iyi`, where the compiler written in iyi stands without
# `hosted=1`: one that is there is replaced.
ifeq ($(shell cmp -s $(O)/stage2/iyi $(O)/iyi && echo same),same)
.PHONY: $(O)/iyi$(EXE)
endif
$(O)/iyi$(EXE): $(DEPS) $(SOURCES)
	$(call check_llvm_config)
	@mkdir -p $(O)
	$(EXPORTS) $(EXPORTS_BUILD) IYI_CONFIG_PATH='$$ORIGIN/../share/iyi/src:$$ORIGIN/../share/iyi/crystal:$$ORIGIN/../src' \
	  ./bin/crystal build $(FLAGS) $(COMPILER_FLAGS) $(BINARY_GC_FLAGS) -o $@ src/compiler/iyi.cr
	@echo "built $@ — run it as ./bin/iyi"

# iyi: the same compiler, single-threaded, which is what lets it fork.
#
# The daemon forks a child per build and only the forking thread survives a
# fork, so the server half cannot be the multi-threaded binary. Same sources,
# same prelude path, `-Dwithout_mt` — and a name `iyi daemon start` will find
# beside itself, installed or in `.build`.
$(O)/$(IYI_DAEMON_BIN): $(DEPS) $(SOURCES)
	$(call check_llvm_config)
	@mkdir -p $(O)
	$(EXPORTS) $(EXPORTS_BUILD) IYI_CONFIG_PATH='$$ORIGIN/../share/iyi/src:$$ORIGIN/../share/iyi/crystal:$$ORIGIN/../src' \
	  ./bin/crystal build $(FLAGS) $(COMPILER_FLAGS) $(BINARY_GC_FLAGS) -Dwithout_mt -o $@ src/compiler/iyi.cr
	@echo "built $@ — \`iyi daemon start\` finds it beside iyi"

$(O)/$(IYI_FETCH_BIN): $(O)/iyi$(EXE) tools/iyi-fetch/fetch.iyi $(shell find src/iyi src/std -name '*.iyi')
	@mkdir -p $(O)
	$(O)/iyi$(EXE) build $(if $(release),--release )-o $@ tools/iyi-fetch/fetch.iyi

# iyi: the compiler written in iyi. The paths are read as it is compiled, the way `iyi`'s are, and it has no
# `share/iyi/crystal` among them: it reads no Crystal.
$(O)/$(IYI_NATIVE_BIN): $(O)/iyi$(EXE) $(shell find src/compiler src/iyi src/std -name '*.iyi')
	@mkdir -p $(O)
	$(EXPORTS) $(EXPORTS_BUILD) IYI_CONFIG_PATH='$$ORIGIN/../share/iyi/src:$$ORIGIN/../src' IYI_PATH="$(CURDIR)/src" \
	  $(O)/iyi$(EXE) build $(if $(release),--release )-o $@ src/compiler/stage1.iyi
	@echo "built $@"

# iyi: the front end on its own. Linking libLLVM costs 26 ms of load-time
# initialisers whether or not anything generates code, and `--no-codegen` never
# calls it — so this links none and starts in 6 ms rather than 39 (SPEC.md
# 0.1.0, src/compiler/iyi/llvm_shim.cr).
#
# The host triple and the LLVM version are baked in from the compiler that has
# LLVM, because without it there is nothing to ask.
$(O)/crystal-front$(EXE): $(DEPS) $(SOURCES) $(O)/$(CRYSTAL_BIN)
	@mkdir -p $(O)
	$(EXPORTS) $(EXPORTS_BUILD) \
	  IYI_CONFIG_TARGET="$$($(O)/$(CRYSTAL_BIN) --version | sed -n 's/^Default target: //p')" \
	  IYI_CONFIG_LLVM_VERSION="$$($(O)/$(CRYSTAL_BIN) --version | sed -n 's/^LLVM: //p')" \
	  ./bin/crystal build $(FLAGS) $(COMPILER_FLAGS) $(BINARY_GC_FLAGS) -Dwithout_llvm -o $@ src/compiler/crystal_front.cr

$(O)/$(CRYSTAL_DAEMON_BIN): $(DEPS) $(SOURCES)
	$(call check_llvm_config)
	@mkdir -p $(O)
	$(EXPORTS) $(EXPORTS_BUILD) ./bin/crystal build $(FLAGS) $(COMPILER_FLAGS) $(BINARY_GC_FLAGS) -Dwithout_mt -o $@ src/compiler/crystal.cr

ifneq ($(DEPS),)
$(LLVM_EXT_OBJ): $(LLVM_EXT_DIR)/llvm_ext.cc
	$(call check_llvm_config)
	$(CXX) -c $(CXXFLAGS) -o $@ $< $(if $(LLVM_CONFIG),$(shell $(LLVM_CONFIG) --cxxflags))
endif
$(O)/crystal-pu$(EXE): spec/support/process-utils.cr $(SOURCES)
	@mkdir -p $(O)
	$(EXPORT_CC) ./bin/crystal build $(FLAGS) -o $@ $<

man/: $(MAN1PAGES)

man/%.gz: man/%
	gzip -c -9 $< > $@

man/%.1: doc/man/%.adoc
	SOURCE_DATE_EPOCH=$(SOURCE_DATE_EPOCH) asciidoctor -a crystal_version=$(CRYSTAL_VERSION) $< -b manpage -o $@

.PHONY: clean
clean: clean_crystal clean_man ## Clean up built directories and files
	rm -rf $(LLVM_EXT_OBJ)

.PHONY: clean_crystal
clean_crystal: ## Clean up crystal built files
	rm -rf $(O)

.PHONY: clean_man
clean_man:
	rm -rf ./man

.PHONY: clean_cache
clean_cache: ## Clean up IYI_CACHE_DIR files
	rm -rf $(shell IYI_CRYSTAL_UPSTREAM=off ./bin/crystal env IYI_CACHE_DIR)

.PHONY: help
help: ## Show this help
	@echo
	@printf '\033[34mtargets:\033[0m\n'
	@grep -hE '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) |\
		sort | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2}'
	@echo
	@printf '\033[34moptional variables:\033[0m\n'
	@grep -hE '^[a-zA-Z_-]+ \?=.*?## .*$$' $(MAKEFILE_LIST) |\
		sort | \
		awk 'BEGIN {FS = " \\?=.*?## "}; {printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2}'
	@echo
	@printf '\033[34mrecipes:\033[0m\n'
	@grep -hE '^##.*$$' $(MAKEFILE_LIST) |\
		awk 'BEGIN {FS = "## "}; /^## [a-zA-Z_-]/ {printf "  \033[36m%s\033[0m\n", $$2}; /^##  / {printf "  %s\n", $$2}'

endif # hosted
