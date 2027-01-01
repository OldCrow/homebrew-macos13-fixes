# AGENTS.md

This file provides project-scoped guidance to AI agents and contributors working in this repository.

## Project Overview

`oldcrow/macos13-fixes` is a Homebrew tap of formula overrides targeting macOS 13 (Ventura),
Apple Clang 15 (clang-1500), on an Intel Homebrew prefix (`/usr/local`).

All formulas here shadow homebrew-core formulas that fail to build or run on this platform.
They are temporary: remove each one once upstream fixes the issue. macOS 13 is now Tier 3 and
homebrew-core no longer builds Ventura bottles for these formulas (the oldest Intel bottle is
`sonoma`), so the realistic retirement trigger is an upstream source fix, not a bottle — do not
wait for one. Some overrides fix genuine upstream version-compatibility bugs (not macOS-specific)
that happen to block a build on this platform; note this explicitly in the formula's header
comment when it applies (see Formula Conventions below).

## Session Start

Before patching or reinstalling a formula, confirm the local tap is in sync with remote:

```bash
cd $(brew --repo oldcrow/macos13-fixes)
git fetch && git status
```

If local and remote have diverged, reconcile before making further changes.

Then check whether any override lags homebrew-core. `brew outdated` cannot see this: it compares an
installed keg against the formula in the keg's own tap, which is this one and matches by construction,
and bare `brew info <name>` resolves to the installed tap formula for the same reason. Compare
explicitly (version plus revision):

```bash
for f in Formula/*.rb; do n=$(basename $f .rb)
  printf '%-16s tap=%-10s core=%s\n' $n \
    "$(brew info --json=v2 oldcrow/macos13-fixes/$n | jq -r '.formulae[0] | .versions.stable + (if .revision > 0 then "_\(.revision)" else "" end)')" \
    "$(brew info --json=v2 homebrew/core/$n 2>/dev/null | jq -r '.formulae[0] | .versions.stable + (if .revision > 0 then "_\(.revision)" else "" end)')"
done
```

A core revision bump on an overridden formula usually marks a dependency migration (icu4c@79,
python@3.15) that the override must follow *before* its dependents are upgraded, or the dependents
build against the wrong keg. An override must never lag core (see the `r`/gcc realpath failure under
Known Patterns); 9 of 13 lagged on 2026-10-24 while `brew outdated` showed the tap as clean.

## Branches and Merging

Formula, CI and `style_exceptions/` changes take a branch and a pull request; documentation goes
straight to `main`. Merge with a merge commit (`gh pr merge --merge --delete-branch`): squash and
rebase both rewrite the commits and drop their signatures.

## Build Commands

```bash
# Verify Ruby syntax quickly without invoking a full build
ruby -c Formula/<formula>.rb

# Lint style (autofix with --fix) and audit policy before committing
brew style oldcrow/macos13-fixes
brew audit --strict oldcrow/macos13-fixes/<formula>

# Test a patched formula directly (bypasses the confirmation prompts of `brew install`)
brew install --build-from-source oldcrow/macos13-fixes/<formula>

# Run formula tests
brew test oldcrow/macos13-fixes/<formula>

# Full test-bot validation. `--tap` is REQUIRED when running locally: test-bot
# defaults to homebrew/core and ignores the working directory, so the bare form
# silently validates core instead of this tap. CI needs no flag because
# setup-homebrew sets the tap context from the checkout.
brew test-bot --only-tap-syntax --tap=oldcrow/macos13-fixes
brew test-bot --only-formulae --tap=oldcrow/macos13-fixes  # local only; CI no longer runs this
```

### Finding every Apple Clang 15 failure in one pass

A normal build stops at the first failing translation unit, so a formula with several
compiler-compatibility sites (z3 5.3.1 had eight) costs one 2-15 minute build per site. Collect
them all at once with a syntax-only sweep: configure the unpacked source in a scratch directory
with the same flags the formula uses (LTO off, bindings off), inject `-fsyntax-only` into every
generated `flags.make`, then `make -k` so no object is produced and no failure stops the rest.
Run it outside the Bash sandbox: `xcrun` must write its cache under `/var/folders`.

```bash
cmake -S . -B build -DZ3_LINK_TIME_OPTIMIZATION=OFF <formula args> \
      -DCMAKE_CXX_FLAGS="-include $PWD/polyfill.h"   # whatever the override force-includes
for f in $(find build -name flags.make); do sed -i '' 's/^CXX_FLAGS = /CXX_FLAGS = -fsyntax-only /' $f; done
make -C build -k -j6 2>&1 | grep 'error:' | sort -u
```

A component that fails blocks every component depending on it (`Target ... not remade because
of errors`), so fix the reported sites in the scratch tree and rerun until the only unmade
targets are the link steps. Mirror each fix into the formula as you go.

### Native gem builds on Ventura (blocks `brew style` / `audit` / `test-bot`)

Homebrew's portable-ruby 4.0 ships `ruby/internal/stdckdint.h`, which includes the C23
`<stdckdint.h>`. Apple Clang 15 and the macOS 13 SDK do not have that header, so **every**
native gem extension fails at mkmf's first `try_compile` with the misleading
"The compiler failed to generate an executable file ... You have to install development tools
first". Any `brew` command that needs a gem group (`style`, `typecheck`, `test-bot`) triggers
`bundle install`, which then dies on `json`.

Worse, a partially-installed gem breaks `brew` itself: bundler unpacks the Ruby half of
`json` and leaves the native half missing, and the half-gem shadows portable-ruby's working
built-in, so *every* `brew` invocation aborts with
`undefined method 'default_sort_keys_proc=' for class JSON::Ext::Generator::State`.
Recover by moving the incomplete `gems/json-<version>` directory (and the matching
`extensions/<platform>/` entry) out of `Library/Homebrew/vendor/bundle/ruby/<abi>/`.

Fix: build the gems with Homebrew LLVM's clang, which does ship `stdckdint.h`. mkmf ignores
`$CC` — it invokes a bare `clang` from rbconfig — so override it via `PATH`. `brew` sanitises
`PATH` for its subprocesses, so run bundler directly rather than through `brew style`:

```bash
RB=$(brew --repository)/Library/Homebrew/vendor/portable-ruby/<version>/bin
cd $(brew --repository)/Library/Homebrew
PATH=$(brew --prefix llvm)/bin:$RB:$PATH BUNDLE_WITH=style $RB/bundle install
```

This is a one-time cost per `Gemfile.lock` bump: the compiled extensions persist in
`vendor/bundle`, and plain `brew style` works afterwards. All native gems in the bundle
(`json`, `prism`, `racc`, `rbs`) are C-only, so there is no libc++/Apple-Clang ABI mixing
concern; `sorbet-static` and `rubydex` are prebuilt platform gems.

Dependents that reference an overridden formula by plain name do not automatically pick up
the tap version. Install the tap-qualified
formula explicitly first so a keg with that name already exists; Homebrew's dependency
resolver then reuses the installed keg instead of rebuilding from homebrew-core.

### Creating/Updating Formulae

Formulae are based on upstream homebrew-core but modified for macOS 13 compatibility. When
bumping a formula:

1. Compare against current upstream:
   `/usr/local/Homebrew/Library/Taps/homebrew/homebrew-core/Formula/`
2. Preserve the macOS 13-specific modifications (patches, skipped tests, env tweaks).
3. Update `url`, `sha256`, and fold in any new upstream changes; re-verify inline patches still
   apply against the new source before committing.

## CI/CD

- `tests.yml`: runs `brew test-bot --only-tap-syntax` on a single `ubuntu-24.04` runner.
- `publish.yml`: merges PRs and publishes bottles when the `pr-pull` label is applied. Dormant --
  nothing produces bottles now that `--only-formulae` is gone; keep it only if that changes.
- `ubuntu-24.04` is pinned, not `ubuntu-22.04`: 22.04's glibc 2.35 is older than current Homebrew
  expects and `brew doctor` (run by `--only-setup`) treats the mismatch as a hard failure. 22.04
  also begins deprecation on 2026-09-17.

### Why one Linux runner and no macOS matrix (audited 2026-09-06)

CI cannot build what this tap fixes: GitHub removed the macOS 13 runners on 2025-12-08, so no
hosted runner runs Ventura or Apple Clang 15. Everything CI *can* check -- `brew style`,
`brew readall --os=all --arch=all`, `brew audit` -- is platform-independent Ruby linting that
returns the same result on every runner, so a macOS matrix re-derived an identical answer at 10x
the per-minute cost.

It also imported unrelated breakage. On 2026-09-02 homebrew-core dropped gmp's Intel macOS
bottles (`arm64_*` and Linux only). `brew style` installs `shellcheck`, which needs `gmp`, so on
`macos-15-intel` it began source-building gmp and hung ~29 minutes on unreachable `gmplib.org`
and `ftpmirror.gnu.org` before failing. Every push from 2026-09-02 onward failed on that leg
alone, while the ubuntu and macos-26 legs passed in about a minute.

`--only-formulae` and the bottle-artifact upload were dropped with the matrix: both were gated on
`pull_request`, this repo pushes straight to main, and a build on Sequoia/Tahoe would exercise the
wrong compiler regardless.

Real build validation is local, on a Ventura machine -- see Build Commands above.

## Upstream Issue Reporting

Most formulas in this tap exist purely because of macOS 13 / Apple Clang 15 incompatibilities.
Some do not: the root cause is a genuine upstream bug or version-compatibility break that would
fail on any OS building from source (e.g. a dependency bump that breaks a consumer's API
assumptions, not a macOS-specific compiler quirk). When diagnosing a build failure turns out to
be one of these broader cases, tell the User before committing the formula and ask whether they
want to draft an issue for the relevant project's upstream tracker. Do not draft or file the
issue unprompted.

Do not offer Homebrew issues or discussions for these cases: Homebrew is likely to decline
fixes for configurations it is about to drop. Upstream project issues (e.g. simdutf/simdutf#1045)
remain worth offering, since the fix reaches all users.

Homebrew's timeline (https://docs.brew.sh/Support-Tiers, checked 2026-09-25):
- Since September 2026, Intel x86_64 macOS is Tier 3 for Big Sur 11 through Tahoe 26, and
  Catalina 10.15 and earlier are unsupported. Tahoe 26 is the last macOS for Intel, and Homebrew
  no longer builds Intel bottles.
- In or after September 2027, all Intel macOS becomes unsupported, and Homebrew "will remove the
  ability to run Homebrew on Intel systems". Apple Silicon moves to Tier 3 for Monterey 12
  through Sequoia 15.

This tap's Intel Ventura prefix (`/usr/local`) therefore has an expected end of September 2027,
earlier than any Ventura cutoff on Apple Silicon (extrapolated to 2028 at the earliest). For Intel
macOS Sequoia 15 and earlier, `brew doctor` suggests MacPorts as the fallback.

## Formula Conventions
- Begin each file with a comment block: problem description, root cause, fix applied,
  and a "Remove this formula once..." line.
- Set `compatibility_version` on patched formulas: start at `1`, and bump it whenever a revision
  changes the formula incompatibly -- including formula-API migrations that leave the installed
  files identical (e.g. `post_install` to `post_install_steps`). Check the current values with
  `grep -rn compatibility_version Formula/` rather than relying on a list here.
- Use `patch :DATA` + `__END__` for inline patches (preferred over external `.patch` files).
- Skip `make check` only when test failures are demonstrably macOS-specific (SIP sandbox,
  dylib mismatch, etc.). Document the reason in the install block comment.
- Homebrew's rubocop config forbids inline `# rubocop:disable` directives
  (`Style/DisableCopsWithinSourceCodeDirective`). When a deliberate choice trips a cop that has a
  tap-level allowlist (e.g. `FormulaAudit/Miscellaneous`'s `ENV.runtime_cpu_detection` check),
  add the formula name to the matching `style_exceptions/*.json` file at the tap root instead —
  the same mechanism homebrew-core itself uses (see `style_exceptions/` below). Cops without an
  allowlist must be satisfied by changing the code, not suppressed.
- **IMPORTANT**: `brew style` result caching. RuboCop caches inspection results at
  `$(brew --cache)/style/<uid>/rubocop_cache`, keyed by file content and cop config — but *not*
  by `style_exceptions/*.json` content. After adding or editing a `style_exceptions/*.json` file,
  clear that cache directory before re-running `brew style`, or the stale (pre-exception) result
  will still be reported.

### style_exceptions/
- `runtime_cpu_detection_allowlist.json` — lists formulae allowed to call
  `ENV.runtime_cpu_detection` without tripping `FormulaAudit/Miscellaneous`. Currently:
  `qtbase` (homebrew-core's own formula makes the call, citing QTBUG-113391; the override keeps
  it unchanged). Remove the file when no override needs the call.

## Known Apple Clang 15 Failure Patterns
- **C23 attribute syntax conflict**: `[[__maybe_unused__]]` expands via `__has_c_attribute`
  and Apple Clang 15 rejects it as a conflicting redeclaration of a plain prototype.
  Fix: guard with `defined(__clang__)` first to force `__attribute__((__unused__))`.
- **Missing struct typedef**: bare `Foo*` is valid C++ but a hard error in C translation units.
  Fix: add `typedef struct Foo Foo;` after the struct definition.
- **Parenthesized aggregate initialization (C++20 P0960R3)**: `T(args)` on a plain aggregate,
  including `alloc(T, args)`, `T x(args);` and anonymous-struct members in mem-initializers,
  is implemented only from Clang 16. Fix: brace-initialize at the call site, or add a constructor
  when the call goes through a macro. Braces forbid the narrowing the parentheses allowed, so
  `static_cast` int arguments into unsigned bitfields. z3 5.3.1 had eight such sites.
- **Lambda capture of a structured binding**: C++20 (P1091R3) allows it, Clang implements it
  only from 16. Fix: copy the binding into a named local before the lambda.
- **C++23 sources (`-std=c++23`, `std::format`)**: Apple Clang 15 spells the mode `-std=c++2b`.
  The CLT 13 SDK hides `<format>`; Xcode 15.2's 14.2 SDK ships it as experimental, usable with
  `depends_on xcode: :build`, `-fexperimental-library` and a 13.3 deployment target (for
  `std::to_chars`). The `format_error` vtable lives in the static `libc++experimental.a`, so a
  link step that does not see the flag (rustc, for C++ built by cc-rs) must add
  `-lc++experimental` itself. Also expect `static_assert(false)` in a discarded branch (P2593,
  Clang 17; use `sizeof(T) == 0`) and aggregate CTAD (P1816, Clang 17; add a deduction guide).
  Prefer this to the z3-style polyfill when the code uses format specs or custom formatters
  (see atuin.rb as of commit dbea55a; 18.30.1 no longer needs it).
- **Undefined `MAC_OS_VERSION_*` in a version guard**: an SDK older than the named release does not
  define the macro, `#if` reads it as 0, and the guard turns on exactly the API it should exclude.
  Fix: backport a comparison with the literal (boost.rb), define the macro on the command line
  (`CGO_CFLAGS` for cgo), or build without the code when a tag allows it (chezmoi.rb).
- **Leading requires-clause on a lambda** (`[]<typename T> requires C<T> (T x) {...}`): Clang 15 takes
  the parameter list for part of the constraint, parenthesized or not. Fix: move the clause after
  the trailing return type (see atuin.rb).
- **SIP sandbox blocking network**: test targets that open outbound TLS connections SIGABRT
  inside the Homebrew build sandbox on macOS 13. Fix: skip `make check`.
- **dylib soversion mismatch**: a dependency soname bump (e.g. nettle 3→4,
  `libhogweed.6→.7`) leaves a dependent linked against the old soversion.
  Fix: rebuild the dependent against the updated dep via a companion formula in this tap.
- **Formula flag assumes a newer compiler**: CPython 3.14+ `--with-tail-call-interp` is passed
  unconditionally by core on macOS; configure does not probe, and `ceval_macros.h` hard-errors
  because Apple Clang 15 lacks `__attribute__((preserve_none))` (LLVM 19+). Fix: gate the flag on
  `DevelopmentTools.clang_build_version >= 1700` in the override (python@3.15).
- **Core re-adds a retired python@3.x as a library build dep**: multi-interpreter library
  formulas (pydantic) depend on every supported `python@3.x`, so a retired override's core
  formula comes back as a transitive from-source build. Prefer overriding the small consumer
  (drop the dependency) over reinstating a full CPython override nothing else uses.
- **Tap-relative `file` patch under the JSON API**: `patch do; file "Patches/..."; end` resolves
  against the loading tap, which the API-loaded formula lacks ("Patch file does not exist").
  Fix: pinned, sha256-verified `url` to the same file in homebrew-core (gcc, python@3.x).
- **Override soversion bump strands source-built dependents**: when an override's dylib soversion
  changes (simdutf 9.2.1 `libsimdutf.36` → 9.3.2 `.37`), core does not revision-bump dependents
  whose bottles it simply rebuilt (merve), so `brew outdated` stays silent while their kegs still
  load the old soname; the next consumer build then dies at run time (node's `node_js2c`:
  "Library not loaded: libsimdutf.36.dylib, referenced from libmerve"). After bumping such an
  override, scan `otool -L` over every keg whose INSTALL_RECEIPT lists it and `brew reinstall`
  the stale ones before building their consumers.
- **superenv strips `-march=` flags**: Homebrew's build shim drops all `-march=` flags
  unless the formula calls `ENV.runtime_cpu_detection`. Formulas with per-file SIMD
  dispatch (e.g. Qt's AVX2 conversion helpers) silently lose their target-feature flags
  and fail with "requires target feature 'avx', but would be inlined into a function
  compiled without support for 'avx'". Fix: call `ENV.runtime_cpu_detection` in `install`.
- **P0960R3 parenthesized aggregate initialization**: `T(args)` aggregate construction was not
  implemented in Clang until 16, so Apple Clang 15 rejects e.g. `key_data(k, v)` when the type
  has only implicit constructors. Fix: use brace-init `T{args}` or add explicit constructors.
  (10.15 / Apple Clang 12 fails here too, but that tap builds with Homebrew LLVM; on Ventura a
  small source patch suffices.)
- **Toolchain parity with an LLVM-built consumer**: formulas with `fails_with :clang { build 1699 }`
  (e.g. `node`) build with Homebrew LLVM and its libc++ headers. If a dependency probes libc++
  features to decide what it compiles (simdutf's `SIMDUTF_ATOMIC_REF` needs `std::atomic_ref`,
  absent from the macOS 13 SDK libc++), an Apple-Clang-built dependency omits symbols the consumer
  expects, and the consumer fails at link time with undefined symbols. Fix: give the dependency
  the same `fails_with :clang` + `depends_on "llvm" => :build` rule. Before doing so, confirm no
  ABI risk for Apple Clang callers: libc++ ABI v1 on both sides, identical layout of every `std::`
  type crossing the API, no feature-probed guards inside exported classes, and every libc++
  import present in the system `/usr/lib/libc++.1.dylib` (see simdutf.rb below).
- **`std::format` unavailable in the macOS 13 SDK libc++**: the header is gated twice —
  `_LIBCPP_HAS_NO_INCOMPLETE_FORMAT` hides the `<format>` implementation, and
  `_LIBCPP_AVAILABILITY_FORMAT` marks the types `unavailable` for macOS < 14, so even unlocking
  the first guard fails template substitution. Fix: force-include (`-include`) a self-contained
  polyfill that never touches the SDK `<format>`. This differs from 10.15, where libc++ lacks
  `std::format` entirely and the fix is the Homebrew LLVM toolchain.
- **Upstream raised its minimum macOS above 13**: a project that now requires a 14.x+ deployment
  target (Qt 6.12: macOS 14.4 / SDK 15) includes headers the macOS 13 SDK does not have
  (`os/os_sync_wait_on_address.h`, 14.4+). homebrew-core may suppress the project's own SDK check
  (`-DQT_NO_APPLE_SDK_AND_XCODE_CHECK=ON`), so configure passes and the first hard dependency
  fails to compile. Fix: shim the new API over the older syscall it wraps when
  `__MAC_OS_X_VERSION_MIN_REQUIRED` is below the API's introduction (see qtbase.rb). Expect no
  upstream fix — the platform was dropped on purpose. Also check the project's *default deployment
  target*: Qt 6.12 sets `CMAKE_OSX_DEPLOYMENT_TARGET` to its 14.4 minimum when none is given, so
  a header-level fix alone still yields `-mmacosx-version-min=14.4` objects that dyld refuses to
  load on 13; pin the target to `MacOS.version` and make sure it propagates to dependents.
- **Which SDK Homebrew picks**: with both CLT and Xcode installed, superenv uses the CLT SDK
  matching the host version (13.3 here) unless the formula has `depends_on xcode: :build`, which
  switches to Xcode's SDK (14.2 with Xcode 15.2). A formula that drops its `xcode` dependency on a
  version bump silently changes SDK and surfaces every "macOS 14 API used unconditionally" error
  that the previous version never showed. Compare `HOMEBREW_SDKROOT` in the old and new
  `~/Library/Logs/Homebrew/<formula>/*.log` before patching sources (see qtbase.rb).
- **libc++ 23 header hygiene**: Homebrew LLVM 23's libc++ stopped transitively including
  `<vector>`, `<optional>`, `<concepts>`, `<cstdint>` etc. from other headers. Sources that relied
  on that fail with "no member named 'vector' in namespace 'std'" only on the `fails_with :clang`
  → Homebrew LLVM path, which is every C++20 formula on Ventura. Fix: backport the upstream
  include additions (ada-url 4.0.0; override since retired).
- **Tap override version lag breaks dependents in Ruby**: `Formula["name"]` in a dependent's
  `install` resolves to the *core* formula, so `.prefix` / `.prefix.realpath` points at a Cellar
  version that is not installed when this tap pins an older one (`Errno::ENOENT`, no build log
  for the failing step). Fix: bump the override, never pin behind core (see gcc.rb).

## Known Homebrew 6.x Tooling Pitfalls
- **Tap-relative `file:` patches fail via the JSON API**: Homebrew 6.x loads formulas from the
  JSON API by default, where the formula object has no `tap.path`, so a `patch do ... file "..."`
  reference raises `ArgumentError: Patch file must be within the formula repository`. Fix: pin the
  patch to a raw URL (with `sha256`) instead of a `file` reference (see `gcc.rb`).
  Homebrew 7.0.25 resolves these references, so new overrides should not need this.

## Current Fixes

### atuin.rb
- **Problem**: the smolqlite crate (C++ built by cc-rs) asks for `-std=c++23`. Apple Clang 15 rejects
  the flag, the CLT 13 SDK lacks library features it uses (`std::views::split`, `string_view`
  `<=>`), and the code needs P2593, P1816, P0960 and a leading requires-clause on a lambda, which
  Clang 15 misparses. Homebrew LLVM is no shortcut: superenv still passes the CLT SDK, and
  smolqlite detects LLVM only under `/opt/homebrew` and only with `CXX` unset.
- **Fix**: Apple Clang against the Xcode SDK, target 13.3. A patched smolqlite (`resource`, staged in
  `vendor/smolqlite`, wired in through the workspace's existing `[patch.crates-io]`) gets `c++2b`,
  three `static_assert(false)` rewrites, an `Overloaded` deduction guide, a braced `RecentChunk` and
  a trailing requires-clause. The `Cargo.lock` entry loses its `source`/`checksum` lines by
  `inreplace`; `cargo update -p` would re-resolve unrelated crates (it moved `getrandom`), and
  `--locked` then refuses.
- **Lockstep**: at 18.30.1 since 2027-01-01. smolqlite 0.1.3 replaced `std::format` with a vendored
  fmt, which retired `-fexperimental-library` and `-lc++experimental`. On a bump, check the
  smolqlite version and checksum in `Cargo.lock` against the resource. Run the syntax-only sweep
  (every smolqlite `.cpp` plus `third_party/fmt/src/format.cc` with `xcrun clang++ -fsyntax-only
  -std=c++2b -mmacosx-version-min=13.3 -isysroot <Xcode SDK>`) before a full build.
- **Install**: `brew uninstall atuin` (the core keg) before the first tap install; the dotfiles
  Brewfile gates `oldcrow/macos13-fixes/atuin` on Ventura. History lives in `~/.local/share/atuin`
  and survives the swap.
- **Retire when**: smolqlite builds under Apple Clang 15, atuin drops it, or this machine leaves Apple
  Clang 15. Check `rust/build.rs` and run the sweep on the crate version core's `Cargo.lock` pins.
  No upstream issue: the failure is the compiler's age, not a bug in smolqlite.

### boost.rb
- **Problem**: Fiber 1.93.0 guards its futex with `>= MAC_OS_VERSION_14_4`, undefined in the macOS 13
  SDK and so read as 0. All Fiber sources then include `os/os_sync_wait_on_address.h` (14.4 SDK).
- **Fix**: backport boostorg/fiber@a9186d0546 (2026-12-28), applied with `-p2` because the release
  tarball has no `include/` level. No other library in the 1.93.0 tarball uses such a guard.
- **Reading the log**: b2 continues past failures; search for `...failed`. `No best alternative for
  boost_graph_parallel` appears in good builds too (mpi is disabled).
- **Lockstep**: at 1.93.0 since 2027-01-01. Installing it means removing the core kegs first (`brew
  uninstall --force --ignore-dependencies boost`); `source-highlight` and `asciidoc` depend on it.
- **Retire when**: core moves past 1.93.0 to a release containing the commit, or backports it.

### chezmoi.rb
- **Problem**: 2.75.1 depends on `kbinani/screenshot`, whose `darwin.go` picks ScreenCaptureKit when
  `__ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__ > MAC_OS_VERSION_14_4`. The macOS 13 SDK does not
  define `MAC_OS_VERSION_14_4`, the preprocessor reads it as 0, and the build stops at `use of
  undeclared identifier 'SCScreenshotManager'`.
- **Fix**: build with `-tags noscreenshot`, which gopass provides (gopasspw/gopass#3442, in the
  pinned 1.18.3). The module comes in only through gopass's `pkg/otp` screen capture, which chezmoi
  never calls. Defining the macro in `CGO_CFLAGS` also works, for code without such a tag.
- **Lockstep**: at 2.75.1 since 2027-01-01. Re-copy the core formula on every bump and re-add the
  tag. `brew uninstall chezmoi` (the core keg) before the first tap install.
- **Retire when**: chezmoi sets the tag or drops the module, or the module's guard is fixed. Do not
  count on the last: its PR 38 had the fix and was closed unmerged (2026-09-22).
- **Upstream**: do not draft a chezmoi issue or PR. Its code of conduct bans contributors for any
  LLM-generated content.

### gcc.rb
- **Problem**: the macOS patch is referenced via a tap-relative `file:` path that Homebrew 6.x
  cannot resolve when loading from the JSON API. Not a compiler issue.
- **Fix**: replace the `file` reference with a pinned raw-URL patch (same diff, verified by
  `sha256`). Otherwise identical to homebrew-core.
- **Lockstep**: must track core's gcc version. Dependents resolve `Formula["gcc"]` to the *core*
  formula; `r` calls `Formula["gcc"].prefix.realpath` after its build and raised
  `Errno::ENOENT ... /usr/local/Cellar/gcc/16.2.0` while the tap keg was still 16.1.0
  (2026-10-15). A version lag here breaks dependents at install time, not at build time.
- **Ready to retire (checked 2027-01-01, Homebrew 7.0.25)**: `brew unpack --patch homebrew/core/gcc`
  loads the formula from the API and applies `Patches/gcc/gcc-16.2.0.diff`, and the formulas are
  otherwise identical. Retire at the next core bump, which rebuilds gcc anyway.

### gnupg.rb
- **Problem**: build time. Core runs `make check` with `--enable-all-tests`, three passes of the
  OpenPGP suite, on every from-source build. The two failures that started this override
  (`t-http-basic`, `t-ldap-parse-uri`) pass since 2.5.24_2 with `gnutls` rebuilt (probe of core's
  formula, 2027-01-01, stopped after about 25 of very roughly 390 OpenPGP tests, no failure).
- **Fix**: skip `make check`. Kept by choice for speed (2027-01-01), not because core fails.
- **Lockstep**: at 2.5.24_2 since 2026-12-20. Check core regularly, revisions included: they can
  carry security fixes and `brew outdated` does not show them.
- **Retire when**: the test time is acceptable. Same-named kegs cannot coexist, so there is no `gpg`
  (and no signing) while core's formula builds and tests.

### python@3.15.rb
- **Problem**: core references its sysconfig patch by a tap-relative path, which fails under the
  JSON API. (Core gates `--with-tail-call-interp` on Apple Clang >= 1700 itself since 3.15.2, so
  the override no longer differs there.)
- **Fix**: fetch the patch by pinned URL. Re-copy the core formula on every bump
  (`brew cat homebrew/core/python@3.15`).
- **Lockstep**: at 3.15.3 since 2026-12-20; the sysconfig patch is unchanged in core, so the pin
  stays at 1cf441a.
- **Ready to retire (checked 2027-01-01, Homebrew 7.0.25)**: `brew unpack --patch
  homebrew/core/python@3.15` applies the `file` patch under the API, and the formulas are otherwise
  identical. Retire at the next core bump, together with the Brewfile entry.

### pydantic.rb
- **Problem**: core (since 2.14.2) lists `python@3.14` beside `python@3.15` as a build/test
  dependency so its bottles carry both interpreters. No Ventura bottle for python@3.14 exists, so
  core's formula pulls in a from-source CPython 3.14 that nothing here uses (the tap's
  python@3.14 override was retired on 2026-10-25). That build used to die on
  `--with-tail-call-interp`; core now gates the flag, and whether core's python@3.14 builds here
  is untested.
- **Fix**: drop the `python@3.14` dependency; `python3_interpreters` derives the interpreter loop
  from `deps`, so install/test blocks are untouched. Re-copy the core formula on every bump
  (`brew cat homebrew/core/pydantic`) and re-remove the line. At 2.14.4 since 2026-12-05. Retire
  once core drops python@3.14 from pydantic.

### simdutf.rb
- **Problem**: node 26.10.0 builds V8 against the shared simdutf and calls its atomic base64 API.
  node builds with Homebrew LLVM (`fails_with :clang` build 1699), whose libc++ has
  `std::atomic_ref`; core simdutf builds with Apple Clang 15 and the SDK libc++, which lacks it, so
  `SIMDUTF_ATOMIC_REF` is unset, the atomic API is compiled out, and node's `mksnapshot` link fails
  with undefined `simdutf::atomic_*`. Under Apple Clang the base64 benchmark also fails to compile
  (it guards the calls by C++ version instead of `SIMDUTF_ATOMIC_REF`; simdutf/simdutf#1045).
- **Fix**: same toolchain rule as node (`fails_with :clang` build 1699, `llvm` build dep). No
  source patch: with LLVM's libc++ the benchmark compiles unpatched.
- **Lockstep**: at 9.6.0 since 2026-12-20. Every recent bump moved the soname (9.5.1 `.37` →
  `.39`, 9.6.0 `.39` → `.40`) with no revision bump of node, merve or ada-url in core, so all three
  were reinstalled from source each time (see "Override soversion bump strands source-built dependents"); node takes about 85
  minutes here.

### qtbase.rb
- **Problem**: Qt 6.12.0 requires macOS 14.4 (SDK 15, Xcode 16). homebrew-core passes
  `-DQT_NO_APPLE_SDK_AND_XCODE_CHECK=ON`, so configure succeeds on Ventura and compilation fails
  in `src/corelib/thread/qfutex_mac_p.h`: `os/os_sync_wait_on_address.h` (macOS 14.4 SDK) is
  missing. 6.12 made the Darwin futex unconditional (`QT_ALWAYS_USE_FUTEX`,
  `FutexAlwaysAvailable = true` in the public `qmutex.h`) and removed the Mach-semaphore mutex
  fallback (`qmutex_mac.cpp`); the generic Unix fallback uses `sem_init()`, which macOS does not
  implement, so reverting to 6.11's runtime-detected futex is not viable.
- **Fix** (four parts, all in one `patch :DATA` plus two formula lines):
  1. `qfutex_mac_p.h`: when the SDK lacks the header or `__MAC_OS_X_VERSION_MIN_REQUIRED <
     140400`, define the four `os_sync_*` functions as inline shims over
     `__ulock_wait2`/`__ulock_wake` (macOS 11+; the syscalls Qt 6.11 called directly and that
     libplatform's `os_sync_*` wrap). Verified against the macOS 13 SDK: both syscalls are
     exported by `libsystem_kernel`, timeouts report `ETIMEDOUT`, 32- and 64-bit waits and wakes
     work. The SDK header is used unchanged on 14.4+ targets.
  2. Deployment target: 6.12.0 also dropped core's `-DCMAKE_OSX_DEPLOYMENT_TARGET=min(host,
     sonoma)` (present 6.9.3-6.11.2), so Qt defaulted it to its 14.4 minimum: every object was
     built `-mmacosx-version-min=14.4` (the shim never engaged) and the result would not load on
     13. The formula pins `-DCMAKE_OSX_DEPLOYMENT_TARGET=#{MacOS.version}`; the patch teaches the
     installed `QtAutoDetectHelpers.cmake` (used by every qt* submodule via Qt6 BuildInternals)
     to honour `$MACOSX_DEPLOYMENT_TARGET` or the host version when older than Qt's minimum.
  3. SDK: 6.12.0 dropped `depends_on xcode: :build` too, so Homebrew picked the CLT's 13.3 SDK
     instead of Xcode 15.2's 14.2 SDK, and the Cocoa/Darwin code uses 14.0-14.2 API
     unconditionally (`NSView.clipsToBounds`, `EKAuthorizationStatusFullAccess`, CALayer HDR
     flag). The formula restores `depends_on xcode: :build`. Guards for the EventKit and HDR
     cases are kept in the patch so a 13-SDK build also works.
  4. `qcocoascreen.mm`: the screenshot path moved to `SCScreenshotManager` and
     `getCurrentProcessShareableContentWithCompletionHandler:` (14.4 SDK); restored the 6.11
     `CGDisplayCreateImageForRect` grab behind `QT_APPLE_SDK_EQUAL_OR_ABOVE(MACOS(14, 4))`.
- **Lockstep**: this is a Qt submodule override, so it must track homebrew-core's qtbase version
  exactly (see "Version-lag hazard" under Retired Overrides). Every other `qt*` formula still
  comes from homebrew-core. Install `oldcrow/macos13-fixes/qtbase` before `brew upgrade` or
  `brew bundle` touches the rest of Qt, so dependents reuse the keg.
- **Upstream**: none expected; Qt dropped macOS 13 deliberately. Retire with the machine.

### qtdeclarative.rb (and any further Qt submodule override of the same shape)
- **Problem**: core builds the submodules against the CLT 13.3 SDK and Qt 6.12 uses macOS 14 SDK
  API unconditionally (`qtdeclarative`: `NSColor.secondarySystemFillColor` /
  `tertiarySystemFillColor` in `qquickstyleconstants.mm`).
- **Fix**: core formula plus `depends_on xcode: :build` inside `on_macos`, so superenv uses Xcode
  15.2's 14.2 SDK. No source patch. The deployment target stays 13 via the patched
  `QtAutoDetectHelpers.cmake` that the tap qtbase installs. Generate further ones the same way
  (header comment naming the module and symptom, `on_macos` block, bottle block dropped), add a
  gated Brewfile entry between `qtbase` and `qt`, and keep every one in lockstep with core's Qt.
- **Install order**: core `brew upgrade qt` stops at the first failing module. Uninstall the core
  keg (`brew uninstall --ignore-dependencies <module>`), install the tap one, then rerun
  `brew upgrade qt`.
- **ABI check (2026-09-25)**: no risk to Apple Clang callers. Both libc++ header sets are ABI v1
  with the standard string layout; `std::string_view`, `std::tuple<result, size_t>`,
  `simdutf::result`/`full_result` and `internal::atomic_ptr` have identical size, alignment and
  offsets under AppleClang C++17/C++20 and LLVM 23; the virtual `implementation` class is guarded
  only by `SIMDUTF_FEATURE_*` build options (`std::vector` appears only under
  `SIMDUTF_INTERNAL_TESTS`); the dylib still links `/usr/lib/libc++.1.dylib` and imports only
  `__cxa_*` runtime symbols from it; no abi-tagged exports. An AppleClang-built caller ran
  correctly against the LLVM-built dylib.
- **Retire when**: homebrew-core simdutf builds with node's toolchain, or ships a bottle for this
  platform. Not Ventura-specific: any macOS with clang build <= 1699 and no simdutf bottle
  (Intel, Sonoma) hits the same mismatch.

### qtmultimedia.rb
- **Problem**: `qdarwinformatsinfo.mm` (darwin plugin) captures the structured binding
  `containerName` in two lambdas. C++20 P1091R3 allows that, but Clang implements it only from
  version 16; Apple Clang 15 fails with `reference to local binding 'containerName' declared in
  enclosing function`. Not an SDK issue: core already has `depends_on xcode` and
  `ENV.runtime_cpu_detection` (so `qtmultimedia` is in `runtime_cpu_detection_allowlist.json`).
- **Fix**: core formula minus bottle block, `patch :DATA` copying the binding to a plain local
  (`const char *const container`) used by both lambdas. Same lockstep and install-order rules as
  qtdeclarative above.
- **Retire when**: this machine leaves Apple Clang 15, or upstream stops capturing the binding.

### z3.rb
- **Problem**: (1) P0960R3 parenthesized aggregate init is unsupported by Apple Clang 15 (eight
  sites in six files); (2) `std::format` is unavailable in the macOS 13 SDK libc++. Core's
  `fails_with :clang` on Ventura selects Homebrew LLVM, which dies in z3's LTO probe.
- **Fix**: drop core's `fails_with :clang` block, brace-initialize or add constructors per site
  (`inreplace` in the install block), and force-include a `std::format` polyfill that avoids the
  SDK `<format>`.
- **Lockstep**: at 5.5.0 since 2026-12-20; the 5.3.1 fixes still apply unchanged and the 5.5.0
  build found no new site. Re-copy the core formula on every bump and re-apply the three changes.

## Retired Overrides
- **ada-url** (removed at core 4.1.1, 2026-12-05): the override backported ada-url/ada@d85b80412f11
  (missing `<vector>`, `<optional>`, `<concepts>` includes under libc++ 23) onto 4.0.0. 4.1.1
  contains the commit; core's formula builds and tests unpatched.
- **gnutls** (removed at core 3.8.14, 2026-12-05): the override forced
  `__attribute__((__unused__))` for `CRAU_MAYBE_UNUSED` in `lib/crau/crau.h`, where Apple Clang
  15 rejected C23 `[[__maybe_unused__]]` as a conflicting redeclaration. 3.8.14 restructured that
  block; the old patch no longer applies and core's formula builds and tests unpatched.
- **Retiring an installed override**: same-named formulas from two taps cannot coexist, and a
  leftover older keg counts. `brew uninstall --force --ignore-dependencies <name>`, then
  `brew install -s homebrew/core/<name>`. Dependents are broken in between (gnupg's `dirmngr`
  loads libgnutls), so do both in one step.
- **qtmultimedia** (removed at core 6.11.2): the override existed only to add
  `ENV.runtime_cpu_detection` so superenv would stop stripping `-march=`. homebrew-core now
  makes that call itself (citing QTBUG-113391), so the override was pure version lag — and by
  pinning 6.11.1 against a 6.11.2 qtbase it silently broke dependents (see below).
- **qttools** (removed at core 6.11.2): the override kept the vendored litehtml to dodge the
  litehtml 0.10 API break. homebrew-core now backports qlitehtml's upstream litehtml 0.10
  support as a patch (`Patches/qttools/litehtml-0.10.patch`) and builds against system litehtml.
  Same version-lag breakage as qtmultimedia.

**Version-lag hazard (learned 2026-09-06).** Qt submodules require exact-version siblings.
When core moved Qt to 6.11.2 while this tap still pinned qtmultimedia/qttools at 6.11.1,
`qtspeech` and `qttranslations` did not fail loudly: their CMake `find_package` fell back to a
*warning* ("Skipping the build as the condition \"TARGET Qt6::Multimedia\" is not met"),
configure and build succeeded in seconds with nothing to do, and only `cmake --install` failed
with "empty installation". Any Qt-submodule override in this tap must be version-bumped in
lockstep with core's Qt, or retired.

A lagging **qtbase** fails loudly instead (2026-12-04, core 6.12.1 against tap 6.12.0):
`brew upgrade qt` stops at the first module with `Could not find a configuration file for
package "Qt6" that is compatible with requested version "6.12.1"`. The config is present but one
patch version old. Bump the overrides (re-diff each against `brew cat homebrew/core/<name>`),
then `brew upgrade` the tap qtbase, qtdeclarative and qtmultimedia in that order before
`brew upgrade qt`.

- **libheif** (removed at core 1.23.1): the override existed only to add a missing
  `typedef struct heif_bad_pixel` that broke C consumers (imagemagick's `heic.c`). Upstream
  1.23.1 adds the typedef itself, and core 1.23.1 builds cleanly from source on this platform
  (verified: `imagemagick`/`jasper` rebuild and retain HEIC support). Do not re-add a patch —
  reopen only if a *new*, unrelated Ventura build failure appears.
