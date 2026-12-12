# Napoleon Runtime — Architecture and Feasibility

> **Status:** design record; the Phase 1 runtime store contract is implemented (§15.46) and audited for external
> build preparation (§15.47). No managed Wine runtime was downloaded, compiled, installed or executed. The external
> store volume `/Volumes/NapoleonVault` was absent, so no independent build or external-volume test was attempted.
> Accidental real VIctory test runs did execute VIctory's existing Wine (§15.46.6); nothing has been committed.
> The safe suite is an explicit 129-test allowlist (§15.47.5), not a skip filter.
> **Scope:** Napoleon’s own managed Windows compatibility runtime for macOS on Apple Silicon, built on upstream Wine.
> **Date:** 2026-12-05 (IST). **Applies to:** Napoleon `0.1.0` at `/Users/apple/Documents/Sanketh/Napoleon`
> (branch `main`, §15.44 changes plus the Phase 1 sources, both uncommitted).
> **Recorded in:** Napoleon’s own project documentation (`README.md` → **Managed runtime (Phase 1: store contract)**).

---

## 0. Executive summary

Napoleon today is a launcher that **detects** Windows compatibility runtimes somebody else installed (Whisky,
CrossOver, Homebrew Wine, GPTK) and **borrows** them. Napoleon Runtime is the next step: Napoleon builds, ships,
installs, validates, isolates, and updates its own Wine distribution, so a user does not need Whisky, a GPTK
licence, or a Homebrew Cask to run a Windows PC game.

The audit in §1 shows that the expensive half is already paid for. The scanner, the PE analyzer, the honest
compatibility verdicts, the execution lifecycle, the process monitor, the bounded log capture, the prefix guards,
and the single child-environment builder all exist in `NapoleonCore` and are provider-agnostic. What is missing is
exactly four things: a **runtime catalog/manifest model**, a **content-addressed runtime store**, a **prefix
isolation model** with DLL-override support, and a **graphics-backend descriptor**. Each of those maps to one
protocol in §6.

The hosted research changes the CPU story, and it also invalidates one of our own comments. Upstream Wine 11.23
(27 November 2026) shipped “Support for ARM64 macOS”, but that support means **Windows-on-ARM applications running
on a native ARM64 Wine**. It is **experimental and unofficial**, it **requires macOS 27**, and the tree that
produces it **requires an Apple Developer certificate, a provisioning profile, and a restricted entitlement**.
Wine 11.23 also added AVX emulation for x86 code on ARM64, so the route we should actually take, **x86-64 Wine
under Rosetta 2**, keeps improving rather than being retired. My recommendation is therefore: ship an x86-64 Wine
first, keep D3DMetal optional and user-supplied, and treat native ARM64 Wine as a *second runtime profile behind
the same interface*, revisited once Wine 12.0 ships and the entitlement workflow is predictable.

Two findings should be read before anything else:

1. **The current `RuntimeEnvironment` comment is wrong for modern macOS.** It says x86-64 Mac binaries are
   executed through Rosetta *automatically*. That is correct on this Mac today (macOS 26.6.2, Rosetta runtime
   present, `com.apple.oahd` running), but Apple has publicly committed that Rosetta becomes **available only for
   “certain older, unmaintained games” from macOS 28 onward**. A Rosetta-only strategy is not a ten-year bet; it
   is a bridge, and the runtime must be able to swap its CPU profile without changing its architecture.
2. **A full Wine build does not fit comfortably on this Mac’s internal disk.** The root volume has **8.3 GiB**
   free (measured `df -h /`), while an out-of-tree Wine build needs roughly 8–15 GB and up. The store is
   therefore relocatable from day one (§8), and Phase 1 gates any build on free space.

No source, test, or configuration file was modified. The only change outside this document is a short link in
`README.md`. VIctory, its prefix, `target/wine-cx`, D3DMetal, the GTA VI installation, the Whisky installation,
and the GPTK DMG were read only, and none of them is part of this design.

---

## 1. Audit of the existing Napoleon architecture

### 1.1 Method

Every file under `Sources/`, `Tests/`, and `Scripts/` was read (8,151 Swift lines across 19 source files, plus
70 XCTest cases). The audit answers one question per component: *can Napoleon Runtime reuse it unchanged, reuse
it after generalisation, or must it be replaced?* “Unchanged” means the type already accepts whatever the new
runtime would hand it.

### 1.2 Component inventory

| Layer | File | What it really does | Reusability for Napoleon Runtime |
|---|---|---|---|
| Models | `Models.swift` (233 l) | `ExecutableFormat`, `PEAnalysis`, `DiscoveredFile`, `GameTitle`, `ScanReport` | **Unchanged.** Format is CPU/ABI, not provider. |
| Binary analysis | `PEAnalyzer.swift` | PE32/PE32+ headers, import table, console markers, Mach-O magic, bounded marker scan | **Unchanged**, and it becomes load-bearing: imports are the input to the DLL resolver (§7). |
| Verdicts | `CompatibilityService.swift` | Evidence → `CompatibilityStatus` + `VerdictKind` + `VerdictAlternative` + reasoning | **Generalise:** one extra `VerdictAlternative` kind for the managed runtime. The reasoning model already supports N alternatives. |
| Scanning | `GameScanner.swift` | Actor, read-only, metadata + small header reads | **Unchanged.** |
| Selection | `LaunchService.swift` (46 l) | Backend registry, candidate list per verdict | **Generalise:** registry accepts a runtime-lifecycle-aware backend (§6). |
| Backend contract | `LaunchBackend.swift` | `info`/`refresh`/`canLaunch`/`launch`/`stop`/`gameDidEnd`; `ProcessTerminator` (SIGINT→TERM→KILL + tree walk) | **Unchanged.** `ProcessTerminator` is exactly what a wineserver tree needs. |
| Lifecycle | `ExecutionManager.swift` (213 l) | validate → launch → verify pid → monitor → record → report | **Unchanged.** |
| Session | `RunningGame.swift` | Per-session process, exit codes, bounded logs, termination enrichment (`err:module:import_dll`) | **Unchanged.** Its import-failure detection is already a dependency-health signal. |
| Metrics | `ProcessMonitor.swift` | `proc_pid_rusage` CPU + footprint | **Unchanged.** |
| History | `LaunchHistory.swift` | Persisted JSON launch records, export | **Generalise:** add `runtimeID`, `graphicsBackendID`, `prefixID` so a regression can be attributed (§5.5). |
| Shell | `ShellRunner.swift` | Bounded subprocess with timeout, environment, output capture | **Unchanged.** Already runs `wine --version` and `wineboot --init`. |
| Environment | `RuntimeEnvironment.swift` (67 l) | One child-environment builder: inherit user env, prepend runtime `bin` to PATH, set `WINEPREFIX`, overrides last | **Generalise.** Already the single choke point for `WINEDLLOVERRIDES`, `WINEDEBUG`, and graphics hints (§6.6). Its comment is stale (§1.3). |
| Wine detection | `RuntimeManager.swift` (510 l) | Candidate roots, executable-Wine probe, layout (`bin`/`lib`/`share`/wineserver), real `--version`, arch + Rosetta gate, GPTK status | **Generalise.** `WineInstallation` and `WineRuntimeLayout` are the right *validated runtime* model; they need `runtimeID`, `profile`, `manifestDigest`, `pathScope` (§5.2). |
| Prefixes | `WinePrefixManager.swift` (140 l) | `prefixRoot` (UserDefaults-overridable), per-game dir, `drive_c` + registry validation, `wineboot --init`, root-escape guard, delete-confirm | **Generalise.** Isolation and path guards exist; missing is *binding a prefix to a runtime* and *pinning an override set* (§6.5). |
| GPTK | `WineBackend.swift` → `GamePortingToolkitBackend` | Path-based GPTK detection, honest unavailable notes | **Unchanged** as a *borrowed* backend. The managed runtime gets its own backend ID. |
| Xbox | `XboxGDKBackend.swift`, `VIctory/` | Console-only gate, official launcher, stage parser | **Unchanged and out of scope.** Left exactly as it is. |
| UI | `RuntimeManagerView.swift` and siblings | Runtime cards, honest badges, canned-detail view, library, diagnostics | **Generalise:** one additional section for Napoleon Runtime. |
| CLI | `NapoleonCLI.swift` | Headless hardware/runtime/library diagnostics, `--selftest-native` | **Generalise:** add `napoleon-runtime status/list/validate` commands. |
| Tests | `CoreTests` (34), `WhiskyRuntimeTests` (14), `GPTKDetectionTests` (5), `XboxGDKBackendTests` (17) | Real-execution, honest-detection, and prefix-guard tests | **Pattern reused.** New work follows it: real files, real processes, no mocking of the thing under test. |

### 1.3 Three facts the audit corrected

1. **`RuntimeEnvironment.requiresRosetta` overstates Rosetta’s permanence.** The comment claims Rosetta runs
   x86-64 Mach-O binaries “automatically”. True today, unsafe as a design assumption (§2.4). The API should
   return a CPU-profile enum (`translateX86_64`, `nativeARM64`, `unavailable`) instead of `Bool`.
2. **`WineInstallation.isRunnable` is a *detection* predicate, not an *integrity* predicate.** It proves the
   binary starts and the layout exists; with no manifest it cannot distinguish a tampered runtime from a pristine
   one. The runtime store adds exactly that (§5.1).
3. **`WinePrefixManager` accepts a user-overridable root but never probes the volume.** Prefixes on FAT/exFAT
   silently break (case folding, no symlinks, no POSIX permissions), so external storage needs an explicit
   capability probe before it is accepted (§8.3).

### 1.4 What is genuinely missing

- **No catalog or manifest.** Nothing describes “a runtime release”: no identity beyond the `wine --version`
  string, no file list, no hashes, no provenance.
- **No store.** Runtimes are whatever the probes happen to hit: no managed directory, no install transaction,
  no rollback.
- **No runtime ↔ prefix binding.** Any detected runtime can open any prefix, and Wine upgrades a prefix in place
  on first run, so two runtimes sharing one prefix corrupt it.
- **No graphics-backend concept.** `GamePortingToolkitBackend` is a parallel *backend*, not a set of DLLs that can
  be layered onto a Wine tree. There is no way to express “this runtime + D3DMetal” or “this runtime + DXMT”.
- **No dependency resolver.** `PEAnalyzer.imports` is parsed and displayed but never used to predict or repair
  what a title needs (§7).
- **No integrity or provenance model.** Nothing is hashed or signed, so nothing can be verified before it runs.

### 1.5 Reusable surface, quantified

Of the 19 source files, **11 need no change** and **8 need additive generalisation**. **Two are new subsystems**
(catalog/validator, runtime store actor). Nothing has to be deleted, and every current backend keeps working from
its current detection path. The “do not remove existing Napoleon functionality” requirement is satisfied
*structurally*: the managed runtime arrives as an additional `LaunchBackend` behind the existing protocol.

---

## 2. Hosted research: upstream Wine on macOS today

Every claim carries a source. Anything I could not verify is marked **unverified**; no number is invented to fill
a gap.

### 2.1 Release status (verified 2026-12-05)

| Fact | Value | Source |
|---|---|---|
| Latest stable | Wine 11.0, archive `wine-11.0.tar.xz`, **33,172,240 bytes** | [dl.winehq.org/wine/source/11.0/](https://dl.winehq.org/wine/source/11.0/) |
| Latest development | Wine 11.23, archive **47,026,792 bytes**, dated 2026-11-27; Wine 12.0-rc1 released 2026-12-04 | [Wine 11.23 announcement](https://www.winehq.org/news/2026112701), [Wine 12.0-rc1](https://www.winehq.org/news/2026120401) |
| 11.23 headline | “Support for ARM64 macOS”; bundled vkd3d 2.2; “AVX support in 32-bit emulation on ARM64” | [Wine 11.23 announcement](https://www.winehq.org/news/2026112701) |
| Release cadence | Development builds every two weeks; a stable release each January | WineHQ release history |
| Licence | `LGPL-2.1-or-later` (wine/`LICENSE`) | [wine/LICENSE](https://gitlab.winehq.org/wine/wine/-/raw/master/LICENSE) |

### 2.2 What “ARM64 macOS support” actually means

Upstream’s own documentation, the patch series, and the wiki agree on the shape:

- **What it is.** Windows **ARM64** PE binaries executing on a **native ARM64 Wine**. It is not “Wine rewritten for
  Apple Silicon in a way that also runs x86-64 games natively”. x86/x86-64 Windows code still goes through
  Wine’s emulation layer.
- **Status.** Ars/press coverage calls it *initial* support; WineHQ lists it as a feature of a **development**
  release (11.23), not of the stable 11.0 branch. It is not an officially supported configuration.
- **OS requirement.** The patch series makes the documentation say “macOS 10.15 or later (for x86_64), or
  **macOS 27 (for ARM64)**” ([patch v2 12/12](https://list.winehq.org/hyperkitty/list/wine-gitlab@list.winehq.org/message/YIUK6M7ZIJ7WJWWYV7QN2PIH4UE6OQ2V/)). The stated reason: although the needed APIs exist in macOS 26.5,
  the dyld shared cache placement prevents PAGEZERO from reserving the low 8 GB, which can stop large
  non-relocatable executables from loading. On macOS 27 PAGEZERO can reserve the whole low 8 GB.
- **Signing.** Two new `configure` options, `--enable-codesign-identity` and `--enable-provisioning-profile`. A
  **restricted entitlement** is required to run Wine, so an **Apple Developer account**, a signing certificate,
  and a provisioning profile are build inputs. Building without them warns that “Wine will crash on launch on an
  unmodified macOS system” ([MR12716 patch 4/12](https://list.winehq.org/hyperkitty/list/wine-gitlab@list.winehq.org/message/KI4INPSDVIK7PCZQ7NIAJVKAJU3MKPTO/)).
- **Two ABI hazards named upstream.** (a) The Windows ARM64 ABI keeps the TEB in `x18`, which collides with
  Apple’s ABI; macOS 26.5 added an “x18 custom ABI” thread mode, and the alternative temporary workaround is
  linking with `-platform_version macos 11.0 11.0` so `x18` is not cleared. (b) macOS uses **16 KB pages**,
  Windows uses 4 KB; Wine can approximate but “it is not possible to fully emulate 4K page semantics”
  ([wine-devel, 2026-08-07](https://list.winehq.org/hyperkitty/list/wine-devel@list.winehq.org/thread/CKG5CEN2BE5VRXZ7O7NX4YUSBH3247WH/)).

**Consequence for Napoleon.** Native ARM64 Wine is attractive for Windows-on-ARM titles and for removing Rosetta
from the path, but it cannot be the *first* runtime profile: it needs macOS 27 (this Mac runs 26.6.2), an Apple
Developer certificate, a provisioning profile, a restricted entitlement, and acceptance of page-size semantics we
do not control. It is a **profile**, not a foundation.

### 2.3 The x86-64 route that works today

The WineHQ macOS build guide for Apple silicon says plainly that “Wine is not ready yet to be built for ARM…
this guide will guide you to make a build for x86 that you will run with Rosetta”
([MacOS-Building wiki](https://gitlab.winehq.org/wine/wine/-/wikis/MacOS-Building)). The verified shapes:

- Build **x86-64** Wine in an `arch -x86_64` shell, with x86-64 dependencies (`bison`, `pkg-config`, `molten-vk`,
  `gnutls`, `sdl2`, `libusb`, GStreamer stack, `ffmpeg`, SANE, libgphoto2), and configure with
  `--build=x86_64-apple-darwin --enable-archs=i386,x86_64 --without-x --without-wayland`.
- WineHQ notes that 32-bit *Wine* is impossible since macOS Catalina removed 32-bit support; 32-bit **Windows**
  programs run inside the 64-bit Wine via its CPU emulator (and, from 11.23, with AVX support on ARM64).
- Rosetta must be installed; macOS executes x86-64 Mach-O images through it transparently.

This is exactly the shape of the runtimes on this machine today, measured rather than assumed:

| Runtime | Wine binary | Tree size | Layout |
|---|---|---|---|
| Whisky shared runtime | `…/Whisky/Libraries/Wine/bin/wine64` — **Mach-O x86_64** | **845 MB** (`lib` 593 MB, `share` 251 MB, `bin` 652 KB) | `bin`, `lib`, `share`, `wineserver` — exactly what `WineRuntimeLayout` checks |
| VIctory Wine tree (read only) | `target/wine-cx/bin/wine` — **Mach-O x86_64** | **932 MB** (`lib` 856 MB incl. `lib/wine` 782 MB and `lib/external` 67 MB, `share` 11 MB, `bin` 2.9 MB) | Same layout, with D3DMetal under `lib/external` |

### 2.4 Rosetta 2, and why the runtime must not assume it forever

Apple’s current support article states that Rosetta “is available for any Mac with Apple silicon using macOS 27
or earlier”, and that “starting with macOS 28 … Rosetta functionality will be available only for certain older,
unmaintained games that rely on Intel-based frameworks”
([Apple Support 102527](https://support.apple.com/en-us/102527), updated 2026-09-21).

Concretely for us:

- x86-64 Wine through Rosetta is **the correct choice now** (2026, macOS 26.6.2) and remains correct through
  macOS 27.
- It is **not** a durable assumption for macOS 28+. A runtime store that hardcodes “we are an x86-64 install”
  would need a re-architecture at exactly the moment Rosetta narrows.
- Therefore the store models a **CPU profile** on every runtime (§5.2) and the environment builder emits profile
  hints instead of assuming translation (§6.6).

### 2.5 Provenance and supply chain

Three upstream properties matter for design, not opinion:

1. Release tarballs are published on `dl.winehq.org` as `wine-X.Y.tar.xz`; the **size** is available from HTTP
   headers before download (used in §2.1 and §8), so a pre-flight disk check costs one `HEAD` request.
2. Wine Mono and Wine Gecko are versioned artefacts Wine loads at runtime from `share/wine/mono` and
   `share/wine/gecko`, not part of the Wine source tarball. A distribution that claims to run .NET Framework
   and embedded-HTML titles must ship them or declare their absence honestly.
3. The license is LGPL-2.1-or-later, which permits redistribution of a **relinked or separately packaged** work
   with notices and corresponding source (§9). No CLA-style restriction blocks a Napoleon distribution.

---

## 3. Decision record

Each decision is stated with the alternative it beat and the evidence that decided it. Reversing any of them
should require amending this table, not silently diverging from it.

| # | Decision | Alternatives rejected | Why |
|---|---|---|---|
| **D1** | Managed runtime ships an **x86-64 Wine** (i386+x86_64 Windows programs) executed through Rosetta | (a) native ARM64 Wine; (b) universal binary | (a) needs macOS 27, an Apple Developer certificate, provisioning profile, restricted entitlement, and upstream still calls it initial; this Mac is on 26.6.2. (b) Wine’s build system does not produce one binary that serves both translation profiles. Native ARM64 stays a *second profile* (§2.2). |
| **D2** | Runtime binaries are built **out of tree**, in a pinned container-like toolchain, and stored as **immutable, content-addressed directories** | (a) build in place in the repo; (b) install into `/usr/local`; (c) one mutable “current” tree | (a) needs 8–15 GB on a disk with 8.3 GiB free; (b) needs root and collides with Homebrew; (c) makes rollback and verification impossible. |
| **D3** | **Never point Napoleon at Apple’s GPTK redistributable.** D3DMetal is an *optional user-supplied component* detected inside a user’s own GPTK install | (a) download and bundle D3DMetal; (b) treat the evaluation DMG as a runtime | (a)/(b) contradict §15.44 and Apple’s Game Porting Toolkit licence, which does not allow redistribution of the evaluation environment; the DMG is a redistributable of the *evaluation environment*, not a Wine runtime. |
| **D4** | **One immutable runtime per prefix**, recorded inside the prefix; a runtime mismatch **refuses** to launch instead of migrating silently | (a) auto-upgrade prefixes in place; (b) share one prefix between runtimes | Wine upgrades prefixes in place on first run; two runtimes over one prefix corrupt it. Refusing is honest and matches Napoleon’s existing “refuse rather than mislead” rule. |
| **D5** | **DLL overrides are derived, layered, and pinned per prefix**, never global | (a) user edits `user.reg`; (b) environment variable only | A single `WINEDLLOVERRIDES` string cannot express “builtin except for these two”; regressions become unattributable; and a global override silently changes every other game (§7). |
| **D6** | Graphics support is a **descriptor applied to a runtime**, not a separate backend | (a) keep one backend per graphics stack | Today `GamePortingToolkitBackend` duplicates launch plumbing purely because D3DMetal was modelled as a backend. Backends should describe *where* a program runs, descriptors describe *how it renders* (§6.7). |
| **D7** | Everything that writes large or restorable data is **relocatable through one store root**, defaulting to Application Support and overridable to `NapoleonVault` | (a) hardcode Application Support; (b) put the store in the repo | 8.3 GiB free internally; the repo already carries a 1.1 GB `.build`; a user-controlled external root keeps the internal disk alive (§8). |
| **D8** | The existing four backends are **kept, unmodified in behaviour**; the managed runtime is a **fifth backend** | (a) fold Whisky/GPTK into the new runtime; (b) deprecate detection | “Do not remove existing Napoleon functionality.” Detection remains the fallback when the managed runtime is absent. |
| **D9** | Integrity is **manifest-based (SHA-256 per file) + optional signature**, verified **before** a runtime is used | (a) trust the filesystem; (b) verify only at download | Verification at use is what catches a partially deleted tree, a stale symlink, or a tampered DLL between downloads (§5.4). |
| **D10** | **No silent network calls**: installs and updates are explicit user actions with a dry-run | (a) background auto-update | Napoleon’s existing rule: nothing proprietary is downloaded without the user’s action; also keeps the CLI usable offline. |

---

## 4. How we build and maintain a reproducible Wine distribution

### 4.1 Why reproducibility is a product requirement

A bug report that says “the game is black” is unactionable if two machines claiming “Wine 11.23” differ in
compiler, dependency versions, or patches. The distribution exists to make the question “which binary produced
that log?” answerable from the log alone.

### 4.2 Build profiles (the only two we plan)

| Profile | Target | Toolchain | Status after §2 |
|---|---|---|---|
| `macos-x86_64` | x86-64 Mach-O Wine + Windows PE `i386,x86_64` | Xcode CLT + x86-64 Homebrew prefix `/usr/local` (or a pinned x86-64 SDK sysroot) | **Primary.** Documented by WineHQ, already proven on this machine by two independent x86-64 runtimes. |
| `macos-arm64-woa` | ARM64 Mach-O Wine + Windows PE `arm64` (+ `x86_64` emulation) | macOS 27 + Apple Developer certificate + provisioning profile + restricted entitlement | **Experimental, later.** Upstream-initial, macOS 27 only, needs a restricted entitlement (§2.2). |

### 4.3 The build recipe as data

A build is described by a **recipe file** in the repo (`Runtime/Recipes/macos-x86_64/wine-11.23.json`), not by
a script with values buried in it:

- `upstream`: tarball URL, expected size (from `HEAD`), SHA-256, signature if upstream publishes one.
- `configure`: the exact argument list (`--build=x86_64-apple-darwin --enable-archs=i386,x86_64 --without-x
  --without-wayland --prefix=/opt/napoleon-runtime/<id>` plus any Napoleon patch set).
- `patches/`: an ordered list of `.patch` files with their own hashes, applied with `git am`-free `patch -p1`.
- `dependencies`: the pinned set and version numbers (`molten-vk`, `gnutls`, `sdl2`, `libusb`, GStreamer stack,
  `ffmpeg`, `bison`, `pkg-config`), so the dependency list is reviewable in one place.
- `components`: Wine Mono and Wine Gecko versions, each with URL + SHA-256, downloaded separately.
- `outputs`: `bin/`, `lib/`, `share/` with a generated `manifest.json`.

A recipe is **immutable once released**: changing it produces a new runtime ID (§5.2), never a re-release.

### 4.4 Reproducible build mechanics

1. **Pinned inputs.** Tarball + SHA-256 + patch set + dependency versions are all in the recipe; the recipe has
   its own hash, which becomes part of the runtime ID.
2. **Pinned environment.** `SOURCE_DATE_EPOCH` set to the recipe’s timestamp, `-fdebug-prefix-map` for the
   build directory, and a fixed `--prefix` path so paths do not leak into binaries. Full bit-reproducibility of
   Clang output across machines is achievable but must be *measured*, not assumed: Phase 2 defines success as
   “two independent builds produce identical per-file hashes for the ELF/Mach-O outputs and identical
   `share/` trees”, and records the first pair of hashes as evidence.
3. **Clean-room separation.** The build never runs inside the Napoleon repository. `.build` is already 1.1 GB;
   a Wine tree beside it would push the disk over the edge (§8).
4. **Artifact assembly.** `make install DESTDIR=<stage>` produces a staged tree; a small assembler strips build
   paths, writes `manifest.json` (`path`, `size`, `mode`, `sha256`, `symlink target`), and seals it.

### 4.5 Maintenance cadence

| Trigger | Action | Test gate |
|---|---|---|
| Wine stable release (January) | New recipe on the stable branch | Full validation matrix (§5.4) + one real game smoke set |
| Wine development release, monthly | New recipe on the development channel | Validation matrix; no game regression requirement |
| Upstream security advisory for a bundled dependency | Emergency recipe; mark previous channel **quarantined** | Validation matrix |
| Napoleon patch set change | New recipe with new ID; previous stays installable | Directive tests (§10) |
| Wine Mono / Gecko release | Component-only update inside the same runtime ID if the manifest allows, otherwise new ID | Component presence + `wine --version` smoke |

### 4.6 What we deliberately do **not** do in phase 1

- No Wine-Staging/Crossover-style patch pile. Every patch costs a maintenance and attribution obligation; Phase 4
  adds at most a small, documented set (e.g. a branding/version string, a path-handling fix demonstrated by a
  failing test).
- No `cargo` or `meson`-based vendoring of graphics stacks into the Wine build. Graphics stacks are separate
  components with their own manifests (§6.7), so they can move independently and be replaced.
- No cross-architecture hacks (universal binaries, `lipo` of Wine). The profile model (§5.2) covers it honestly.

---

## 5. Runtime installation, versioning, validation, and updating

### 5.1 Store layout (single root, relocatable)

```
<storeRoot>/NapoleonRuntime/
  catalog.json                     # available + installed runtimes (small, human-readable)
  lock                             # exclusive lock for install/update transactions
  runtimes/
    wine-11.23-x86_64-napoleon.1.<recipeHash8>/
      manifest.json                # every file: path, size, mode, sha256
      manifest.sig                 # detached signature of manifest.json
      bin/ lib/ share/             # the Wine tree, immutable
      components/
        wine-mono-11.3.0/          # versioned, hash-pinned
        wine-gecko-2.47.4/
      LICENSE  COPYING.LIB  AUTHORS  NOTICE-napoleon-runtime.txt
  graphics/
    dxmt-<ver>/ d3dmetal-external-<ver>/ vkd3d-<ver>/   # descriptors, §6.7
  staging/                         # in-progress installs (same volume, atomic rename)
  trash/                           # removed runtimes pending cleanup
  receipts/                        # per-install/update receipts for audit
```

Rules that make this safe:

- **Immutability.** Nothing writes inside a `runtimes/<id>` directory after sealing. A missing or changed file is a
  *validation failure*, never a repair-in-place.
- **Atomic publish.** An install is staged under `staging/<id>.partial`, validated, then `rename(2)`d into
  `runtimes/<id>`. Same-volume rename is atomic; therefore `staging/` and `runtimes/` must live on the same volume
  (enforced, not assumed).
- **Deletion is two-phase.** `runtimes/<id>` → `trash/<id>.<timestamp>` → delete. A runtime that is still
  referenced by a prefix is refused for deletion: “this runtime is pinned by 2 prefixes” (§6.5).
- **No symlinks outside the tree.** The manifest records symlink targets; any target escaping the runtime root
  fails validation (Wine does use relative symlinks internally on some builds, so relative targets are allowed).

### 5.2 Versioning model

Two different things are versioned, and the design keeps them apart:

1. **Runtime ID** (identity): `wine-<upstreamVersion>-<profile>-napoleon.<recipeRevision>.<recipeHash8>`, e.g.
   `wine-11.23-x86_64-napoleon.1.3f9c1a2b`. It changes whenever anything in the recipe, patch set, or dependency
   pins change. It is the only thing prefixes and logs record.
2. **Channel** (selection): `stable`, `development`, `experimental-arm64`. A channel is a pointer to an ID, not an
   identity. “Update” means moving a channel pointer, never mutating a runtime.

```swift
public struct RuntimeProfile: Sendable, Hashable, Codable {
    public enum CPUTranslation: String, Sendable, Codable {
        case rosetta2      // x86-64 Mach-O via Rosetta 2 (D1)
        case native        // native ARM64 Mach-O
        case unavailable   // host cannot execute this profile
    }
    public let machOArch: String        // "x86_64" | "arm64"
    public let windowsArchs: [String]   // ["i386", "x86_64"] | ["arm64", "x86_64"]
    public let translation: CPUTranslation
    public let minimumOSVersion: String // e.g. "11.0" or "27.0"
    public let signing: RuntimeSigning  // adhoc | developerID | entitlementRestricted
}

public struct RuntimeManifest: Sendable, Codable {
    public let runtimeID: String
    public let upstreamVersion: String   // "11.23"
    public let profile: RuntimeProfile
    public let recipeDigest: String
    public let builtAt: Date
    public let entries: [ManifestEntry]  // relative path, size, mode, sha256 | symlink target
    public let components: [RuntimeComponent], // mono, gecko, patches, notices
}

public struct InstalledRuntime: Sendable, Equatable {
    public let manifest: RuntimeManifest
    public let rootURL: URL
    public let wineBinaryURL: URL
    public let state: RuntimeState       // .verified .unverified .damaged(String) .quarantined
    public let channels: [String]
}
```

`WineInstallation` (existing, §1.2) is **not** replaced. `InstalledRuntime` produces one when it is complete and
verified, so every existing backend, view, and test keeps working with a managed runtime as a source.

### 5.3 Installation protocol

```swift
public protocol RuntimeInstalling: Sendable {
    func availableRuntimes() async throws -> [RuntimeCatalogEntry]
    /// Dry-run first: returns measured sizes and the volume check (§8.3) without writing.
    func planInstall(_ id: String, into store: RuntimeStoreRoot) async throws -> InstallPlan
    func install(_ plan: InstallPlan, progress: @Sendable (InstallProgress) -> Void) async throws -> InstalledRuntime
    func remove(_ id: String, force: Bool) async throws
}
```

A `LaunchBackend` cannot hand out a runtime by itself, so installation lives in a protocol of its own and the
backend consumes its result. Sequence for `install`:

1. **Plan.** Resolve the channel to an ID, fetch the (small) manifest and signature, verify the signature, then
   compute the required bytes (downloads + staged tree + final tree + 10% headroom) and compare with free space on
   the store volume. Refuse before downloading any archive if it does not fit.
2. **Download.** Fetch archives into `staging/<id>.partial/downloads/`, verifying **size and SHA-256** from the
   manifest as each file completes.
3. **Unpack.** Extract into `staging/<id>.partial/tree/`, preserving modes and relative symlinks. Archives are
   extracted by a system tool (`tar`/`ditto`), never by a library that ignores modes.
4. **Assemble.** Apply components (Mono, Gecko, notices, graphics descriptors are *not* copied in; they are
   referenced), write `manifest.json`, write `NOTICE` files.
5. **Validate.** Run §5.4 validation on the staged tree. Any failure → quarantine and delete staging; the store
   is unchanged.
6. **Publish.** `rename` staging → `runtimes/<id>`; update `catalog.json` by atomic replace; write a receipt.

**Interrupted transactions** are the normal case, not the exception: a `staging/*.partial` directory is always
safe to delete, and the store’s recovery step deletes any partial older than an hour after a crash.

### 5.4 Validation levels

Validation is layered so a cheap check can fail fast and an expensive check is only run when needed.

| Level | What it checks | Cost | When |
|---|---|---|---|
| **L0 Structure** | required directories exist; `bin/wine*`, `bin/wineserver`, `lib/wine`, `share/wine` | ms | every launch-safe read |
| **L1 Manifest** | every manifest entry exists with the recorded size and mode; no extra top-level trees | ~1–3 s warm (≈10k files) | store open, before any launch |
| **L2 Hashes** | SHA-256 of every manifest entry (or only `bin/`, `lib/wine/*/`, `lib/*.dylib` for the fast path) | seconds–tens of seconds | after install, after update, weekly in background, on demand |
| **L3 Execution** | run `<wine> --version` in a **private throwaway prefix** (`WINEPREFIX` in the store’s `staging/`), require exit 0 and a parseable version | ~1–10 s | after install/update; when a launch fails with a loader error |
| **L4 Smoke** | `wineboot --init` into a throwaway prefix, then `cmd /c exit 0`, then `wineserver -k` | ~10–60 s | after install/update only |
| **L5 Components** | Mono/Gecko presence and hashes; graphics descriptor target presence | ms | with L1 |

Design commitments for validation:

- **Never validate inside a game prefix.** L3/L4 always use a throwaway prefix under `staging/`, so validation can
  never mutate a prefix a title depends on.
- **Validation results are cached with the manifest digest + a filesystem timestamp watermark.** A cached pass is
  invalidated when any manifest-covered path’s mtime changes, which is cheap to scan and conservative.
- **A failed L1/L2 produces `state = .damaged(detail)`**, which the Runtime Manager shows with a one-click
  “Reinstall this runtime” action and which the backend refuses to launch with. No silent fallback to the Whiskery
  or GPTK backend happens on behalf of a broken *managed* runtime selected by the user; the user is asked.
- **`--version` is parse-only, not “runnable”.** The existing `isRunnable` keeps meaning “starts + complete layout”;
  `state == .verified` additionally means “matches its manifest”.

### 5.5 Updating

- **Channels, not in-place updates.** An update installs a *new* runtime ID side by side. Nothing is downloaded on
  top of a working runtime.
- **Pinning.** Each prefix records `runtimeID`; updating a channel does **not** move an existing prefix. The user
  chooses per title: “keep runtime”, “move to <new id>” (creates a new prefix by copying the game’s `drive_c`
  registries state *only if* the user opts in — see §6.5 for why copying is disallowed by default).
- **Rollback is free**: the previous runtime is still on disk; switching back is a pointer change.
- **Quarantine.** A channel can be marked `quarantined` (bad build, security issue). Quarantined runtimes are never
  chosen for new prefixes; existing prefixes are warned and allowed to launch only after explicit confirmation.
- **Storage reclamation.** “Prune” removes unreferenced non-current runtimes oldest first, never the runtime a
  channel points at, never anything pinned by a prefix.

---

## 6. Prefix management and the pluggable graphics architecture

### 6.1 What exists today and what it cannot do

`WinePrefixManager` already gives us: a managed root, one directory per game, a path-escape guard
(`target.hasPrefix(root + "/")`), `drive_c` + `system.reg`/`user.reg` initialisation checks, duplicate-init
protection, and explicit delete confirmation. Its gaps are structural, not cosmetic:

| Gap | Consequence today |
|---|---|
| No runtime binding | A prefix initialised by Wine 7.7 (Whisky) can later be opened by Wine 11.x; Wine upgrades it in place and the user cannot tell which binary last touched it. |
| No override ownership | `WINEDLLOVERRIDES` is passed ad hoc per launch; nothing records what a prefix’s DLLs actually are. |
| No snapshot/restore | A bad driver install is unrecoverable without deleting the prefix. |
| No volume capability check | An external, case-insensitive volume is accepted until something breaks. |
| No state model | “Initialised” is inferred from two registry files; there is no `initialising`/`damaged` distinction. |

### 6.2 Prefix identity and layout

A prefix is addressed by a **stable ID** derived from title + backend, never by its display name (the current
`sanitize(name)` path allows two titles that sanitise identically to collide: “A/B” and “A:B” both become “AB”).

```swift
public struct PrefixRecord: Sendable, Codable, Equatable {
    public let prefixID: String          // stable, opaque: sha256(titleKey + backendID)[0..<16]
    public let titleKey: String
    public let runtimeID: String         // pinned runtime (D4)
    public let createdAt: Date
    public let lastUsedAt: Date
    public let state: PrefixState        // .creating .ready .orphanedRuntime .damaged(String)
    public let overrides: OverrideSet    // §7.3 — pinned, layered
    public let graphics: GraphicsDescriptorID?  // §6.7
    public let snapshots: [SnapshotRef]  // §6.4
}
```

On disk (inside the prefix root, so an external store keeps prefixes together with the data they belong to):

```
<prefixRoot>/<prefixID>/
  napoleon-prefix.json     # PrefixRecord (the only file Napoleon itself reads/writes)
  runtime-link             # text file: the runtimeID this prefix was created with
  drive_c/ dosdevices/ system.reg user.reg userdef.reg   # Wine-owned
```

Napoleon writes only its own metadata at the prefix root and never writes into `drive_c/`; `napoleon-prefix.json` lives next to the
registries, and the runtime-link is a plain file, not a symlink (a symlink would be followed by some tools and
confuse ownership).

### 6.3 Lifecycle and safety rules

1. **Create** uses the *verified* runtime, `wineboot --init`, then writes `PrefixRecord.state = .ready` only after
   `system.reg` and `user.reg` exist (the existing check).
2. **Open** requires `record.runtimeID` to resolve to an installed, `verified` runtime. If it does not:
   `state = .orphanedRuntime`, the launch is refused, and the UI offers three explicit actions — reinstall that
   runtime, switch the prefix to a compatible runtime (only same-architecture, same-profile), or discard.
3. **Never migrate silently.** Switching runtime for an existing prefix requires an explicit confirmation that
   states Wine will upgrade the prefix in place and that the previous state can only be recovered from a
   snapshot taken automatically before the switch (§6.4).
4. **Delete** keeps the existing confirmation, plus refuses while `state == .creating` or while a game is running.
5. **Never touch foreign prefixes.** Whisky’s `~/Library/Application Support/com.isaacmarovitz.Whisky/Bottles`,
   CrossOver’s bottles, VIctory’s `target/wineprefix-play`, and anything outside `prefixRoot` stay read-only and
   out of scope. The existing root guard already enforces this; the new code keeps the same guard and adds a
   regression test that asserts it for the new record files too.

### 6.4 Snapshots

A prefix is small compared with a Wine tree (VIctory’s, measured read-only, is **1.4 GB**, but that one carries
installs; a fresh Napoleon prefix is closer to 40–90 MB). Snapshots are therefore practical:

- **Mechanism:** a snapshot is an APFS **clonefile** copy (`cp -c`) under `<prefixRoot>/<prefixID>/snapshots/<ts>/`
  with a small JSON index. Clonefile makes this near-free in space when the volume is APFS; the
  design always reports *apparent* size and *physical* size separately, because claiming “0 bytes” would be
  dishonest.
- **Triggers:** before a runtime switch, before applying an override set change, before installing a graphics
  descriptor, and on explicit request. Retain last 3 by default, configurable.
- **Fallback on non-APFS volumes:** degrade to a plain copy, and if free space is insufficient, refuse the snapshot
  and refuse the destructive operation that needed it (rather than proceeding without a safety net).

### 6.5 Runtime ↔ prefix compatibility matrix

| Runtime state | Prefix created by same runtime ID | Prefix created by another runtime (same profile) | Prefix created by another profile |
|---|---|---|---|
| `.verified` | launch | confirm + snapshot, then launch | refuse |
| `.unverified` (never fully validated) | launch with warning | refuse | refuse |
| `.damaged` | refuse, offer repair | refuse | refuse |
| `.quarantined` | confirm + warning | refuse | refuse |
| runtime missing | `.orphanedRuntime`, refuse | refuse | refuse |

### 6.6 The single environment choke point

`RuntimeEnvironment.wineEnvironment` stays the only place a Wine child gets its environment. It gains, in fixed
order (later wins):

1. inherited user environment;
2. runtime `bin` prepended to `PATH`;
3. `WINEPREFIX`;
4. **profile hints** (`ROSETTA_ADVERTISE_AVX` for x86-64-on-ARM64 profiles, `WINEDEBUG` default `-all` unless
   Napoleon is in verbose/diagnostic mode);
5. **override set** rendered to `WINEDLLOVERRIDES` (§7.3);
6. **graphics descriptor** variables (`D3DMETAL_*`, `DXMT_*`, `DXVK_HUD`, `VKD3D_CONFIG`, … only those declared by
   the descriptor, §6.7);
7. request overrides (user/back-end explicit).

Every variable a step adds must be declared in the step’s type, so a test can assert the *exact* environment a
launch would use without starting anything. That is the pattern `WhiskyRuntimeTests.testWineEnvironment*`
already established, and it is what makes the override design testable.

### 6.7 Pluggable graphics backend

**Today’s problem.** `GamePortingToolkitBackend` is a copy of the Wine backend with a different detection path.
Its existence encodes a graphics decision as an execution-backend choice. Adding DXMT the same way would produce
a third copy; adding a second graphics stack on the same runtime would be impossible.

**Design.** A graphics backend is a **descriptor bound to a runtime and a prefix**, never a backend ID:

```swift
public struct GraphicsBackendDescriptor: Sendable, Codable, Equatable {
    public let id: String                 // "d3dmetal-external-4.0b3", "dxmt-0.7", "vkd3d-proton-3.0", "wined3d"
    public let displayName: String
    /// Which Direct3D versions this descriptor serves and by which mechanism.
    public let APIs: [GraphicsAPI]        // .d3d9/.d3d10/.d3d11/.d3d12/.dxgi/.vulkan/.opengl/.metal
    public let mechanism: Mechanism       // .metalNative | .vulkanMetal | .opengl | .gdiCPU
    public let requirements: Requirements // e.g. "D3DMetal.framework at lib/external", "MoltenVK or KosmicKrisp ICD"
    public let provenance: Provenance     // .bundled | .userSupplied(path) | .system
    /// DLL name → (override mode, source path inside the descriptor)
    public let dllOverrides: [OverrideSpec]
    /// Environment variables this descriptor owns, with values.
    public let environment: [String: String]
    /// How to prove at runtime that the descriptor is actually in use.
    public let healthCheck: HealthCheck   // e.g. log line to look for, or probe executable
}

public protocol GraphicsProviding: Sendable {
    func descriptors(for profile: RuntimeProfile) async -> [GraphicsBackendDescriptor]
    func availability(_ d: GraphicsBackendDescriptor, in runtime: InstalledRuntime) async -> Availability
    /// Applies the descriptor to a prefix by rendering override specs — never by copying files into the tree.
    func apply(_ d: GraphicsBackendDescriptor, to prefix: URL, overrides: OverrideSet) async throws -> OverrideSet
}
```

Candidate descriptor set (evidence and licence in §9):

| Descriptor | D3D coverage | Mechanism | Provenance | Notes |
|---|---|---|---|---|
| `wined3d` | D3D 9–11 | OpenGL | bundled in Wine | Always available; the honest baseline and the fallback. |
| `vkd3d` (Wine’s bundled) | D3D 12 | Vulkan | bundled in Wine | Needs a Vulkan ICD on macOS. |
| `dxmt` | D3D 10/11 | Metal (native Metal encoder) | bundled (LGPL-2.1+) | Best-fit modern option for D3D11 on Apple Silicon. |
| `dxvk` + MoltenVK/KosmicKrisp | D3D 9–11 | Vulkan→Metal | bundled (zlib) + Apache-2.0 / Mesa | Secondary; requires an ICD. |
| `d3dmetal-external` | D3D 12/11/10 | Metal | **user-supplied only** | Never downloaded or bundled (D3 §9.4). Detected inside a user’s GPTK install, exactly as §15.44 now does. |

**Key rule:** applying a descriptor **never writes into the runtime tree**. It produces override specs and
environment variables resolved against the descriptor’s own storage. That is what keeps runtimes immutable (D2)
and graphics swappable per prefix (D6).

### 6.8 Health checks and honest reporting

A descriptor must be able to answer “am I actually running?”. Two mechanisms, in order:

1. **Declared log signature.** The descriptor names a string its stack prints to stderr when it initialises
   (e.g. a version banner). Napoleon scans the bounded log tail (`RunningGame.logTail`) after launch and records
   `graphicsVerified: true/false` in the launch record. If false, the UI says the descriptor is *configured but
   unconfirmed*, never “active”.
2. **Declared probe.** For descriptors with a CLI (`dxdiag`-like or vendor probe), run it inside the prefix with
   a short timeout, parse, discard.

Until one confirms, the UI wording is exactly like §15.44’s GPTK badge: **Configured**, **Confirmed**, or
**Unavailable** — no invented success.

---

## 7. Dependencies and DLL overrides

### 7.1 The four kinds of dependency a Windows title has

| Kind | Example | Who supplies it | What Napoleon can do |
|---|---|---|---|
| **Wine builtin DLLs** | `kernel32`, `d3d11`, `mscoree` | the runtime | Nothing to do; but version matters, so the runtime ID is recorded in the launch record. |
| **Redistributables** | VC++ 2015-2022 x64, .NET Framework 4.8, DirectX end-user runtime | the prefix | Detect absence from PE imports, offer a *declared* redistributable component, never silently install. |
| **Windows-only system DLLs** | `d3dx9_43`, `xinput1_3`, `mfplat`, `d3dcompiler_47` | Wine or a native override | Map to overrides (§7.3); some come from `.NET`/DirectX redistributables. |
| **The game’s own DLLs** | engine DLLs, mod loaders, anti-cheat | the installation | Never touch; only read imports to predict failures. |

### 7.2 Inferring dependencies (with no heuristics stronger than the evidence)

`PEAnalyzer` already returns the import table. The dependency resolver turns that into a **prediction**, not a
verdict:

1. Collect imports from the main PE plus every `.dll`/`.exe` in the installation root (existing scanner rules,
   bounded depth).
2. For each import, resolve in this order: is the DLL shipped in the install directory? → is it a Wine builtin
   (list from the runtime manifest, which enumerates `lib/wine/*/` files)? → is it a Windows redistributable
   Napoleon knows about? → **unknown**.
3. Known redistributable absence produces a *hint* attached to the compatibility verdict (“imports
   `vcruntime140.dll`; the Microsoft Visual C++ 2015-2022 redistributable is a known supplier”), exactly like the
   existing verdict alternatives.
4. **Installation of redistributables is always explicit.** Napoleon never downloads Microsoft binaries
   automatically; it points at the user’s own installer or the documented path and records the result.

`RunningGame.enrichTerminationReason` already recognises `err:module:import_dll` in Wine’s stderr. That becomes
the *feedback* half of the loop: a runtime import failure is matched back to the predicted dependency list, which
turns “it crashed” into “it asked for `d3dx9_43.dll`, which this runtime does not provide as a builtin; a native
override or the DirectX end-user runtime is required”.

### 7.3 Override model

Wine’s mechanism is `WINEDLLOVERRIDES="name=mode[;name=mode]"`, where mode ∈ `native`, `builtin`, `native,builtin`,
`builtin,native`, plus `d` (disabled). A single environment string is a terrible owner of this knowledge: it cannot
express “everything builtin except these two”, it is invisible after the fact, and it silently affects every title.

```swift
public struct OverrideSpec: Sendable, Codable, Equatable {
    public let dll: String            // normalised lowercase, without ".dll"
    public let mode: OverrideMode     // .native .builtin .nativeThenBuiltin .builtinThenNative .disabled
    public let source: OverrideSource // .graphicsDescriptor(id) | .runtimeDefault | .titleProfile | .user
}

public struct OverrideSet: Sendable, Codable, Equatable {
    public let entries: [OverrideSpec]
    /// Rendering order: runtimeDefault → graphicsDescriptor → titleProfile → user (later wins per DLL).
    public func rendered() -> String          // -> $WINEDLLOVERRIDES value, deterministic order
    public func merged(with other: OverrideSet) -> OverrideSet
}
```

Rules:

- **Layer order is fixed and recorded**, so the prefix knows *why* each override exists. Every entry carries its
  source; a user override that contradicts a descriptor is displayed as such (“your override replaces the
  graphics backend’s”).
- **Rendering is deterministic** (sorted by DLL name), so two identical states produce a byte-identical
  environment—testable without launching.
- **The prefix pins its OverrideSet.** Moving to a new runtime does not inherit a new descriptor silently; the
  user is shown a diff.
- **Builtin lists come from the runtime manifest**, not a hand-written table, so a runtime that lacks a DLL cannot
  claim to override it with a builtin.
- **Never edit `system.reg`/`user.reg` by hand.** Wine writes its own `DllOverrides` section; Napoleon’s authority
  is the environment string plus the recorded set, which keeps prefix state recoverable and diffable.

### 7.4 Console/runtime variants that should exist

| Variant | What it changes | Why it exists |
|---|---|---|
| `default` | `WINEDEBUG=-all`, no console window | Normal play. |
| `diagnostic` | `WINEDEBUG=+loaddll,+module,err+all`, `WINEDLLOVERRIDES` unchanged | Captures the data the dependency resolver needs without changing behaviour. |
| `verbose-graphics` | descriptor’s own debug flags | Proves which graphics stack is live (§6.8). |

All three are **rendered by `RuntimeEnvironment`**, so a diagnostic run can never accidentally differ from a
normal run except in logging.

---

## 8. Storage plan, including `NapoleonVault`

### 8.1 The measured situation (2026-12-05)

| Item | Value | Method |
|---|---|---|
| Root volume | `/dev/disk3s3s1`, 460 GiB, 66% used, **8.3 GiB available** | `df -h /` |
| Attached disks | `disk0` only | `diskutil list` |
| `/Volumes` | only `Macintosh HD` | `ls /Volumes` |
| `NapoleonVault` | **not present / not mounted** | `mount`, `diskutil list` |
| Napoleon repo `.build` | 1.1 GB | `du -sh .build` |
| `~/Library/Application Support/Napoleon` | 4.5 MB | `du -sh` |
| Whisky Wine runtime (read only) | 845 MB | `du -sh` |
| VIctory Wine tree (read only) | 932 MB | `du -sh` |
| VIctory prefix (read only) | 1.4 GB | `du -sh` |

**The external drive named `NapoleonVault` is not connected to this Mac at the time of writing.** The design must
therefore work fully without it and treat it as an optimisation, not a requirement. Nothing in this document
assumes it exists, and no path is hardcoded to it.

### 8.2 Store root policy

One resolvable **store root**, checked in order:

1. explicit user setting (`napoleon.runtimeStoreRoot`), e.g. `/Volumes/NapoleonVault/NapoleonRuntime`;
2. if a volume labelled `NapoleonVault` is mounted and passes the §8.3 probe, offer it *once* in the UI (never
   silently switch, because that orphans existing prefixes);
3. default `~/Library/Application Support/Napoleon/Runtime`.

Prefixes follow the store but can be split: `napoleon.prefixRoot` already exists and stays authoritative. The
Runtime Manager shows both roots and their volume, so a user can see “runtimes on vault, prefixes on internal”.

### 8.3 Volume capability probe (must pass before a root is accepted)

| Capability | Why | Probe |
|---|---|---|
| APFS (or HFS+), **case-sensitive check** | Wine prefixes on case-insensitive volumes behave differently; FAT/exFAT lack symlinks and POSIX modes. | Create `a` and `A` in a temp dir; both existing ⇒ case-insensitive ⇒ warn (allowed, labelled). |
| POSIX symlinks | Wine creates them inside `drive_c` | `FileManager.createSymbolicLink` → read back |
| POSIX permissions | Wine expects mode bits | create file, `chmod 0700`, stat |
| Executable bit honoured | a runtime must launch from the volume | create + chmod +x + execute a tiny shell script |
| Volume free space reporting | disk-space gating (§8.4) | `URLResourceValues.volumeAvailableCapacityForImportantUsage` ≥ reported |
| Local-ish latency | Wine is extremely sensitive to latency | measure create/read/delete of 500 small files; warn above a threshold |
| Not a network mount | NFS/SMB breaks wineserver | `statfs` filesystem type name |

Failures are **refusals with a reason**, not warnings, for the runtime store; prefixes may accept a
case-insensitive volume with an explicit acknowledgement.

### 8.4 Disk-space estimate (the number we owe before downloading anything)

Every figure is either measured on this machine or derived from a measured tree; derivations are shown.

**A. Wine runtime tree (installed, immutable)**

| Component | Estimate | Basis |
|---|---|---|
| `lib/wine/` (Windows PE DLLs + unix side) | 350–800 MB | measured `lib/wine` 782 MB (VIctory, incl. D3DMetal-adapted build) and 398 MB (Whisky 7.7) |
| `lib/` third-party dylibs (gnutls, freetype, SDL2, ffmpeg, aom, x265…) | 150–250 MB | measured 593 MB Whisky `lib` minus its 398 MB `lib/wine` ⇒ ≈195 MB external |
| `share/` (NLS, fonts, Mono, Gecko, docs) | 40–260 MB | 251 MB (Whisky, includes Mono+Gecko) and 11 MB (VIctory, without them) |
| `bin/` | 3–5 MB | 2.9 MB (VIctory), 652 KB (Whisky) |
| **Per installed runtime** | **≈ 550 MB – 1.3 GB**, plan **1.0 GB** | |

**B. Graphics descriptors**

| Descriptor | Size | Basis |
|---|---|---|
| `dxmt` (Metal D3D 10/11) | 30–120 MB | **unverified**; a D3D→Metal stack of comparably scoped DLLs |
| `dxvk` + MoltenVK/KosmicKrisp ICD | 60–150 MB | MoltenVK `libMoltenVK.dylib` measured 7.8 MB in Whisky; DXVK DLLs + ICD add tens of MB |
| `vkd3d` (Wine bundled) | 0 (already in the tree) | measured |
| `d3dmetal-external` | 0 downloaded; detected in the user’s GPTK install | measured D3DMetal.framework 67 MB in the VIctory tree (not copied, referenced) |

**C. Prefixes**

| Item | Estimate | Basis |
|---|---|---|
| Fresh prefix | 40–90 MB | **derived, unverified on this Mac**: no Napoleon prefix exists yet (`WinePrefixes` is 0 B). VIctory’s 1.4 GB prefix includes its game install. Phase 2 measures and records the real number. |
| Per snapshot | apparent = prefix size; physical ≈ 0 on APFS clonefile | APFS clone semantics |

**D. Build environment (only for building our own runtime)**

| Item | Estimate | Basis |
|---|---|---|
| Wine source tarball | 47 MB (11.23) / 33 MB (11.0) | measured via HTTP headers |
| Unpacked Wine source | **1.0–1.5 GB** | ≈20–30× the compressed tarball; **unverified until measured** |
| Out-of-tree build directory | **6–9 GB** | ≈5–8× the source tree (objects, PE DLLs, unix libs, debug symbols); **unverified** |
| x86-64 dependency prefix (Homebrew `/usr/local` style) | **2–4 GB** | gnutls, freetype, SDL2, GStreamer, ffmpeg, libusb, molten-vk, bison, pkg-config; **unverified** |
| Staging install tree | 1.0 GB | from A |
| **Total per full build** | **≈ 11–16 GB** peak (source + build dir + dependency prefix + staging) | derived |

**E. Napoleon side**

| Item | Estimate | Basis |
|---|---|---|
| Repo `.build` after adding tests | +50–200 MB | 1.1 GB today |
| Store metadata (catalog, manifests, receipts) | < 5 MB | |

**F. Comfortable totals**

| Scenario | Disk needed | Internal disk has 8.3 GiB |
|---|---|---|
| Install one prebuilt x86-64 runtime + 4 prefixes + 1 descriptor | **≈ 1.7–2.3 GB** | **Fits.** |
| Keep two runtimes + 6 prefixes (update + rollback) | **≈ 2.8–4.0 GB** | **Fits, but tight** (a 1.4 GB `.build` and macOS headroom already consume the rest). |
| Build the runtime ourselves | **≈ 11–16 GB** | **Does not fit.** Requires `NapoleonVault`, or pruning `.build` plus an external volume. |

### 8.5 Consequences

1. **Phase 1 ships no runtime.** It is Python-free, download-free, build-free: catalog, manifest model, store
   actor, validator, probes, UI skeleton. Zero disk impact beyond a few hundred KB.
2. **Phase 2 measures before it promises.** The three unverified rows (source tree, build dir, x86-64 dependency
   prefix) are measured on a *small* target first — `wine --version`-only build (`--without-*` minimal
   configuration) — and the numbers replace the ranges in this document, with the command and date recorded.
3. **`NapoleonVault` is the plan, not the premise.** The design works on the internal disk for installation and
   play, and *requires* an external volume only for building. When the volume appears, the store root moves via an
   explicit, logged migration (move + re-verify manifest + update `catalog.json`); prefixes may stay put.
4. **No build is attempted while free space < 20 GB (the 11–16 GB estimate plus 25% headroom).** Enforced by the plan step, not by a warning
   in a comment.

---

## 9. Licensing and redistribution

**This section is engineering diligence, not legal advice.** Every licence below was read from the project’s own
file as of 2026-12-05; a Napoleon release must ship the actual texts (§9.6) and the user should obtain counsel
before a commercial release.

### 9.1 Matrix

| Component | Licence (verified) | Redistributable by Napoleon? | Obligations when we ship it |
|---|---|---|---|
| **Wine** | **LGPL-2.1-or-later** (`LICENSE`, plus `COPYING.LIB`) | **Yes** | Ship licence text; state our modifications; make our modified Wine source (patch set) available; allow relinking (we must not integrate it into a way that prevents the user from replacing Wine) |
| **Wine Mono** | Mixed: **MIT / LGPL / GPL-with-exception / MSPL / MPL-1.1 / BSD-4-Clause-UC** per `wine-mono` `COPYING` (Fedora tracks it as `GPL-2.0-or-later AND LGPL-2.1-only AND MIT AND BSD-4-Clause-UC AND MS-PL AND MPL-1.1`) | **Yes**, as a separate component | Ship the full aggregated licence bundle it provides; do not claim a single licence |
| **Wine Gecko** | **MPL / GPL / LGPL tri-licence** (historically MPL-1.1/GPL-2.0/LGPL-2.1; current 2.47.4 packaging lists MPL-2.0, GPLv2, GPLv3, LGPL-2.1, LGPL-3.0); Mozilla trademark rights not granted | **Yes**, as a separate component | MPL-1.1 requires source availability for MPL-covered files; **do not use Mozilla marks**; ship notices |
| **DXMT** | **LGPL-2.1-or-later** (`LICENSE`) | **Yes** | Same class of obligation as Wine; ship source/offer; runtime relocation is only partially supported today (dxmt issue #152), so the descriptor **references** it in the store rather than copying it into a runtime tree |
| **DXVK** | **zlib/libpng** (`LICENSE`) | **Yes** | Preserve the notice; mark altered versions; do not misrepresent origin/claim authorship |
| **MoltenVK** | **Apache-2.0** (`LICENSE`) | **Yes** | Ship licence + NOTICE; state changes |
| **KosmicKrisp** (Mesa Vulkan-on-Metal ICD) | **Mesa-style pairing**: MIT for most of Mesa, **X11-style** for some drivers; **needs a per-file audit before bundling** | Probably, after audit | Full licence bundle; per-file check of the Vulkan-on-Metal driver directory |
| **vkd3d** (bundled in Wine) | **LGPL-2.1-or-later** | Yes (already inside Wine) | Covered by the Wine bundle |
| **XQuartz / X11** (if X11 support is ever enabled) | MIT/X11 + others | Not planned | We build `--without-x` |
| **SDL2, gnutls, freetype, ffmpeg, libusb, gstreamer** (Wine mac deps) | SDL2 zlib; gnutls LGPL-2.1+; freetype FTL/GPLv2 dual; ffmpeg LGPL-2.1+ (or GPL if configured so); libusb LGPL-2.1+; GStreamer LGPL-2.0+ | Yes | Aggregate of the above; **ffmpeg must be configured LGPL-only** (no `--enable-gpl`) |
| **Apple D3DMetal / Game Porting Toolkit** | **Apple proprietary**, evaluation environment not redistributable | **No** | Never bundled, never downloaded by Napoleon (D3). A user’s own GPTK install may be *detected* (as §15.44 already does) and *referenced* |
| **Microsoft redistributables** (VC++ runtime, .NET Framework, DirectX end-user) | Microsoft licence | **No** | Never bundled or auto-downloaded (§7.2) |
| **Stage Manager / Metal drivers** | Apple system | n/a | Provided by the OS |

### 9.2 The LGPL question, answered concretely

Wine is LGPL-2.1+ *as a library*, and the practical obligations are:

1. **State changes.** Our patch set is small and published in the recipe (§4.3); the NOTICE names each patch.
2. **Corresponding source.** Wine is unchanged upstream code plus our patch set, so “the source is
   `wine-<ver>.tar.xz` + `patches/*.patch`” is a complete answer, provided we publish the patch files alongside
   the runtime (the store keeps `components/patches/` for exactly this reason).
3. **Relinking.** The replacement obligation is about *our* added code. Napoleon is a separate process that
   launches Wine with an environment; it links nothing into Wine. That is the most LGPL-friendly possible shape,
   and it is the shape we already have (§1.2: `Process`-based).
4. **Front-page notice.** Each shipped runtime carries `NOTICE-napoleon-runtime.txt` listing Wine, DXMT, DXVK,
   MoltenVK and their versions.

### 9.3 Trademarks

- **Wine** is a WineHQ mark; use it nominatively (“built on Wine 11.23”) and never as a product name. Product
   name remains **Napoleon Runtime**.
- **Mozilla/Gecko/Firefox** marks are not usable; Wine Gecko ships as a component with its own notices.
- **Microsoft, DirectX** marks: nominative use only in compatibility notes.
- **Apple, Metal, Game Porting Toolkit, D3DMetal**: nominative use only. Do not redistribute.

### 9.4 The GPTK boundary (unchanged from §15.44)

Apple’s Game Porting Toolkit evaluation environment is explicitly a *evaluation* redistributable. Napoleon’s
position stays:

- **Detect** a user’s own GPTK install (path probe, `bin/wine` executable check) — already implemented and tested
  (`GPTKDetectionTests`).
- **Reference** its D3DMetal framework as a user-supplied graphics descriptor — a *path in the user’s own
  directory*, never copied into the store.
- **Never** download, bundle, or ship it, and never claim it is part of Napoleon Runtime.

### 9.5 What Napoleon must ship in every runtime bundle

`LICENSE` (LGPL-2.1 + COPYING.LIB), `AUTHORS`, the patch set, `NOTICE-napoleon-runtime.txt` (component table with
versions and licences), `LICENSES/` (one file per bundled component licence), and a `SOURCE.txt` stating the exact
upstream tarball URL, its SHA-256, and the recipe hash. The store’s `receipts/` keeps the same data per install.

### 9.6 Open questions carried into Phase 5

- Per-file audit of KosmicKrisp/Mesa before it becomes a bundled descriptor.
- Whether Wine Mono’s GPL-with-exception components (ICSharpCode.SharpZipLib) create distribution obligations
  for a mixed bundle: the safest reading is “ship the aggregate licence and source offer exactly as Wine does”.
- Whether to publish our runtime artefacts publicly (a requirement if a *commercial* downstream redistributes,
  not a requirement for a private build).

---

## 10. Architecture (as proposed)

```
Sources/NapoleonCore/Runtime/NapoleonRuntime/          (new, UI-free)
  RuntimeProfile.swift        CPU profile, translation mode, minimum OS, signing mode
  RuntimeManifest.swift       manifest + entries + components (Codable, hashed)
  RuntimeCatalog.swift        catalog.json model, channels, quarantine flags
  RuntimeStoreRoot.swift      store root resolution + volume capability probe (§8.3)
  RuntimeValidator.swift      L0–L5 validation (§5.4), throwaway-prefix execution
  RuntimeStore.swift          actor: install/remove/prune/migrate, atomic publish, lock
  RuntimeInstaller.swift      plan → download → unpack → assemble → validate → publish
  GraphicsBackends/
    GraphicsBackendDescriptor.swift   descriptor model (§6.7)
    Wined3dDescriptor.swift           baseline (always available)
    DXMTDescriptor.swift              bundled, LGPL-2.1+
    DXVKDescriptor.swift              optional, zlib
    D3DMetalExternalDescriptor.swift  user-supplied path only (D3)
  Dependencies/
    ImportResolver.swift        PE imports → builtin / redist / unknown (§7.2)
    OverrideSet.swift           layered overrides, deterministic rendering (§7.3)
  PrefixStore.swift             PrefixRecord persistence, runtime binding, snapshots

Sources/NapoleonCore/Runtime/NapoleonWineBackend.swift   (new backend, existing LaunchBackend protocol)

Modified (additive only):
  RuntimeManager.swift          + managed-runtime candidates feeding the same WineInstallation model
  RuntimeEnvironment.swift      + profile hints, override rendering, descriptor env (§6.6)
  WinePrefixManager.swift       + PrefixRecord binding, compatibility matrix (§6.5)
  LaunchHistory.swift           + runtimeID / descriptorID / prefixID / graphicsVerified
  CompatibilityService.swift    + one VerdictAlternative for the managed runtime
  NapoleonCLI.swift             + runtime status/list/validate
  RuntimeManagerView.swift      + “Napoleon Runtime” section (install state, validation, channels)
```

**Backend ID:** `napoleon-runtime`. It appears in `LaunchService` next to `native`, `wine`, `gptk`, `xbox-gdk`,
and it is selectable **only** when at least one verified managed runtime exists — otherwise it is simply absent from
the candidate list, exactly like GPTK today is absent without a detected tree.

---

## 11. Incremental roadmap

Each phase has an exit criterion that is **observable and testable**; no phase is “done” because code exists.
Every phase keeps all four existing backends working, and none requires admin rights, a network connection at
launch time, or touching VIctory.

### Phase 1 — Foundation (no runtime, no downloads, no builds)

| Deliverable | Testable exit criterion |
|---|---|
| `RuntimeProfile`, `RuntimeManifest`, `RuntimeCatalog` models (Codable) | Round-trip encode/decode equality tests; a manifest with a forbidden absolute path or an escaping symlink is rejected |
| `RuntimeStoreRoot` resolution + volume capability probe | Probe against a temp dir on the internal volume passes all checks (symlink, mode, case detection, exec); probe result is a value type with reasons, never a Bool |
| `RuntimeValidator` L0/L1 implemented; L2 hashing implemented; L3–L5 stubbed behind a protocol | L0/L1/L2 pass on a **synthetic tree** built by the test (`bin/wine` placeholder, `lib/wine`, `share/wine`, 5 files with known hashes); corrupted file ⇒ `.damaged` with the exact path |
| `RuntimeStore` actor with lock, atomic publish (rename), two-phase delete | Concurrent install of the same ID ⇒ one succeeds, one gets a typed “already installed” error; interrupted staging is reclaimed by recovery |
| `PrefixRecord` persistence + `prefixID` derivation | Two titles that sanitise identically get distinct IDs (regression for the `sanitize` collision, §6.2) |
| CLI: `napoleon runtime status` / `list` / `validate <id>` | Prints store root, free space, installed runtimes; exits non-zero on `.damaged` |
| Runtime Manager UI section: store root, free space, empty state | Matches the honest-empty-state pattern of the GPTK card |

**Disk impact:** < 10 MB. **Protected assets touched:** none.

### Phase 2 — Installation of a prebuilt runtime

| Deliverable | Testable exit criterion |
|---|---|
| `RuntimeInstaller` plan/download/unpack/assemble/publish | Install from a **local fixture archive** (a 2 MB synthetic runtime) reproduces its manifest exactly and passes L1+L2 |
| Disk-space gating | Plan refuses with the measured deficit when the store volume lacks `required × 1.25` |
| `NapoleonWineBackend` (`napoleon-runtime`) | With a fixture runtime whose “wine” is a shell script printing a version and exiting 0, the backend reports ready, launches, and records the runtime ID — no real Wine needed for the unit test |
| Compatibility alternative for the managed runtime | `CompatibilityService` prefers it only when verified; GPTK/Whisky candidates remain unchanged in existing tests |
| Real-runtime smoke (manual, documented) | First real x86-64 Wine installed into the store; L3+L4 pass; `wine --version` recorded in the doc with date |

### Phase 3 — Prefix isolation and overrides

| Deliverable | Testable exit criterion |
|---|---|
| Prefix ↔ runtime binding, compatibility matrix (§6.5) | Missing runtime ⇒ `.orphanedRuntime` and launch refusal; switching runtime requires confirmation and takes a snapshot first |
| `OverrideSet` layering + deterministic rendering | Same inputs ⇒ byte-identical `WINEDLLOVERRIDES`; source attribution preserved through merges |
| `RuntimeEnvironment` extension (§6.6) | A test asserts the **complete** environment a launch would use for a given runtime+prefix+descriptor, with no process started |
| Snapshots (APFS clonefile with plain-copy fallback) | Snapshot → modify `drive_c` → restore reproduces the original tree hash; refusal path tested on an insufficient-space fixture |

### Phase 4 — Graphics descriptors

| Deliverable | Testable exit criterion |
|---|---|
| Descriptor model + `wined3d` baseline | Baseline descriptor available for every verified runtime |
| One real descriptor (DXMT or vkd3d, whichever audits clean first) | Availability probe correctly reports missing/misconfigured; applying it changes only the override set and declared env |
| Health check + `graphicsVerified` in launch records | Descriptor marked **Configured** until the log signature appears; tests cover both outcomes |
| `d3dmetal-external` (user-supplied path) | Detected from an existing GPTK tree (read-only); never copied; correctly reports unavailable without GPTK |

### Phase 5 — Building our own runtime

| Deliverable | Testable exit criterion |
|---|---|
| Build recipe + patch set + assembler script (outside the repo) | Two independent builds on the same machine produce identical per-file hashes for `bin/` and `lib/wine/*/` (or the differences are enumerated and explained) |
| Measured disk/time figures replace §8.4’s unverified rows | Document updated with command, date, and numbers |
| Signature verification of manifests | Tamper test: flip one byte in `manifest.json` ⇒ signature check fails and install is quarantined |
| Channel updates + rollback | Install v2 beside v1, keep prefixes pinned to v1, switch one prefix, roll back |

### Phase 6 — Native ARM64 profile (conditional)

Preconditions, all required: macOS 27 available, an Apple Developer certificate + provisioning profile, Wine 12.0
+ stable ARM64 macOS support, and a real title that benefits. Only then does a `macos-arm64-woa` profile enter the
catalog. If the preconditions are not met by the time Phase 5 ships, this phase is deferred, not half-built.

### Sequencing rationale

Prefix isolation (Phase 3) is deliberately **before** graphics descriptors (Phase 4): a descriptor is
meaningless without a trustworthy place to pin it, and override layering is what a descriptor actually is. Similarly,
installation of a *prebuilt* runtime (Phase 2) precedes *building* one (Phase 5), because installation is the path
every user needs and building is the path only we do.

---

## 12. Sources and local evidence

All web sources were accessed **2026-12-05**. Local measurements were taken on the same day.

### 12.1 Upstream and platform sources

| Ref | Source | Used for |
|---|---|---|
| [W1] | [Wine 11.23 release announcement](https://www.winehq.org/news/2026112701) | ARM64 macOS support, vkd3d 2.2, AVX in 32-bit emulation |
| [W2] | [Wine 12.0-rc1 announcement](https://www.winehq.org/news/2026120401) | Release phase and timing |
| [W3] | [Phoronix: Wine 11.23 released](https://www.phoronix.com/news/Wine-11.23-Released) | Corroboration that ARM64 support is initial and macOS 27-gated |
| [W4] | [WineHQ wiki: MacOS Building](https://gitlab.winehq.org/wine/wine/-/wikis/MacOS-Building) | x86-64 build recipe, dependencies, `--enable-archs=i386,x86_64` |
| [W5] | [wine-gitlab patch v2 12/12 (macOS 27 requirement, PAGEZERO)](https://list.winehq.org/hyperkitty/list/wine-gitlab@list.winehq.org/message/YIUK6M7ZIJ7WJWWYV7QN2PIH4UE6OQ2V/) | macOS 27 minimum and its technical reason |
| [W6] | [wine-gitlab patch 4/12 (codesign identity, provisioning profile)](https://list.winehq.org/hyperkitty/list/wine-gitlab@list.winehq.org/message/KI4INPSDVIK7PCZQ7NIAJVKAJU3MKPTO/) | Restricted entitlement and crash-on-unmodified-macOS warning |
| [W7] | [wine-devel: 4K/16K page semantics](https://list.winehq.org/hyperkitty/list/wine-devel@list.winehq.org/thread/CKG5CEN2BE5VRXZ7O7NX4YUSBH3247WH/) | Page-size limitation |
| [W8] | [Apple Support 102527: Rosetta availability](https://support.apple.com/en-us/102527) | macOS 28 restriction to older unmaintained games |
| [W9] | [Wine source archives](https://dl.winehq.org/wine/source/) | Tarball sizes for 11.0 and 11.23 |
| [W10] | [Wine LICENSE](https://gitlab.winehq.org/wine/wine/-/raw/master/LICENSE) | LGPL-2.1-or-later |
| [W11] | [Wine Mono COPYING](https://github.com/wine-mono/wine-mono/blob/main/COPYING) | Mixed-licence aggregate |
| [W12] | [Wine Gecko wiki](https://wiki.winehq.org/Gecko) | Gecko packaging and versioning |
| [W13] | [Wine Gecko licence discussion (tri-licence)](https://www.winehq.org/pipermail/wine-devel/2007-October/060091.html) | MPL/GPL/LGPL tri-licence |
| [W14] | [DXMT](https://github.com/3Shain/dxmt) and [issue #152](https://github.com/3Shain/dxmt/issues/152) | LGPL-2.1-or-later, relocation limitations |
| [W15] | [DXVK LICENSE](https://github.com/doitsujin/dxvk/blob/master/LICENSE) | zlib/libpng |
| [W16] | [MoltenVK LICENSE](https://github.com/KhronosGroup/MoltenVK/blob/main/LICENSE) | Apache-2.0 |
| [W17] | [Mesa KosmicKrisp tree](https://gitlab.freedesktop.org/mesa/mesa/-/tree/main/src/kosmickrisp) | Vulkan-on-Metal ICD, per-file licence audit required |
| [W18] | [Apple Game Porting Toolkit](https://developer.apple.com/games/game-porting-toolkit/) | Proprietary evaluation environment |

### 12.2 Local evidence (read-only unless stated)

| Evidence | Command | Result |
|---|---|---|
| Host | `sw_vers` | macOS 26.6.2, build 25G83, arm64 |
| Rosetta | `launchctl print system/com.apple.oahd`, `file` on runtimes | `oahd` running, state `running`; `/Library/Apple/usr/libexec/oah/libRosettaRuntime` present |
| Internal free space | `df -h /` | 460 GiB volume, 66% used, **8.3 GiB available** |
| External volume | `diskutil list`, `mount`, `ls /Volumes` | `disk0` only; `/Volumes` has only `Macintosh HD`; **`NapoleonVault` not mounted** |
| Whisky runtime | `du -sh`, `file` | 845 MB; `bin/wine64` is Mach-O x86_64 |
| VIctory Wine tree | `du -sh`, `file` | 932 MB; `bin/wine` is Mach-O x86_64; `lib/external/D3DMetal.framework` 67 MB |
| VIctory prefix | `du -sh` | 1.4 GB (contains game data; not a baseline for a fresh prefix) |
| Napoleon prefix root | `du -sh` | 0 B (no managed prefixes yet) |
| Repo build cache | `du -sh .build` | 1.1 GB |
| Tests | `grep -c "func test"` per test file | 34 + 5 + 14 + 17 = **70** |
| Source size | `wc -l` over `Sources` | 8,151 Swift lines / 19 files |

### 12.3 What was *not* done

- No Wine source tarball was downloaded.
- No Wine tree was configured, compiled, or installed.
- No archive, manifest, or runtime was created.
- No existing file was modified except the documentation link added to `README.md` and the new
  `Docs/NAPOLEON_RUNTIME.md` itself.
- No commit, no push, no tag.
- VIctory, `target/wine-cx`, `target/wineprefix-play`, D3DMetal, GTA VI in `~/Documents/Data`, the Whisky runtime,
  and the Whisky bottle were not written to.

---

## 13. Assignment coverage

| # | Assignment item | Where |
|---|---|---|
| 1 | Audit existing architecture, identify reusable parts | §1 (inventory, gaps, quantified reuse) |
| 2 | Research upstream Wine ARM64 and x86-64/Rosetta support | §2 (release facts, meaning of ARM64 support, signing, page size, Rosetta sunset) |
| 3 | Reproducible build/distribution | §4 (profiles, recipe-as-data, pinned inputs, clean room, maintenance) |
| 4 | Installation, versioning, validation, updating | §5 (store layout, IDs vs channels, install transaction, L0–L5, update/rollback) |
| 5 | Isolated prefix management | §6 (identity, layout, lifecycle, compatibility matrix, snapshots) |
| 6 | Replaceable graphics backend | §6.7–6.8 (descriptor protocol, candidate stacks, no-copy rule, health checks) |
| 7 | Dependency management and DLL overrides | §7 (dependency taxonomy, PE-import resolver, layered overrides, diagnostics) |
| 8 | Licensing and redistribution | §9 (verified matrix, LGPL obligations, trademarks, GPTK boundary) |
| 9 | Storage on `NapoleonVault` | §8 (measured absence, policy, probe, disk estimate, build gate) |
| 10 | Incremental roadmap with testable milestones | §11 (six phases, exit criteria), §14 (Phase 1 plan) |

**Dependencies and constraints honoured:** no GPTK download or bundle; no modification of VIctory, the GTA VI
installation, the VIctory prefix, or the working Whisky installation; existing Napoleon functionality retained by
design (new backend is additive); no commit or push.

---

---

## 14. Proposed Phase 1 implementation plan

**Goal:** make “Napoleon Runtime” a real, testable *store and contract* without downloading or building a single
byte of Wine. At the end of Phase 1 the app can say, truthfully, “no managed runtime is installed; here is the
store, the volume, and its capability report”, and can validate a runtime tree placed there by hand.

### 14.1 Scope

In scope: models, store root/probes, validator L0–L2 (+ stubs), store actor with locking and atomic publish,
prefix record format (no behaviour switch yet), CLI status/list/validate, Runtime Manager empty/status section,
tests.

Out of scope: any network code, any archive format, any real Wine download/build, any backend launch, any graphics
descriptor, any change to existing backend behaviour, any commit.

### 14.2 Files

New (all under `Sources/NapoleonCore/Runtime/NapoleonRuntime/`):

| File | Content | Est. lines |
|---|---|---|
| `RuntimeProfile.swift` | profile enum + translation + signing | 60 |
| `RuntimeManifest.swift` | manifest, entries, components, path-safety validation | 180 |
| `RuntimeCatalog.swift` | catalog + channel + quarantine | 100 |
| `RuntimeStoreRoot.swift` | resolution + volume probe | 220 |
| `RuntimeValidator.swift` | L0/L1/L2 + L3–L5 behind `RuntimeProbing` | 260 |
| `RuntimeStore.swift` | actor: lock, stage, publish, remove, prune, recovery | 260 |
| `PrefixRecord.swift` | prefix identity + record | 120 |
| Tests `NapoleonRuntimeTests.swift` | ~18 cases (models, probes, validator, store, prefix IDs) | 420 |

Modified (additive): `RuntimeManagerView.swift` (+ runtime-store section), `NapoleonCLI.swift` (+ three
commands), `LaunchHistory.swift` (+ four optional fields, decoding backward-compatible), `README.md` (+ link).

### 14.3 Ordered work packages

| # | Work | Exit check |
|---|---|---|
| 1.0 | Land this document and the README link | Rendered Markdown, no broken links, no source change |
| 1.1 | `RuntimeProfile` + `RuntimeManifest` + path safety | Round-trip test; rejects `..`, absolute entries, escaping symlinks |
| 1.2 | `RuntimeStoreRoot` + volume probe | Probe passes on internal APFS temp dir; reasons for each failure are enumerated values |
| 1.3 | `RuntimeValidator` L0/L1/L2 + synthetic tree fixture | Pass/damaged cases with exact failing path; hash of a 5-file tree verified |
| 1.4 | `RuntimeStore` actor (lock, stage, publish, remove, prune, recovery) | Concurrency test; interrupted-staging recovery test; delete refuses when a prefix references the ID |
| 1.5 | `PrefixRecord` + stable ID + persistence | Collision regression test; backward-compat read of a legacy prefix directory (no record) ⇒ “unmanaged”, not an error |
| 1.6 | CLI `runtime status/list/validate` | Human + `--json` output; exit codes documented |
| 1.7 | Runtime Manager section | Store root, volume capability badges, installed count, empty state; no fake install button |
| 1.8 | Full regression suite | `swift test` green; existing 70 tests unchanged; app builds via `Scripts/build_app.sh` |

### 14.4 Acceptance criteria (Phase 1 is done when all are true)

1. `swift test` passes with the existing 70 tests **unmodified** plus the new suites.
2. `zsh Scripts/build_app.sh` succeeds and the app launches; the Runtime Manager shows the store section and the
   four existing backends behave exactly as before.
3. With an empty store, `napoleon runtime status` reports the resolved root, the volume, the measured free space,
   and “0 installed”, exit code 0.
4. A hand-placed synthetic runtime tree with a valid manifest validates `verified`; altering one byte makes it
   `.damaged` naming that path; deleting one file makes it `.damaged` naming that file.
5. Two concurrent `install` calls for the same ID produce exactly one published runtime and one typed error.
6. A `.partial` staging directory left behind is reclaimed on next open; no published runtime is ever modified.
7. No file under `~/Library/Application Support/com.isaacmarovitz.Whisky`, `VIctory-macOS-…`,
   `~/Documents/Data`, or any existing prefix is created, modified, or deleted (verified by `stat` before/after).
8. `git status` shows only the four §15.44 files plus the new documentation source files; no commit is made.

### 14.5 Ordered risks

| Risk | Mitigation in Phase 1 |
|---|---|
| Volume probe behaves differently on APFS case-insensitive than assumed | Test both a temp dir on internal APFS (case-insensitive default) and a case-sensitive disk image created by the test via `hdiutil` (skipped automatically if `hdiutil` is unavailable) |
| Store root migration breaks an installed runtime | Phase 1 has **no migration**; migration arrives with Phase 2 installation, together with manifest re-verification |
| `RuntimeManagerView` grows another card that competes with existing ones | Section is collapsed by default, only shown when store exists or the user opens it |
| Foundation code accidentally becomes launch-capable | `NapoleonWineBackend` is **not** part of Phase 1; no code path from store to `LaunchService` |

### 14.6 Effort and disk

**Effort:** ~1,600–1,900 new lines including tests, ~7–9 focused work packages. **Disk:** < 10 MB. **Network:**
none. **Protected assets:** none touched. **Runtime downloaded/compiled:** none — by design and by test.

### 14.7 Deferred decisions (explicitly not made here)

- Whether the first shipped runtime is Wine 11.0 (stable) or 11.23 (development, but the ARM64/AVX work).
  Recommended: **11.0 stable for the first shipped runtime**, 11.23 available only on a `development` channel.
- Whether manifest signatures use Ed25519 via CryptoKit or a detached CMS signature from `codesign`.
  Recommended: **Ed25519 detached signature over `manifest.json`**, verified with CryptoKit; `codesign` remains
  the OS-level gate for the binaries themselves.
- Whether the store root defaults to Application Support or asks on first run. Recommended: **default, with an
  explicit “Move to external volume” action**, because a first-run question for a feature that ships empty is noise.


### 14.8 Start gate

No work package starts until this document is reviewed and the disk-space estimate in §8.4 is accepted. Phase 1
itself performs **no download and no build**, so it is safe to start on the internal disk. The build decision is
Phase 5 and remains blocked until an external APFS volume with at least **20 GB free** is available (or the
`NapoleonVault` volume appears and passes the §8.3 probe).

---

## 15.46 Phase 1 implementation — runtime store contract (2026-12-05)

**Status:** implemented, built and tested. No managed Wine source or binary was downloaded, compiled or installed,
and no managed runtime was executed. The accidental real VIctory verification did execute VIctory's existing Wine;
no existing prefix, VIctory tree, Whisky installation or D3DMetal component was intentionally touched; nothing was
committed or pushed. The same runs rewrote VIctory's prefix registries — see §15.46.6, which qualifies acceptance
criterion 7.

**Base:** `main` at `6577efd Harden startup and launch tracking`, with the four §15.44 files still uncommitted.
**Scope:** only the Phase 1 store contract in §14.4. No backend launch path was added, no existing backend was
changed to use the store, and no graphics/dependency/download work was started.

### 15.46.1 What changed

All new runtime code is UI-free and lives in `Sources/NapoleonCore/Runtime/NapoleonRuntime/`:

| File | Lines | Contract |
|---|---:|---|
| `RuntimeProfile.swift` | 110 | CPU translation (`rosetta2` / `native` / `unavailable`), signing class, profile model, `referenceX86_64`, runtime-ID safety, typed manifest errors, one timestamp formatter. |
| `RuntimeIdentity.swift` | 97 | Canonical `wine-<version>-<PROFILE>-napoleon.<revision>.<hash8>` parse/compose; `stable`, `development`, `experimentalArm64` are channel *pointers*, never IDs or directory names. |
| `RuntimeManifest.swift` | 349 | Schema-1 manifest at `.napoleon/runtime.json`; entries for files, directories and symlinks (path, size, SHA-256, mode, link target); deterministic encoding; path/target safety; tree import; atomic write/read. |
| `RuntimeCatalog.swift` | 212 | `catalog.json` cache of disk state, entry state (`ready` / `damaged` / `unvalidated`), channel pointers, upsert/remove/pointing, stable encoding. |
| `RuntimeStoreRoot.swift` | 377 | Root resolution (`--root` → preference → `NAPOLEON_RUNTIME_ROOT` → Application Support), volume probe with explicit reasons/notices, free-space measurement, 5 GiB floor. |
| `RuntimeValidator.swift` | 349 | L0 structure, L1 manifest, L2 SHA-256; `.verified` / `.damaged` / `.unknown`; bounded findings naming the exact path; read-only. L3–L5 deliberately absent. |
| `RuntimeStore.swift` | 710 | Actor with `flock`-backed store lock, layout creation, staging, L2-gated atomic publish, validation, remove-in-use refusal, two-phase trash delete, reclaim, catalog repair. |
| `PrefixRecord.swift` | 164 | Prefix identity `sha256(titleKey + "\n" + backendID)` first 16 hex, `napoleon-prefix.json`, plain-text `runtime-link`, runtime/version/profile binding, state. |
| `PrefixInventory.swift` | 98 | Read-only inventory: managed records, orphaned-runtime detection, damaged prefix detection, unmanaged legacy directories reported as `unmanaged`, never modified. |
| `RuntimeCommand.swift` | 370 | `runtime status`, `list`, `validate`, plus `open`, `reclaim`, `--root`, `--json`, `--level L0/L1/L2`, help; human and JSON output; documented exit codes. |

Modified:

| File | Change |
|---|---|
| `Sources/NapoleonCLI/NapoleonCLI.swift` | Dispatches `runtime …` before diagnostics; prints the command output and exits with its typed exit code. |
| `Sources/Napoleon/UI/RuntimeManagerView.swift` | Collapsible **Napoleon Runtime** section after the prefix section: store root/source, volume, free space, installed count, empty-state copy, status badge, Validate / Reclaim / Refresh. No install button. |
| `README.md` | Runtime design link, Phase 1 status, test counts and architecture entry. |
| `Tests/NapoleonTests/NapoleonRuntimeTests.swift` | New 49-test suite (788 lines) using temporary directories only. |

Not modified: `LaunchHistory.swift` (Phase 1 needs no launch-record fields), every existing prefix, and
`Docs/NAPOLEON_RUNTIME.md` §14. The §15.44 changes in `WineBackend.swift` and `RuntimeManager.swift` were not
touched; the two user-facing §15.44 files, `README.md` and `RuntimeManagerView.swift`, were necessarily extended
for the Phase 1 documentation and section.

### 15.46.2 Contract as implemented

**Store layout.** `<root>/NapoleonRuntime/` contains `catalog.json`, `lock`, `runtimes/<id>/`, `staging/`,
`trash/`, `receipts/` and `prefixes/`. A published runtime is never edited in place.

**Root resolution.** First match wins: explicit `--root`, `napoleon.runtimeStoreRoot` preference, the
`NAPOLEON_RUNTIME_ROOT` environment variable, then `~/Library/Application Support/Napoleon/Runtime`. The resolved
location records which source won, so status can explain itself. A relative path or `~/…` is expanded against the
supplied home, not the process home.

**Volume probe.** `RuntimeVolumeReport` never reduces to a bare Bool. It records the resolved root and store path,
store existence, volume name/UUID/filesystem, network-mount and read-only flags, measured free/total capacity,
write-probe result, probe latency and `availability` (`available` / `unusable` / `missing`). Reasons are enumerated
(`volume-missing`, `network-mount`, `read-only`, `not-writable`, `insufficient-space`) and human notices are separate.
`minimumFreeBytes` is 5 GiB; the probe reports, it does not create the store.

**Identity.** `wine-11.0-REFERENCE-napoleon.1.deadbeef`. IDs reject slashes, `..`, leading dots, non-ASCII and
overlong names before any filesystem call. Channels are pointers in the catalog; re-pointing a channel cannot move
a directory out from under a prefix. Versions may contain a hyphen (`11.0-rc2`); profiles are hyphen-free and may be
lowercase (`x86_64`, the design example) or uppercase, with the caller's spelling preserved, and parsing round-trips
the canonical shape.

**Manifest.** Schema 1, encoded deterministically at `.napoleon/runtime.json`, never listing itself. Paths must be
safe relative paths; duplicates are rejected; entries record kind, size, SHA-256, executable bit and symlink target.
Absolute symlink targets are accepted only under `/usr/lib/`, `/usr/share/` or `/System/Library/`; relative targets
may not climb above the runtime root when resolved from the entry's own directory. Tree import skips `.DS_Store`.

**Validation.**

| Level | Checks | Failure examples |
|---|---|---|
| L0 structure | runtime ID, directory exists, is a directory, readable, manifest present | `missing-runtime`, `missing-manifest` |
| L1 manifest | schema, identity match, safe paths/targets, entry kind, size, executable mode, unexpected files (`.napoleon` and `.DS_Store` excluded) | `size-mismatch`, `missing-file`, `unexpected-file`, `identity-mismatch` |
| L2 content | SHA-256 of every recorded file, bounded streaming hash | `hash-mismatch` naming the exact path |

L3 (execute a probe), L4 (launch a title) and L5 (full gaming session) are not implemented, as required. A missing
manifest yields `.unknown`, never a false `.verified`. Findings are capped at 100 and the report records levels
run, entries checked and bytes hashed.

**Publishing.** `publish(stagedRoot:runtimeID:channel:)` requires the staged tree inside `staging/`, loads and
checks the manifest identity, validates through L2, then takes `flock(LOCK_EX)` on `<store>/lock`, re-checks that
the destination does not exist, and performs one `moveItem` rename. There is no window in which a partial tree is
visible under `runtimes/`. `install(from:)` copies an external tree into `staging/<id>.<uuid>.partial` first and
delegates. A failed publish leaves only staging for reclaim; it never leaves a half-published runtime.

**Remove and reclaim.** `remove` refuses immediately with `runtime-in-use` when any prefix pins the ID; otherwise it
moves the tree into `trash/` before deleting. `reclaim` removes `.partial` staging older than one hour, completes
interrupted trash moves, drops stale receipts and reports reclaimed names, retained names and bytes. Reclaim never
walks or rewrites a published runtime.

**Catalog.** The catalog is a cache, not the source of truth. A missing catalog is the empty state; a corrupt
catalog is rebuilt from `runtimes/` and repersisted; a runtime directory without a readable manifest is retained as
`unvalidated` so status does not lie about occupied disk. During implementation the rebuild path was found to call
`catalog()` recursively on a corrupt file (stack exhaustion); it now decodes without rebuilding and only the outer
error path repairs.

**Prefix records.** A prefix ID is the first 16 lowercase hex characters of SHA-256 over `titleKey + "\n" +
backendID`. The record stores schema, IDs, runtime identity/version/profile, timestamps, state, DLL overrides,
graphics ID and optional snapshots. `runtime-link` is a plain text file, so a runtime can be identified without
parsing JSON. `PrefixInventory` is read-only: it reports managed, orphaned-runtime, damaged and unmanaged legacy
directories without touching them. No launch path consumes the record yet.

**CLI.** `napoleon runtime status|list|validate` are the required commands; `open`, `reclaim`, `--root`, `--json`,
`--level` and help are additive. Exit codes: `0` success, `1` validation found damage, `2` insufficient free space,
`3` volume unavailable, `64` usage error. `status` does not create the store; on an empty root it prints the resolved
root and source, store path and “not created yet”, volume description, measured free space, `Installed: 0` and
`available`, then exits 0.

**UI.** Runtime Manager shows a collapsed **Napoleon Runtime** section with a status badge, store root/source,
store path, volume, free space and installed count. Empty state says no managed runtime is installed and that the
store is created on first publish. Validate, Reclaim and Refresh are wired; there is deliberately no install button
because Phase 1 has no downloader.

### 15.46.3 Tests and evidence

**Safe suite command.** This Swift toolchain's `swift test --skip …` did **not** exclude the named tests (see
§15.46.6), so the safe suite is built by explicit positive filtering:

```sh
SAFE=$(grep -hE '^[[:space:]]*func test[A-Za-z0-9_]+' Tests/NapoleonTests/*.swift \
  | sed -E 's/.*func (test[A-Za-z0-9_]+).*/\1/' | grep -v '^testReal' | paste -sd'|' -)
swift test --filter "$SAFE"
```

This selects 115 tests and runs none of the four real-machine tests (`testRealWhiskyRuntimeDetection`,
`testRealWhiskyPrefixAndEchoLaunch`, `testRealVictoryRuntimeDetection`,
`testRealVictoryDryValidationOfGDKExecutable`). Final result: **115/115 passed, 0 failures, 0 unexpected**,
no `testReal*` case in the log. The complete suite is 119 tests (70 existing + 49 new).

**New suite (49 tests).**

| Suite | Tests | Covers |
|---|---:|---|
| `RuntimeIdentityTests` | 7 | canonical ID round-trip, malformed IDs, channels are not IDs, hyphenated versions, recipe hashing, prefix ID stability/backend scoping |
| `RuntimeManifestTests` | 5 | unsafe/absolute/duplicate paths, symlink target escape prevention, on-disk round-trip, directory/symlink kinds, deterministic encoding |
| `RuntimeValidatorTests` | 9 | valid L2, one-byte change naming the path, deleted file naming the file, size mismatch at L1, unexpected files vs `.DS_Store`, missing manifest → unknown, identity mismatch, level limits, read-only proof |
| `RuntimeVolumeProbeTests` | 7 | missing volume, real APFS temp volume, network mount, insufficient space, unwritable store, resolution precedence, home expansion |
| `RuntimeStoreTests` | 12 | honest empty status, layout creation, concurrent same-ID `install` (one winner, one `already-installed`), copy semantics, aged `.partial` reclaimed on next open, fresh staging retention, catalog persistence, damage recording, remove refusal, channels, corrupt-catalog rebuild, catalog round-trip |
| `PrefixRecordTests` | 4 | record/link round-trip, orphan/unmanaged inventory, missing `drive_c` damage, stable encoding |
| `RuntimeCommandTests` | 5 | parse forms, empty-store status, list/validate empty, damaged validate exit 1 and path, unknown subcommand exit 64 |

All new fixtures are synthetic trees under `NSTemporaryDirectory()` and all stores are temporary. None of the 49
Phase 1 tests points at VIctory, Whisky, `~/Documents/Data`, a real Wine tree or an existing prefix. The four
pre-existing `testReal*` tests are excluded from every command in this section.

**Acceptance table (§14.4):**

| # | Criterion | Result |
|---|---|---|
| 1 | existing 70 tests unmodified + new suites pass | ✅ existing 70 files unchanged; 49 new tests; safe 115/115 |
| 2 | `build_app.sh` succeeds, app launches, Runtime Manager shows the store section, four backends unchanged | ✅ release arm64 app built and launched (process alive after 4 s); section compiles into the view; existing backend suites pass. Visual inspection of the section was not automated. |
| 3 | empty store status: root, volume, free space, 0 installed, exit 0 | ✅ temp root: `/tmp/napoleon-runtime-cli…`, `Macintosh HD · APFS (Encrypted) · local`, `11.19 GB free of 494.38 GB`, `Installed: 0`, exit 0; root left empty |
| 4 | valid tree verified; one byte altered/damaged naming path; deleted file/damaged naming file | ✅ three dedicated tests |
| 5 | two concurrent installs: one published, one typed error | ✅ `RuntimeStoreTests.testConcurrentInstallOfSameIDHasOneWinner` |
| 6 | leftover `.partial` reclaimed on open; published runtime never modified | ✅ aged staging reclaimed by the next `open()`; published tree re-validates identically and its mtime is unchanged; fresh staging retained |
| 7 | no file under Whisky, `VIctory-macOS-…`, `~/Documents/Data`, existing prefixes created/modified/deleted | ⚠️ **qualified** — the final safe suite left the measured registries/directories byte-identical, but an earlier verification run executed real VIctory tests and rewrote its registries; see §15.46.6 |
| 8 | `git status` only §15.44 files plus new docs/source; no commit | ✅ five modified tracked files (the four §15.44 files, with README/UI extended here, plus `NapoleonCLI.swift`), new `Docs/`, `NapoleonRuntime/`, two test files; no commit |

**Build verification.** `swift build --build-tests` clean; `zsh Scripts/build_app.sh` completed (release arm64,
ad-hoc signed) and produced `build/Napoleon.app`; `open build/Napoleon.app` launched the process, which was still
alive after four seconds and then quit normally through `osascript`.

### 15.46.4 Storage

Measured after the final build: **~10.0 GiB free** of 494.38 GB on `/` (`df -k`: 10,528,600 KiB available at the
last check; it moves with build and log activity), comfortably above the 5 GiB floor. The debug test build is
~1.1 GB; the assembled app is ~3.6 MB; the new source and tests are
about 3,400 lines. No managed runtime exists: the default `~/Library/Application Support/Napoleon/Runtime` was not
created, and the CLI empty-store probe left its temporary root empty. Phase 1 adds well under the 10 MB budget.

### 15.46.5 Deliberate omissions

- No network, archive, downloader, Wine build, Rosetta installation, graphics translation, DLL override application,
  dependency installer or ARM64 Wine path.
- No launch-path integration: `RuntimeStore` is not reachable from `LaunchService`, and the prefix record is not
  read by any backend. Existing launches are untouched.
- No L3–L5 validation, manifest signature verification, store migration, volume relocation, install UI, or automatic
  background validation.
- No launch-history fields: Phase 1 creates no launches, so adding them would be speculative.

### 15.46.6 Verification incident and correction

The first verification attempts used `swift test --skip` with the real test names. On this Swift toolchain the
flag did not exclude them: `testRealVictoryRuntimeDetection` and `testRealVictoryDryValidationOfGDKExecutable`
both executed (and passed) during those runs, along with the Whisky real-prefix test. The VIctory tests invoked the
real VIctory runtime, which rewrote its own registries under
`~/Documents/VIctory-macOS-halfwave50-main-mac/target/wineprefix-play/` (`system.reg`, `user.reg`, `userdef.reg`).
`~/Documents/VIctory-macOS-main/target/wineprefix-play` is a symlink to that directory. No source file, game file,
D3DMetal file, Whisky installation or `~/Documents/Data` file was observed changed; the measured changed files are
VIctory runtime state, and they were left exactly as the real runtime wrote them rather than being restored or
touched again.

This violates the instruction not to run the real VIctory dry-validation test and not to initialize its prefix.
It is recorded here rather than hidden. The correction was to stop using `--skip`: the final suite uses the explicit
positive filter in §15.46.3. The safe runs that were snapshotted left the three registries plus the Whisky, Data
and prefix directories byte-identical, and the final 115-test run's log contains no `testReal*` case. Future runs
must use the filter, never bare `swift test`.

### 15.46.7 Remaining work

Phase 1 ends at the store contract. Before any runtime can be installed or launched:

1. **Phase 2** — a real recipe/build pipeline for x86-64 Wine under Rosetta, external-volume storage, and a
   downloader with checksum/signature verification. Still no D3DMetal redistribution.
2. **Validation L3–L5** — executable probes, a controlled launch, and a bounded game session, with the same
   truthful verdicts and no execution during `validate`.
3. **Prefix behaviour switch** — teach the Wine backend to resolve a prefix's `runtime-link`, create managed
   prefixes only when asked, and leave unmanaged legacy prefixes read-only.
4. **Install/remove UI** — an install action only after the downloader exists; a delete flow that shows pinning
   prefixes and requires confirmation.
5. **Manifest signatures** — choose Ed25519 over `runtime.json` (deferred in §14.7) before accepting downloaded
   runtimes.
6. **Store migration/relocation** — move an installed store to another APFS volume and re-verify every manifest;
   Phase 1 deliberately has no migration.
7. **Incident follow-up** — the VIctory prefix registries were rewritten by VIctory itself during the forbidden runs.
   They were not restored. Anyone relying on that prefix should treat its runtime state as freshly initialized.

No commit or push was made.

## 15.47 — Napoleon Runtime: External Build Preparation & Safety Audit

### 15.47.1 Scope, constraints and safety gates

This section answers the question Phase 1 left open: can the store contract survive an independently built Wine
distribution, and what must be true before the first build is allowed? It is an audit and preparation record, not
a build record. Wine was not downloaded, compiled, installed or executed in this mission. No existing VIctory,
Whisky, GPTK, D3DMetal, prefix or game data was initialized, migrated, updated, moved or deleted.
The specific gates were:

1. Audit identity, manifest determinism, SHA-256, path/symlink safety, atomic publish, locking, concurrency,
   interrupted installs, two-phase deletion, catalog recovery, prefix records/runtime-link, store-root selection,
   volume detection and CLI exit/JSON behaviour.
2. Fix only defects demonstrated by a failing or missing regression test; preserve working structure.
3. Make safe testing permanent: an explicit positive allowlist, printed selected names, an abort when discovery
   and allowlist differ, no `--skip`, and no `testReal*` execution.
4. Inspect `/Volumes/NapoleonVault` read-only. If it is absent, do not mount an uncertain disk and do not
   substitute the internal `/Volumes` directory.
5. Produce a reproducible x86-64 Wine-on-Apple-Silicon recipe, a dependency/licence matrix, storage estimates and
   an ordered Phase 2 sequence.

The safety result is deliberately conservative. A missing external volume is a failure, not an invitation to
create a folder that looks like a mount point. An unreadable prefix record is an unknown pin, not evidence that a
runtime is unused. A symlinked runtime root is not an installed runtime. The regression suite below exercises each
of those distinctions.

### 15.47.2 Audit method and evidence

The static audit read every Phase 1 runtime source under `Sources/NapoleonCore/Runtime/NapoleonRuntime/`, the
matching runtime tests, `NapoleonCLI` dispatch, Runtime Manager, `Docs/NAPOLEON_RUNTIME.md` and the README test
instructions. Dynamic checks used only temporary fixtures and the existing safe test target. Host inspection used
`uname`, `sw_vers`, `sysctl`, `xcode-select`, `xcrun`, `arch`, `diskutil`, `df`, `mount`, `stat`, `ls`, `file`,
`codesign` and read-only `du`; no disk was mounted, erased, partitioned or repaired.

The safe runner is now `Scripts/run_safe_tests.sh`, backed by the exact allowlist in `Scripts/safe-tests.txt`.
It checks that each entry is a legal XCTest specifier, rejects any entry containing `testReal`, runs
`swift test list` for discovery (which builds and lists but does not execute tests), compares the discovered safe
set exactly with the allowlist, prints every selected name, and then runs one anchored `swift test --filter`. A
new safe test therefore stops the runner until a reviewer adds it deliberately. The runner also aborts if a
`Test Case .*testReal` line appears in its own log. There is no negative filter and no `--skip`.

The final evidence in this section is: 133 discovered test methods, 129 safe methods, four `testReal*` methods,
129 allowlisted and 129 executed, 0 failures, 0 unexpected, and no `testReal*` line in the final log. The build
also succeeds with no warnings. The app bundle was rebuilt only after a free-space check.

### 15.47.3 Demonstrated defects and corrections

The table records only defects that were reproduced or made explicitly testable. The regression column names the
test that would fail if the correction regressed.

| ID | Severity | Demonstrated defect | Correction | Regression |
|---|---|---|---|---|
| A1 | High | Missing `/Volumes/<name>` fell back to `/Volumes` on the boot volume, so an absent external disk looked available and `open` could create a normal folder at the mount point. | A root directly below `/Volumes` is probed at its own mount point first; if absent, the report is `.missing` with `volume-missing`, and `open` exits 3 before creating anything. | `RuntimeVolumeProbeTests/testProbeDoesNotFallBackToInternalVolumesFolder` |
| A2 | High | `PrefixInventory.inventory` swallowed `contentsOfDirectory` errors and returned an empty list, so deletion could treat an unreadable prefix directory as “no pins”. | Inventory is throwing; deletion maps the error to `io-failure` and refuses. A missing prefix root is still the legitimate empty case. | `RuntimeStoreTests/testRemoveFailsClosedWhenPrefixInventoryIsUnreadable` |
| A3 | High | A directory containing an unreadable `napoleon-prefix.json` was classified as unmanaged, so its unknown runtime pin was ignored during deletion. | `Item.recordUnreadable` distinguishes “no record” from “record exists but cannot be decoded”; `prefixes(pinning:)` throws `unreadableRecord` and deletion refuses. | `RuntimeStoreTests/testRemoveFailsClosedWhenAPrefixRecordIsUnreadable` |
| A4 | High | `RuntimeValidator` used `fileExists`, which follows symlinks; `validateAll` could hash a tree outside the store through a symlinked `runtimes/<id>`. | L0 checks `attributesOfItem` and reports `unsafe-runtime-root` before reading the manifest or hashing anything. | `RuntimeStoreTests/testValidateRejectsTraversalAndSymlinkedRuntime` |
| A5 | High | `publish` called `open()`, whose reclaim pass could delete the very staging tree being published once a slow build crossed the one-hour grace period. | `publish` calls `open(preservingStaging:)` with its own staging basename; `reclaimLocked` exempts exactly that name. Other aged staging is still reclaimed. | `RuntimeStoreTests/testPublishPreservesItsOwnAgedStaging` |
| A6 | Medium | `publish` could be handed a staging root that was a symlink or resolved outside `staging/`, then move an attacker-selected tree into `runtimes/`. | The staged root must be a real directory, a direct child of `staging/` after resolving symlinks, and not the staging directory itself; symlinked roots fail with `unsafe-path`. | `RuntimeStoreTests/testPublishRejectsSymlinkedStagingRoot` |
| A7 | Medium | `RuntimeManifest.importTree` accepted any non-directory entry as a file, including FIFOs and devices, and returned a manifest for an incompletely enumerated tree when enumeration failed. | Import accepts only regular files, directories and symlinks; other types throw `invalidEntry`; enumeration errors become `unreadable` and no partial manifest is returned. | `testManifestImportRejectsNonRegularFiles`, `testManifestImportFailsOnUnreadableSubdirectory` |
| A8 | Medium | L1 accepted a FIFO recorded as `file`; L2 appended `.content` after earlier findings; an enumeration error in the unexpected-path scan silently reported no unexpected paths. | `.file` requires `typeRegular`; L2 is appended only when findings are empty; the scanner returns an error and the validator emits `unreadable-tree`. | `testNonRegularFileRecordedAsAFileIsRejectedAtL1`; size-change test asserts `levelsRun == [.structure, .manifest]` |
| A9 | Medium | `RuntimeStore.validate` composed a path from a caller-supplied ID before proving the ID was a legal runtime name; the public identity error was not mapped to the documented store error. | The store validates first and throws `RuntimeStoreError.invalidRuntimeID`; traversal never reaches `runtimeURL`. | `testValidateRejectsTraversalAndSymlinkedRuntime` |
| A10 | Medium | Catalog decoding accepted an unknown schema, duplicate runtime IDs, unknown channel names and channels pointing at absent runtimes. | `RuntimeCatalog.validateStructure()` checks schema 1, legal unique IDs, the three known channel keys and existing targets; decode maps failure to `catalog-corrupt`, and recovery rebuilds from disk. | `testCatalogDecodeRejectsUnsupportedOrDanglingStructure` |
| A11 | Low | The CLI parser accepted a missing option value, an unknown option, an invalid validation level, and trailing positionals on commands that take none. | Parser records `parseError`; the runner returns 64 and prints the usage error. A positional target is accepted only by `validate`. | `RuntimeCommandTests/testParseRejectsUnknownOptionsInvalidLevelsAndExtraArguments` |
| A12 | Low | Reclaim counted bytes for items whose deletion failed; a receipt match used a broad suffix check. | Only successful deletions add to `bytesRemoved`; receipts are matched by the `.json` suffix. | Existing reclaim tests plus code review |
| A13 | Medium | `open` mapped every failure to exit 3 (“volume unavailable”), including a permission or store-layout failure. | `open` maps `volumeUnavailable` to 3, `insufficientSpace` to 2, and every other store error to 1. | `testOpenDistinguishesLayoutFailureFromMissingVolume` |
| A14 | Medium | `validate --json` emitted plain text on failure and on an empty store even though the mode promises machine-readable output. | Validation errors in JSON mode emit `{"error": ..., "code": "validation-failed"}` with exit 1; an empty set emits `{"reports": []}` with exit 0; text mode is unchanged. | `testValidateJSONErrorIsStillJSON`, `testListAndValidateOnEmptyStore` |

The corrections are small and local: one volume-detection guard, one thrown inventory error, one record flag, one
validator type check, one staging exemption, one parser branch, one CLI error mapping, one JSON error branch and
structural catalog validation. No store layout, runtime ID grammar, manifest schema or launch path was redesigned.

### 15.47.4 Residual limits that were not “fixed away”

These are real limits of Phase 1, not hidden assumptions. They are listed so a successful build is not mistaken for
a complete trust boundary.

1. **L3–L5 do not exist.** Validation stops after L0 structure, L1 manifest and L2 SHA-256. It never executes a
   Wine binary, never proves Rosetta can translate it, and never launches a prefix. A hash match proves file
   identity, not publisher identity.
2. **No signature verification.** Manifests are hashed but not signed; an Ed25519 or equivalent detached signature
   over `runtime.json` is still future work. Until then, only a store root the user already trusts is meaningful.
3. **No fsync barrier.** Publish uses a same-volume atomic rename, so readers never see half a tree, but a power
   loss can still lose the renamed directory, the receipt or the catalog update. Recovery rebuilds a missing or
   damaged catalog from directories and manifests; it cannot recreate a lost payload.
4. **The lock is advisory and process-local.** `flock` excludes cooperating Napoleon processes, not Finder, a
   terminal, a backup tool or another user. Manual changes inside the store are outside the concurrency model.
5. **Symlink checks are not a TOCTOU sandbox.** L0 and import reject escapes at check time, but a hostile process
   with write access to the store can replace a path between check and use. The store must live on a volume and in
   a directory owned by the user, with no untrusted writer.
6. **Legacy unmanaged prefixes are invisible to pin discovery.** A prefix without `napoleon-prefix.json` is
   deliberately reported as unmanaged, not corrupt, and is never rewritten. It also cannot pin a runtime during
   delete. The delete UI must warn that unmanaged or externally created prefixes are outside this inventory.
7. **An unreadable record is a hard stop with no repair command.** This is the safe default, but the operator must
   inspect or restore the record before any runtime deletion can proceed. There is no automatic “fix the JSON”
   action, because guessing a pin would defeat the guard.
8. **A record’s `prefixID` is not cross-checked against its directory name.** `PrefixRecord.load` validates the
   schema and required fields; inventory trusts the record’s runtime pin even if its cosmetic ID differs from the
   folder. Deletion safety depends on the pin, which is still read, so this is a reporting risk rather than a
   deletion bypass. It should be tightened when prefix creation is wired to the UI.
9. **`status` is diagnostic but not exit-zero when the volume is gone.** It still prints machine-readable JSON, but
   returns 3 for a missing or unusable volume, matching `open`; an available empty store returns 0. This is
   intentional: a read-only diagnostic reports the problem without pretending it repaired it, while scripts can
   distinguish “empty and usable” from “no volume.”
10. **The external-volume path is tested only as a path.** No external disk was attached, so APFS behaviour,
    `statfs` capacity, mount flags, sleep/eject handling and real write latency remain unverified on that volume.

### 15.47.5 Test evidence and permanent safe runner

The final run used exactly this command, with no negative skip filter:

```sh
Scripts/run_safe_tests.sh > /tmp/napoleon-safe-final5.log 2>&1
echo $?                    # 0
grep "Test Case .*testReal" /tmp/napoleon-safe-final5.log   # no output
```

The runner reported `Discovered safe tests: 129`, `Excluded testReal*: 4`, `Selected (allowlist): 129`, then
`Executed 129 tests, with 0 failures (0 unexpected)`. `swift build` completed with no warning and no error. The
app was rebuilt only after the free-space check; it remains a thin arm64 bundle, ad-hoc signed, identifier
`com.sanketh.napoleon`.

The fourteen new regression tests are:

| Test | What it protects |
|---|---|
| `testManifestImportRejectsNonRegularFiles` | FIFOs and other special files cannot enter a manifest. |
| `testManifestImportFailsOnUnreadableSubdirectory` | A partial traversal cannot become a valid manifest (skipped when run as root, where permissions do not deny). |
| `testNonRegularFileRecordedAsAFileIsRejectedAtL1` | A tampered manifest cannot call a FIFO a regular file. |
| `testValidateRejectsTraversalAndSymlinkedRuntime` | Traversal is refused by the store and a symlinked runtime root is refused by the validator. |
| `testPublishPreservesItsOwnAgedStaging` | A slow publish cannot have its own staging reclaimed by its `open` call. |
| `testPublishRejectsSymlinkedStagingRoot` | Publish cannot move a tree through a symlinked staging root. |
| `testRemoveDiscoversPrefixPinsWithoutCallerHelp` | Deletion reads records itself rather than trusting a caller’s pin list. |
| `testRemoveFailsClosedWhenPrefixInventoryIsUnreadable` | An unreadable prefix directory blocks deletion. |
| `testRemoveFailsClosedWhenAPrefixRecordIsUnreadable` | An undecodable record blocks deletion instead of looking unmanaged. |
| `testCatalogDecodeRejectsUnsupportedOrDanglingStructure` | Unknown schema, duplicate IDs and dangling channels are rejected. |
| `testParseRejectsUnknownOptionsInvalidLevelsAndExtraArguments` | CLI misuse returns 64 and never falls through to an action. |
| `testOpenDistinguishesLayoutFailureFromMissingVolume` | A layout/permission failure in `open` exits 1, not the volume-unavailable code 3. |
| `testValidateJSONErrorIsStillJSON` | A failed `validate --json` still emits a JSON object with an exit-1 code. |
| `testProbeDoesNotFallBackToInternalVolumesFolder` | A missing `/Volumes/<name>` is missing, not the boot volume. |

**CLI exit contract.** The runner uses the same codes in text and JSON modes: `0` for success, a clean validation
or an available empty store; `1` for validation findings and ordinary operation/layout failures; `2` for a usable
volume below the free-space floor; `3` for a missing or unusable volume; `64` for parse errors and unknown
commands. For example, `status --json` on the absent vault prints `available: missing` and still exits 3, while a
usable empty store exits 0. JSON is pretty-printed with sorted keys; an unavailable capacity is `-1`, not a fake
zero, and failure text is not mixed into the JSON body. `open` maps only `volumeUnavailable` to 3, `insufficientSpace`
to 2, and every other store failure to 1, so a layout or permission error is not mislabelled as a missing disk. A
failed `validate --json` emits `{ "error": ..., "code": "validation-failed" }`, and an empty set emits
`{ "reports": [] }`; neither mixes prose into the JSON stream.

Existing tests were tightened where the contract changed: the size-change test now asserts that L2 never runs after
an L1 failure, and the prefix inventory/deletion tests use the throwing API. The allowlist contains all 129 safe
specifiers and none of the four `testReal*` methods:

- `testRealWhiskyRuntimeDetection`
- `testRealWhiskyPrefixAndEchoLaunch`
- `testRealVictoryRuntimeDetection`
- `testRealVictoryDryValidationOfGDKExecutable`

A future test is not safe merely because it is new. The runner will abort until its exact specifier is reviewed and
added to `Scripts/safe-tests.txt`. A future `testReal*` method will never be added by this process; it requires a
separate, explicit human decision outside the normal suite.

### 15.47.6 Host, external volume and storage findings

The host inspection was read-only. Values are from the mission host:

| Fact | Value | Consequence |
|---|---|---|
| Hardware / OS | Apple M1 Pro, 8 cores; macOS 26.6.2 (build `25G83`) | x86-64 Wine under Rosetta is the only currently viable first profile. |
| Toolchain | Xcode 27.2, SDK 27.2, Swift 6.4.2 | Build tools are present; no Windows cross-toolchain or Wine source was present. |
| Rosetta | `arch -x86_64 /usr/bin/true` printed `x86_64-exec-ok` | Rosetta translation works for a trivial x86-64 executable. |
| Homebrew | only ARM `/opt/homebrew/bin/brew` (7.0.18); no `/usr/local/bin/brew` | An x86-64 Homebrew tree and dependencies must be installed on the external build volume before building. |
| Internal disk | APFS, root volume sealed/read-only, data volume writable; about 10.0 GiB available (`10,512,112 KiB`) | Enough to finish a small app build, not enough for a Wine toolchain and build without violating the 5 GiB reserve. |
| External disks | `diskutil list external` returned no disks | No external APFS volume is available; no capacity or writability claim can be made. |
| `/Volumes/NapoleonVault` | absent; `/Volumes` contains only `Macintosh HD -> /` | The configured external store root cannot be opened, and was not created. |
| `/Volumes` writability | `test -w /Volumes` returned false | A normal user cannot manufacture a mount point there; falling back would have been both wrong and likely denied. |

The CLI demonstrated the corrected failure mode without touching a disk:

```text
$ swift run NapoleonCLI runtime status --root /Volumes/NapoleonVault --json
"available": "missing"
"reasons": ["volume-missing"]
"rootSource": "explicit"
"storeExists": false
"freeBytes": -1
exit 3

$ swift run NapoleonCLI runtime open --root /Volumes/NapoleonVault
Could not open the runtime store: The runtime store at /Volumes/NapoleonVault is not usable (volume-missing).
exit 3
$ test -e /Volumes/NapoleonVault       # not created
```

This is the exact distinction the audit wanted: `status` still returns structured JSON so the caller can see
`available: missing`, but both it and `open` return 3, and neither creates anything. A usable empty store returns 0;
a usable volume below the free-space floor returns 2.

**External-volume acceptance gate (not performed in this mission).** The next person must not run `diskutil mount`
against an unidentified device. The safe order is:

1. Physically connect the drive and wait for it to settle. Do not auto-mount, erase, partition or repair.
2. Run `diskutil list external` and record the device identifier, size, interface and any existing volumes.
3. Confirm with the user that the identified device and volume are the intended NapoleonVault disk. If identity is
   ambiguous, stop.
4. Mount the existing volume through Finder, or after explicit confirmation with `diskutil mount <volume-identifier>`.
   Never use `diskutil eraseDisk` or `diskutil partitionDisk` on an unidentified disk.
5. Run `diskutil info <volume>` and `mount`; require APFS, local, writable, not read-only, and the expected mount
   point. Record the volume UUID and free space.
6. Run a disposable write/read/delete test in a newly created directory only after confirming the volume. Creating
   one test directory is a modification and needs the user’s approval; this mission did not do it.
7. Point the store at `/Volumes/NapoleonVault`, run `runtime status --json`, then `runtime open`, and re-check that
   the selected root is external, writable, local and has at least the required free space.

**Storage estimates.** These are planning estimates, not measurements of a Wine build on this host. They deliberately
overlap so the peak is visible.

| Item | Estimate | Basis |
|---|---|---|
| Wine source archive | 45 MiB (44.8 MiB measured in the release index) | `wine-11.23.tar.xz` plus small signature/checksum files. |
| Extracted source | 0.3–0.5 GiB | Source tree, generated files and autotools output. |
| x86-64 Homebrew dependencies | 2–4 GiB | bison, pkg-config, mingw-w64, GnuTLS, MoltenVK, SDL2, GStreamer, FFmpeg and build dependencies; caches can double this. |
| Out-of-tree build | 8–15 GiB | Objects, generated PE/Mach-O files and debug information; 12 GiB is a practical working reserve. |
| Install/staging tree | 1.5–2.5 GiB | Unstripped runtime with libraries and share files. |
| Compressed runtime archive | 0.7–1.2 GiB | Highly variable; depends on stripping and compression. |
| Wine Mono + Gecko | ~80 MiB compressed; 0.5–1 GiB installed per prefix | Mono x86 MSI ~40.8 MiB, Gecko x86_64 archive ~40.0 MiB, plus extraction. |
| Managed prefix | 1–2 GiB each, before a game | The existing VIctory prefix measured about 1.4 GiB read-only; a fresh prefix can grow with installers and caches. |
| Build peak | 20–25 GiB | Source + dependencies + build + stage, with headroom for compiler temporary files. |
| Game data | 150 GiB+ for a large modern title | Not part of Napoleon’s runtime store; plan the drive for both. |

**Recommendation:** an external APFS SSD with at least **64 GiB free** for one Wine build, **128 GiB free** for
comfortable iteration and two runtime builds, and enough total capacity for the game data the user intends to keep.
A 256 GB drive is the practical minimum for a modern large game plus builds; 512 GB avoids constant cleanup. Do not
start a build with less than 32 GiB free on the build volume, and stop before the volume falls below 5 GiB.

### 15.47.7 Wine build decision and reproducible recipe

**Decision:** the first independently built distribution is **x86-64 Windows Wine executed by x86-64 Wine on
Rosetta 2**, built from unmodified upstream Wine 11.23. Native ARM64 Wine is a separate future profile, not a flag
on this build. The current host runs macOS 26.6.2; upstream Wine 11.23’s native ARM64 macOS support requires
macOS 27 or later and an Apple-granted signing/provisioning path, so it cannot be the first profile on this machine.

Wine 11.23 is a development release (announced 2026-11-27), not the stable 11.0 line. Pinning the exact tarball is
the point; “current” must never mean “whatever `master` contains at build time.” If 11.23 regresses on the target
games, Wine 11.0 (released 2026-01-13) is the conservative fallback, but it must get its own recipe revision and
its own validation record. Do not mix objects or libraries from the two.

**Pinned source metadata:**

| Field | Value |
|---|---|
| Release | Wine 11.23 (development), 2026-11-27 |
| Archive | `wine-11.23.tar.xz`, 44.8 MiB |
| Official directory | `https://dl.winehq.org/wine/source/11.x/` |
| SHA-512 | `1b90677301529e9c3f6c00b7b663a93b3399867500a8a7c230c02a2a333edf869a999d08e2db31fb38c70481c09ce0ef6c0683d6a9ecb5b9e8342b2b4bdad4f5` |
| Signature material | `wine-11.23.tar.xz.sign` (833 B) and the ASCII-armoured `sha512sums.asc` |
| Provenance rule | Accept only if the detached signature verifies against a WineHQ release key obtained independently, and the archive hash matches the signed checksum file. |

The checksum above was read from the signed `sha512sums.asc` on 2026-12-05. `gpg` was not installed on this host,
so the signature itself was not verified in this mission; that is a Phase 2 gate, not a completed check. The
archive was not downloaded, so its on-disk hash was not recomputed either.

**Build prerequisites (future, external volume):** macOS 26.6.2 or the chosen minimum, Xcode command-line tools,
Rosetta 2, an x86-64 Homebrew installation rooted at `/usr/local`, and at least 32 GiB free on the build volume.
Do not install an ARM Homebrew Wine dependency and an x86-64 one into the same prefix; `file`, `lipo -info` and
`otool -L` must show x86_64 for every linked library. The ARM Homebrew tree at `/opt/homebrew` is not used for this
build.

Representative future Brewfile (versions must be captured, not left floating):

```ruby
# Brewfile.x86_64 — install with: arch -x86_64 /usr/local/bin/brew bundle --file=Brewfile.x86_64
brew "bison"
brew "pkgconf"
brew "mingw-w64"
brew "autoconf"
brew "automake"
brew "libtool"
brew "gnutls"
brew "molten-vk"
brew "sdl2"
brew "libusb"
brew "gstreamer"
brew "gst-plugins-base"
brew "gst-plugins-good"
brew "gst-plugins-bad"
brew "gst-libav"
brew "sane-backends"
brew "libgphoto2"
brew "ffmpeg"
brew "ccache"
brew "gnupg"
```

The upstream macOS build helper uses the same split (`/usr/local` for the x86 build, `/opt/homebrew` for ARM),
invokes the x86 shell with `arch -x86_64`, sets `SDKROOT`, and configures with `--enable-win64 --with-mingw`. The
recipe below follows that shape but keeps the source and all outputs outside the repository:

```sh
# All paths are placeholders for the future external build volume.
export VOL=/Volumes/NapoleonVault
export SRC="$VOL/build/wine-11.23"
export BUILD="$VOL/build/wine-11.23-build64"
export STAGE="$VOL/build/wine-11.23-stage"
export SDKROOT="$(xcrun --sdk macosx --show-sdk-path)"
export MACOSX_DEPLOYMENT_TARGET=14.0
export PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export PKG_CONFIG_PATH="/usr/local/lib/pkgconfig:/usr/local/share/pkgconfig"

# 1. Fetch into the external volume, never into the repository.
cd "$VOL/build"
curl -fLO https://dl.winehq.org/wine/source/11.x/wine-11.23.tar.xz
curl -fLO https://dl.winehq.org/wine/source/11.x/wine-11.23.tar.xz.sign
curl -fLO https://dl.winehq.org/wine/source/11.x/sha512sums.asc
gpg --verify wine-11.23.tar.xz.sign wine-11.23.tar.xz
gpg --output sha512sums --decrypt sha512sums.asc
grep '  wine-11.23.tar.xz$' sha512sums > wine-11.23.sha512
shasum -a 512 -c wine-11.23.sha512
tar -xf wine-11.23.tar.xz

# 2. Build out of tree with the x86-64 toolchain.
cd "$SRC"
./autogen.sh
mkdir -p "$BUILD" && cd "$BUILD"
arch -x86_64 "$SRC/configure" -C \
  --enable-win64 \
  --with-mingw \
  --without-x \
  --prefix=/opt/napoleon/wine \
  --build=x86_64-apple-darwin \
  BISON=/usr/local/opt/bison/bin/bison
arch -x86_64 make -j"$(sysctl -n hw.activecpu)"
arch -x86_64 make install DESTDIR="$STAGE"
```

Notes that prevent a plausible-looking but wrong build:

- `--enable-win64` produces 64-bit Windows support only. Do not leave `RuntimeProfile.referenceX86_64` claiming
  Windows `i386` support for this payload. Either build the 32-bit WoW64 combination with
  `--enable-archs=i386,x86_64` (and prove it with a 32-bit PE) or record `windowsArchs: ["x86_64"]` in the actual
  profile. Metadata must describe the bytes that exist.
- `--without-x` keeps the first distribution Mac-driver-only and avoids a silent X11 dependency. Remove it only if
  a tested feature needs X11; record the change as a new recipe revision.
- `--with-mingw` requires the x86-64 `mingw-w64` toolchain. Verify the compiler with
  `arch -x86_64 x86_64-w64-mingw32-gcc --version` before configuring; do not let Homebrew resolve an ARM-only tool.
- `make install DESTDIR=...` produces `$STAGE/opt/napoleon/wine`. The directory that becomes the runtime root is
  that leaf, not `$STAGE`, and it must contain `bin/wine64`, `lib/wine/` and `share/wine/`. Do not point the store
  at the build tree.
- Keep an unstripped copy and a symbol archive before stripping. If the payload is stripped, strip Mach-O and PE
  files deliberately and regenerate the manifest afterward; a manifest made before stripping is invalid.
- Build and run a trivial smoke test only after the build is installed under the external store. Never test by
  launching GTA VI, VIctory, or an existing prefix. A throwaway prefix is still a prefix and requires explicit user
  approval before creation.

**Signing and distribution.** For local development an ad-hoc signature is enough to execute; for a distribution
that survives Gatekeeper, sign every nested Mach-O component innermost-first with a Developer ID Application
identity, then notarise and staple. Do not use `codesign --deep` as a substitute for signing each component. The
x86-64 Rosetta path may need JIT or unsigned-executable-memory entitlements; determine the minimum set by testing
and record it in the recipe. Do not add broad entitlements “just in case.” The native ARM64 profile will need
Apple’s restricted entitlement and a provisioning profile; that is out of scope for this build.

**Reproducibility record.** Pin the source archive and its signature, capture `brew bundle dump` plus every formula
version, `xcodebuild -version`, SDK build, `sw_vers`, `uname -m`, the exact configure line, and the compiler
versions. Archive the build script and all patches with the runtime. Record both a recipe revision and a recipe
hash; the runtime ID is not a build timestamp. Two clean builds are reproducible only when their payload manifests
match; Wine does not guarantee byte-identical archives, so “same files and hashes” is the test, not a promise that
the tarball bytes are identical.

**Native ARM64, deferred.** Wine 11.23’s ARM64 macOS support is not usable on macOS 26.6.2. Apple’s current
requirements include macOS 27 and a restricted entitlement obtained through a provisioning profile; the Wine patch
documentation also notes that ad-hoc signing crashes the unmodified loader, and that `--enable-codesign-identity`
and `--enable-provisioning-profile` are part of that path. The future profile must be built and tested as its own
runtime ID, with its own signing class, and must not replace the Rosetta profile until games pass equivalently.
Rosetta availability itself is a long-term platform risk: Apple has committed to Rosetta for Intel games, not as a
permanent general-purpose x86-64 Wine runtime guarantee.

### 15.47.8 Dependency and licence matrix

This is an engineering checklist, not legal advice. “Ship” means the component is inside the Napoleon runtime
payload or installed into a prefix; “never” means Napoleon must not mirror or bundle it. Every shipped component
needs its licence text, notices, and where applicable a written source offer retained with the runtime.

| Component | Pin used for planning | Licence | Role | Redistribution action |
|---|---|---|---|---|
| Wine | 11.23 | LGPL-2.1-or-later | Windows API runtime, `wine64`, built-in DLLs | Ship LGPL text, copyright notices, complete corresponding source (including patches and build scripts) and a relinking/source offer. Dynamic linking does not remove the obligation. |
| Wine Mono | 11.3.0 | Composite: MIT, LGPL-2.1-or-later, third-party notices | .NET runtime for Windows apps | Ship `COPYING`/notices and corresponding source for LGPL parts; the x86 MSI is about 40.8 MiB. Keep it optional so a runtime without .NET is possible. |
| Wine Gecko | 2.47.4 | MPL-2.0 plus bundled third-party notices | HTML/MSHTML replacement | Ship the MPL notice and source for MPL-covered files, plus the bundled notices; the x86_64 archive is about 40.0 MiB. |
| DXVK | 3.2 | zlib | D3D9/10/11 to Vulkan | Ship the zlib notice and attribution; no source-offer requirement, but keep the exact release and notices. |
| VKD3D-Proton | 3.2 | LGPL-2.1-or-later | D3D12 to Vulkan | Ship LGPL text, source and relinking/source offer; it is dynamically loaded, but that alone is not the whole compliance story. |
| MoltenVK | 1.4.2 | Apache-2.0 | Vulkan to Metal | Ship `LICENSE` and `NOTICE`; preserve attribution. |
| DXMT | 0.80 (last release) | MIT for v0.80; `main` relicensed to LGPL-2.1-or-later after v0.80 | D3D10/11 to Metal alternative | If pinning the release, ship MIT notice. If building current `main`, treat it as LGPL and provide source/relink offer. Do not describe DXMT as MIT without naming the version. |
| D3DMetal / GPTK | Apple GPTK 4.0 beta | Apple proprietary licence (EA18380); not open source | D3D11/12 to Metal, including DirectX Raytracing | **Never bundle, mirror, download automatically or redistribute.** The user obtains GPTK from Apple, accepts Apple’s terms, and imports it explicitly; Napoleon only references a user-supplied component path. Distribution is restricted and reverse engineering is prohibited. |
| Apple SDK / Xcode | Host toolchain | Apple licence | Compiler and SDK | Do not redistribute SDK files. Build locally and ship only the resulting Wine payload and its own licences. |
| mingw-w64 runtime | Toolchain dependency | Toolchain-specific (GPL/LGPL/ZPL components) | Cross-compiler/runtime support | Audit any runtime DLL that is actually copied into the payload; do not assume the compiler’s licence is the payload’s licence. |

LGPL compliance for Wine and VKD3D-Proton needs more than a `LICENSE` file: provide the exact source (or a
written offer valid for the required period), the scripts needed to build it, and do not forbid reverse engineering
needed to debug modifications of the LGPL components. MPL-2.0 requires source for MPL-covered files and notices;
Apache-2.0 requires the NOTICE; zlib requires attribution and marks. The proprietary D3DMetal path is deliberately
outside the runtime manifest and outside the downloader.

### 15.47.9 Phase 2 sequence

Each step has a gate; do not compress them into “build Wine and see.”

1. **Storage gate.** Connect and positively identify the external APFS volume. Require local, writable, at least
   32 GiB free for the first build and 64 GiB preferred; preserve 5 GiB. Record volume UUID, filesystem, mount point
   and free space. If the disk is absent or ambiguous, stop. No build on the 10 GiB internal volume.
2. **Toolchain gate.** Install an x86-64 Homebrew at `/usr/local` on the external volume if the host does not have
   one. Capture the Brewfile and formula versions. Prove `arch -x86_64` works, `x86_64-w64-mingw32-gcc` is x86-64,
   and `pkg-config` resolves only x86-64 libraries. Do not install ARM64 Wine dependencies for this profile.
3. **Provenance gate.** Fetch `wine-11.23.tar.xz`, `.sign` and signed `sha512sums.asc` to the external volume.
   Verify the detached signature with an independently obtained WineHQ key, decrypt and verify the checksum, and
   record the exact SHA-512. Do not build an unverified tarball. Store the source archive beside the build record.
4. **Build gate.** Run the out-of-tree x86_64 configure and build exactly as recorded. Capture the full configure
   line, compiler versions, warnings and build log. Do not modify upstream source for the first build; any patch
   gets a separate recipe revision and a written rationale.
5. **Payload gate.** Install to staging, add Wine Mono/Gecko and all licence/source-offer files, strip only in a
   separate step, and run `RuntimeManifest.importTree` on the final runtime root. Review every symlink target and
   every non-regular entry. Reject the payload if any path escapes the root.
6. **Validation gate.** Generate the manifest and run L0/L1/L2 with a disposable store. Confirm the runtime ID,
   profile (`machOArch`, Windows architectures, translation, minimum OS, signing) and hashes match the actual
   payload. L3–L5 remain future work; do not describe L2 as a launch test.
7. **Signing gate.** Sign nested Mach-O components with the chosen identity, verify with `codesign --verify
   --strict`, notarise if distributing, staple, and test on a clean Gatekeeper path. Record the signing class.
8. **Publish gate.** Publish into the external store, verify the receipt and catalog channel, run `status --json`,
   and re-validate the installed tree. Confirm no file was written to the internal `/Volumes` fallback.
9. **Controlled smoke gate.** Only with explicit user approval, create a throwaway prefix, run a trivial known
   executable, and delete only that throwaway prefix/runtime through the managed API. Never use VIctory, its Wine,
   its prefix, GTA VI or `~/Documents/Data`. No automatic prefix migration.
10. **Distribution gate.** Add manifest signatures, downloader checksum/signature verification, installer UI, and
    the uninstall/pin display. Do not accept a downloaded runtime on hashes alone. Keep D3DMetal user-supplied and
    outside the downloader.
11. **Native ARM64 research gate.** After macOS 27 and an Apple entitlement/provisioning path exist, build the ARM64
    profile separately, with its own runtime ID and signing class. Prove the Windows payload mix with smoke tests.
    Do not substitute it for the Rosetta profile on faith.

### 15.47.10 What was not implemented

- No Wine source was downloaded, no Wine was compiled, and no Wine runtime was installed or executed.
- No external disk was mounted, created, erased or tested; `/Volumes/NapoleonVault` remains absent.
- No L3 executable probe, L4 controlled launch or L5 bounded game session exists.
- No Apple code-signature verification, manifest signature, notarisation or stapling is implemented.
- No build script, downloader, dependency installer, recipe generator or CI job was added.
- No native ARM64 runtime, entitlement workflow or provisioning profile was created.
- No D3DMetal/GPTK file was copied, bundled, downloaded or modified.
- No install/remove UI, prefix launch integration, migration or rollback was added.
- No commit or push was made.

### 15.47.11 Deviations and incidents

No new forbidden real test was run in this mission. The prior VIctory incident remains as disclosed in §15.46.6:
the earlier `--skip` attempt was ineffective and VIctory’s own Wine rewrote three registry files. They were not
restored or overwritten here. The final runner executed only the 129-name allowlist, and its log contains no
`testReal*` case.

The app bundle was rebuilt (`build/Napoleon.app`) after a free-space check. It is thin arm64 and ad-hoc signed; it
does not contain Wine. Temporary test logs and the downloaded checksum metadata live under `/tmp`; no cache, build
product or external data was cleaned without approval. The audit did not touch the protected VIctory repositories,
Whisky data, GPTK DMG/components or `~/Documents/Data`; read-only size checks of existing runtime data were used
only for storage estimates.

The README was corrected from 115/115 to the current 129/129 allowlist result and now points at the runner and
§15.47. The code changes are confined to runtime safety, CLI parsing and tests; the existing UI and backend files
that were already modified before this mission were not rewritten.

### 15.47.12 Exact next actions

1. Attach the intended external drive. Do not auto-mount it. Run `diskutil list external` and report the device
   identifier, capacity, interface and existing volumes to the user. If more than one disk is plausible, stop.
2. After the user confirms identity, mount the existing volume through Finder or an explicit `diskutil mount
   <confirmed-volume>`. Do not erase or repartition. Run `diskutil info`, `mount` and `df`; require APFS, local,
   writable and sufficient capacity.
3. Create the build directory outside the repository only after that confirmation, re-check free space, and record
   the volume UUID. Do not create `/Volumes/NapoleonVault` by hand when no volume is mounted.
4. Install and pin the x86-64 Homebrew dependencies; capture `brew bundle dump` and versions. Confirm every linked
   library is x86_64 before configuring Wine.
5. Fetch Wine 11.23 into the external volume and verify its detached signature and signed checksum. Compute and
   record the archive SHA-512; do not proceed if `gpg` or the key is unavailable.
6. Build exactly one x86_64 profile, install into staging, generate the manifest and run the existing 129-test safe
   suite. If the payload has only 64-bit Windows support, correct the profile metadata before publishing.
7. Add a recipe record and the future build script in a separate changeset; add regression tests for the recipe
   parser/checksum logic before adding a downloader.
8. Only after the first payload passes validation and an explicitly approved throwaway-prefix smoke test, design
   the install/remove UI, manifest signature and downloader. Keep D3DMetal user-supplied.
9. Defer native ARM64 until macOS 27, Apple entitlement approval and a signing/provisioning workflow are real; then
   build it as a separate profile with its own ID and acceptance tests.

### 15.47.13 Conclusion

Phase 1 is now safer against the failure modes that matter before an independent build: an absent external volume
cannot silently become an internal folder, deletion cannot treat unreadable prefix data as “unused,” a symlinked
runtime root cannot be validated as content, publish cannot reclaim itself or escape staging, and the CLI cannot
fall through on malformed arguments. Those are demonstrated by 129 safe tests, not by assertion.

The store is ready for a controlled external-volume build experiment. It is not ready to accept untrusted
downloaded runtimes: L3–L5, manifest authenticity, notarisation and fsync durability are still missing. The first
build must be treated as a local, user-approved artifact whose provenance is the pinned source plus the recorded
recipe, not as a general-purpose distribution channel.

No commit or push was made.

## 15.50 — Runtime Selection UX, CLI Authority, and Persistent Preferences

§15.49 made the authority be consulted; §15.50 lets the user *choose*. A stored runtime can be selected from the CLI
or the Runtime Manager picker, the choice is persisted through one verified writer, and every screen reports the
authority decision rather than its own recommendation.

### 15.50.1 CLI

    ./.build/debug/NapoleonCLI runtime list            # every runtime, with the five states kept distinct
    ./.build/debug/NapoleonCLI runtime inspect <id>    # why one runtime can or cannot be chosen
    ./.build/debug/NapoleonCLI runtime select <id>     # validated before anything is written
    ./.build/debug/NapoleonCLI runtime select --auto   # clear the preference, restore automatic policy
    ./.build/debug/NapoleonCLI runtime resolve [--json]

`list` prints runtime ID, display name, version, profile, host architecture, the Windows guest architectures covered,
validation state, readiness, eligibility and its reason, the explicitly selected runtime and the one that resolves now.
**Installed**, **validated**, **eligible**, **selected** and **resolved** are five different words on purpose; an
installed-but-ineligible runtime is still listed, with `why not: …`. `select` never installs, removes or edits a
runtime: it validates, writes, reads the value back, and reports failure as failure.

### 15.50.2 Runtime Manager

The **Napoleon Runtime** section begins with a picker: the stored **Selected** preference, the **Resolved now** outcome
(or the typed refusal), an **Automatic** row that clears the preference, and one row per installed runtime with its
version, architecture, validation state, readiness, eligibility and selection state. Ineligible runtimes are shown and
disabled with their reason instead of disappearing. A click runs exactly validate → persist → refresh store → re-read
the authority report → display; the confirmation text comes from the refreshed report, so a failed write cannot look
like a success. The preference survives restart because it is read back from `UserDefaults` at bootstrap.

### 15.50.3 Authority, persistence and refusal rules

- No second selection algorithm: `RuntimeResolver.assessRuntimes` calls the existing `validateStoreCandidate` and
  only pairs each verdict with the refusal the resolver produced. `RuntimeAuthority.report(...)` runs the real
  `resolve()` and returns the outcome and the candidate assessments from the same call.
- One settings key, `napoleon.runtimeSelection`, written by `RuntimeAuthority.persistSelection` (write-then-read-back,
  restoring the previous value and throwing `selectionNotPersisted` on mismatch) and removed by
  `clearStoredSelection`. No second settings store.
- An explicit choice is never substituted: if the chosen runtime is removed later, resolution refuses with
  `runtime-not-installed` and the preference stays visible.
- A channel pointer only counts when exactly one channel names an eligible runtime; ambiguity is now its own typed
  refusal, `RuntimeAuthorityError.ambiguousSelection(candidates:detail:)` (`ambiguous-selection`), instead of reading
  like an empty store. Ordering never decides anything.
- Xbox GDK remains a separate route: `XboxGDKBackend` is untouched, GDK selections carry no Wine identity, and
  external Homebrew/Whisky/CrossOver installations stay ineligible (`wine-bin:` remains unvalidated).

### 15.50.4 Evidence

`Scripts/run_safe_tests.sh`: 181 discovered, 181 selected, 181 passed, 0 failures, 4 `testReal*` excluded and none
allowlisted (184 allowlist lines = 181 specifiers + 3 comments); `--check` validates the list without running it.
23 new fixture-based tests cover selection, persistence, restart survival, `--auto`, every refusal class, ambiguity,
asynchronous reports, the five distinct `list` states, JSON compatibility, and the picker workflow. `swift build`
succeeds, `NapoleonCLI` was exercised on a temporary `--root` store and on the real (empty, read-only) store, and the
app binary was started and terminated without launching anything. No game, build, download, install, VIctory rebuild or
prefix was touched; nothing was committed or pushed.

## 15.51 — Executable Browser, Game Library, Per-Title Launch Profiles, and Backend Selection

§15.50 made the *runtime* choosable. §15.51 makes the *game* choosable, and gives every saved title its own launch
configuration. Napoleon can now be pointed at a Windows executable, inspect it, remember it, and explain exactly what
a launch would do — without launching anything in this milestone.

### 15.51.1 Choosing an executable safely

The **Add Game** sheet uses a native `NSOpenPanel` (`fileImporter`) and shows both the file name and the full path
before anything is stored. Security-scoped access is started on the chosen URL and released when the sheet closes.

- The picker is the only source of a path. A dismissed panel calls `ExecutableInspector.resultAfterCancellation()` and
  leaves the sheet empty with *No file selected. Napoleon never guesses a path.* No path is ever inferred from a name.
- Nothing is copied, moved or modified. The footer of the sheet says so, the folder is never written to, and a test
  compares the directory listing before and after inspection.
- Missing files, directories, unreadable files and non-PE files each produce a distinct `ExecutableInspectionProblem`.
  A file is inspected with bounded, defensive reads: a PE header offset beyond the end of the file, or a 4 GiB offset,
  is refused rather than followed out of bounds.
- Unicode and spaces in the file name and in every parent directory are preserved verbatim.
- A path on any mounted volume is stored and inspected exactly where it is. Napoleon never relocates game files.

### 15.51.2 What inspection may and may not claim

`ExecutableInspector.inspect(_:)` returns an `ExecutableInspection`: PE signature present, PE32 vs PE32+, machine type
(x86, x86-64, ARM64, unknown), subsystem, Windows guest architectures, size, and a display label such as
`Windows PE32+ (x86-64)`. It never executes the file, and it never equates a valid header with compatibility: an
unknown machine is reported as unknown with a problem, not guessed at, and a parsed header is only ever evidence.

`GameLaunchService` re-inspects the executable when it builds a plan, so the plan always describes the file as it is
now, not as it was when the entry was saved.

### 15.51.3 The library

Entries live in `~/Library/Application Support/Napoleon/Library/games.json` — one versioned JSON document
(`schemaVersion: 1`), written atomically (durable temp file, then a single rename) under an advisory `flock`. Each
entry stores a stable `UUID`, display name, absolute executable path, file name, PE machine/format/architecture,
backend, per-title runtime preference, working directory, launch arguments, environment overrides, notes, creation and
modification times, and the last launch result as recorded by `LaunchRecord` (nil until a launch actually happens).

- **Decoding is forgiving in one direction only.** A file without `schemaVersion` is read as schema 0 and upgraded
  (including the schema-0 artefact where `modifiedAt` precedes `createdAt`). A file from a *newer* Napoleon is
  refused with `library-corrupt` and left byte-for-byte untouched; a damaged file is reported, never replaced with an
  empty library.
- **Removal forgets, it does not delete.** `GameLibraryStore.remove` only edits the JSON document. Tests assert the
  executable and its sibling save files are still on disk afterwards, through both the service and the CLI.
- **A disappearing executable does not corrupt the library.** The entry survives and its plan refuses with
  `executableMissing`.
- Paths are compared after standardisation, so `/Volumes/X/./a.exe` and `/Volumes/X/a.exe` are the same executable and
  the second `add` is refused as a duplicate instead of creating a second record.

### 15.51.4 Backend selection is the user's, explicitly

`GameBackendChoice` has exactly two identities, and they are not interchangeable:

| Choice | Backend ID | Runtime |
| --- | --- | --- |
| `wine` — Standard Windows Application | `wine` | a Napoleon-managed Wine runtime, via `RuntimeAuthority` |
| `xboxGDK` — Xbox GDK Title | `victory-xbox` | none; VIctory's own patched runtime, never Napoleon's |

Readiness is a six-valued enum (`available`, `installed`, `validated`, `experimental`, `unavailable`,
`legacyDependent`) and **only `available` permits a launch**. The Xbox GDK backend reports `experimental` even when
VIctory is fully runnable, and every GDK availability carries the VIctory disclosure in `legacyDependency`.
Nothing in Napoleon claims independent GDK compatibility: the backend is *selected by the user*, never inferred from a
console import marker, and a `.exe` is never treated as proof of anything.

### 15.51.5 Per-title runtime priority

One order, implemented once in `GameLaunchService.plan(for:backends:globalSelection:profileName:)`:

1. the entry's own `runtimePreference`, resolved with `RuntimeAuthority.resolveExplicit`;
2. otherwise the global authority preference;
3. otherwise the authority's automatic policy.

`RuntimeSelectionSource` (`perTitle`, `globalAuthority`, `automatic`, `notApplicable`) records which one applied. There
is no second resolver: the service holds the existing `RuntimeResolver` behind a `Resolver` seam and production
always uses `RuntimeAuthority.shared`.

- **A refused per-title choice is never substituted.** If the entry names a runtime that is gone, resolution refuses
  with `runtimePreferenceRefused` even when a perfectly usable global preference exists. That substitution is exactly
  the silent fallback this design forbids.
- A GDK title never receives a Wine runtime: its plan has `runtime == nil`, `runtimeSource == .notApplicable`, and no
  `Resolved runtime:` condition. Switching an entry to GDK drops its stored Wine preference; adding a GDK entry
  discards one passed in.
- An entry whose PE is ARM64 while the Wine backend offers only x86-64 refuses with the resolver's typed
  `windows-arch-unsupported`, not with a guess.

### 15.51.6 Launch preparation, not launch

`GameLaunchService` builds a `GameLaunchPlan` from the live backend list and the real inspection; `GameLaunch` turns a
plan into a request. **No game was executed in this milestone.** The existing `ExecutionManager`, `LaunchBackend`,
`RuntimeAuthority` and `LaunchRecord` are reused; there is no parallel launcher, no direct Wine spawn and no new
process path. Planning never records a launch, which a test asserts.

### 15.51.7 CLI

    ./.build/debug/NapoleonCLI game list [--json]
    ./.build/debug/NapoleonCLI game add --exe <path> --backend wine|xbox-gdk [--name N] [--runtime ID]
    ./.build/debug/NapoleonCLI game add --exe <path> --backend wine --args '-windowed "two words"' --env KEY=VALUE
    ./.build/debug/NapoleonCLI game inspect <id> [--json]
    ./.build/debug/NapoleonCLI game configure <id> [--runtime ID | --auto-runtime] [--name N] [--backend B]
    ./.build/debug/NapoleonCLI game resolve <id> [--json]
    ./.build/debug/NapoleonCLI game remove <id>

`GameCommandRunner` calls `GameLibraryService` — the same struct the SwiftUI screens call — so the CLI cannot bypass a
validation the UI performs, and vice versa. `--library <dir>` points the whole command at a scratch library; that is
how the tests and every manual smoke test ran, so the real library was never written to during verification.

While writing these tests the suite caught a real defect: `GameCommand.parse` tested an unused local (`clearRuntime`)
instead of the flag it actually set (`clearedRuntime`), so `--runtime X --auto-runtime` was accepted instead of
reported as mutually exclusive. The defect is fixed; the flag now produces a parse error and clears the value.

### 15.51.8 UI

- **Library** is now *My games* (the saved library) above *Discovered in <folder>* (the existing scan), each row
  showing name, backend badge, format · architecture, runtime with its source, the current blocker in plain words,
  the last attempt when one exists, and notes, with Configure / Remove / Launch actions.
- **Add Game** shows the chosen file name and full path, the inspection facts, one card per backend with its
  readiness badge and its legacy disclosure, a runtime picker built from `eligibleRuntimes`, working directory,
  arguments, `NAME=VALUE` environment lines, and notes. The Add button is disabled until the entry validates; the
  environment is redacted wherever it is displayed.
- **Game Configuration** edits the same fields, hides and clears the Wine controls for a GDK backend, offers *Follow
  the global runtime selection* or *Use a specific runtime for this game*, validates a typed runtime ID before
  saving, and prints *What a launch would do now* from the live plan.

### 15.51.9 Evidence

`Scripts/run_safe_tests.sh`: **253 discovered, 253 selected, 253 passed, 0 failures**, 4 `testReal*` excluded and none
allowlisted (256 allowlist lines = 253 specifiers + 3 comments). `--check` validates the list without running it.
72 new fixture-based tests cover PE formats, malformed/truncated/oversized headers, an unknown machine, a non-PE and a
Mach-O file, directories and missing files, Unicode and spaces, external-volume paths with a before/after listing
comparison, picker cancellation, and a proof that inspection never runs the file; plus identity, restart survival,
duplicates, validation-before-write, partial configure, removal that preserves the executable and its siblings,
missing executables, corrupt and newer-than-known files, atomic writes, secret redaction, GDK/Wine separation,
schema 0 → 1 migration with write-back, per-title/global/automatic priority, an unsubstituted refusal, an
architecture refusal, a missing working directory, a file that is no longer an executable, CLI/API parity and
CLI removal that keeps the file.

`swift build` succeeds. `NapoleonCLI` `game` commands were exercised against scratch libraries. The app binary
started, rendered the new Library screen (verified from window-server captures taken before this session's screen
lock: *My games 0*, the empty state, *Browse for an executable…*, and *Discovered in …*), and was terminated without
launching anything. **Full interactive UI verification is incomplete**: the user's screen locked during the session
and `screencapture`/AX automation cannot drive a locked session, so the picker → save → configure → remove flow is
covered by the 72 tests and the CLI smokes rather than by clicks. This is reported as a limitation, not as a pass.

No game, build, download, install, VIctory run, prefix write, Geonix write or Whisky/CrossOver/D3DMetal change was
performed; nothing was committed or pushed.

## 15.52 — Library Dashboard, Onboarding, and Launch Readiness Diagnostics

§15.51 could remember a game. §15.52 makes the library readable at a glance: a dashboard that filters and sorts by
real state, a first-run tour that can be dismissed and replayed, per-game readiness checks, and honest launch history.
Nothing new launches anything.

### 15.52.1 The dashboard

The **Library** screen opens with *My games* in either a grid or a list, and every card derives its own look from the
title: the initials, a hue from a stable hash of the name, and the backend as a badge. No artwork is invented, no image
is looked up on disk, and two different titles never look identical by accident.

Each card shows the title, `format · architecture`, the backend, the runtime **and where that runtime came from**
(`perTitle`, `globalAuthority`, `automatic`, `notApplicable`), the readiness badge, the current blocker in plain words,
and Details / Configure / Launch / Remove actions. **Launch is disabled unless `GameLaunchPlan.isPreparable`**
for the live plan, so the button cannot disagree with the text beside it.

### 15.52.2 Filter, search and sort

| Filter | What it selects |
| --- | --- |
| All | every saved game |
| Standard Wine | `backend == .wine` |
| Xbox GDK | `backend == .xboxGDK` |
| Missing executable | the file is not at the stored path right now |
| Runtime unavailable | the plan's blocker is `noRuntimeAuthority`, `runtimePreferenceRefused` or `backendUnavailable` |
| Ready for launch | every applicable readiness check passed |
| Experimental | the backend reports itself `experimental`, or a check produced a warning |
| Recently added | added within `GameFilter.recentWindowDays` (7) |

Every chip shows its own count, and an empty result says *No game is "X"* with a **Show all games** button instead of
looking broken. Each chip is computed from the same `GameListRow.satisfies(_:)` the list uses, so a count can never
disagree with what the filter shows.

Search looks at the title and the executable file name only, case- and diacritic-insensitively. Sorting is one of
Alphabetical, Recently added, Recently modified or Last launched. **A title that was never launched sorts last, not
first**, because "never" is not "just now"; the last two orders fall back to the name and then to the UUID, so the
order is deterministic for identical keys. Filter, sort and search are persisted in `UserDefaults`
(`napoleon.gameLibrary.*`), read back defensively, and resettable from Settings → *Reset library view*.

### 15.52.3 First-run onboarding

Five steps: Welcome, Runtime setup, Backends, Add your first game, Completion. It is an overlay, never a
modal trap: **Skip is present on every step**, *Back* is available from step two, and dismissal is a single persisted
flag (`napoleon.onboarding.completed` plus a version). The *Runtime setup* step states what is actually true here
(`OnboardingFlow.RuntimeFacts`) — installed and selected, installed but none selected, or nothing installed, in which
case it says plainly that Napoleon will not install one. Settings → *Show onboarding again* clears the flag and
replays the tour, so dismissal is reversible.

### 15.52.4 Per-game readiness diagnostics

`LaunchDiagnostics` builds a `LaunchReadinessReport` of independent `ReadinessCheck`s, each with a scope
(executable / backend / runtime / configuration), a status (**Passed**, **Warning**, **Failed**, **Unknown**, **Not
applicable**) and the fact it was derived from.

| Backend | Checks |
| --- | --- |
| Wine | executable is present · Windows PE image parses · architecture is supported · backend is available · a runtime is installed · a runtime resolves for this title · the saved per-title preference is usable · the working directory exists · the saved configuration is valid |
| Xbox GDK | executable is present · Windows PE image (evidence only) · backend implementation status · external VIctory dependency · required services are present · Wine runtime (not applicable) · a launch could be prepared |

- **An Xbox GDK title is never called ready from an `.exe`.** Its PE check is labelled *evidence only* and says a
  valid header does not make a GDK title ready; its runtime check reads *Not applicable*; its dependency and
  implementation checks report Warning, and the missing-service check reports what VIctory is missing.
- `Unknown` is not `Passed`. A report is `isReady` only when **every** check passed or did not apply, so a single
  unanswered check keeps the title out of *Ready for launch*. `Warning` does not veto a launch but is never hidden.
- A refused per-title preference is a **Failed** check whose detail says the global selection is deliberately not used
  instead — the same rule §15.51.5 implements, now visible.
- The reports are built from one `RuntimeAuthority.report(...)` call per refresh, so the per-game rows and the global
  runtime diagnostics cannot describe two different situations.

### 15.52.5 Global runtime diagnostics

*Runtime environment* on the Library screen reuses the authority's existing `RuntimeSelectionReport`: the store path,
the stored selection (or *Automatic*), the required guest architectures, the eligible runtimes right now, how many are
installed, and the typed refusal when there is one. There is no second assessment and no second resolver.

### 15.52.6 Launch history

A title's own page shows its launch history from the existing `LaunchRecord` store: date, recorded state with the exit
code, duration, architecture (**Unknown** when the record predates §15.49, never guessed), runtime ID, backend, error
text and the redacted environment summary. A title that has never been attempted says *Never launched from Napoleon*
and explains that there is no outcome to show — **no placeholder success is ever invented**, and only a recorded
`exited` with exit code 0 counts as a clean exit. Records that match no saved game are kept separate
(`LaunchHistoryQuery.orphaned`) rather than silently attached to an entry.

### 15.52.7 Architecture review

- **One query path.** `GameListQuery.apply` is the only implementation of filter + search + sort; the dashboard, the
  chip counts and the tests all call it, so a new filter cannot be added in one place and forgotten in another.
- **One readiness path.** `LaunchDiagnostics` takes the plan the launch service already built; adding a browser
  backend means adding a case here and a conformance test, not a parallel status model.
- **Statuses are an enum, not a string.** A future backend cannot quietly return `true`; it must choose a
  `ReadinessCheck.Status` and the UI will render it.
- **Preferences are additive.** New view state belongs in `GameLibraryPreferences` with a default that a corrupt value
  falls back to, so an older build reading a newer file still opens the library.
- **Onboarding is versioned.** Bumping `currentOnboardingVersion` re-runs the tour once for everyone, which keeps the
  door open for teaching a later feature without a second onboarding system.

### 15.52.8 Evidence

`Scripts/run_safe_tests.sh`: **296 discovered, 296 selected, 296 passed, 0 failures**, 4 `testReal*` excluded and none
allowlisted (299 allowlist lines = 296 specifiers + 3 comments). `--check` validates the list without running it.
43 new fixture-based tests cover every sort order including the never-launched and tie-break cases, search by title
and file name with case, diacritics and whitespace, all eight filters, combined filter + search + sort, preference
round-trip and corrupt-value fallback, first-run vs returning user, step progress, reset, and the full Wine and GDK
readiness matrices including *never ready from an `.exe`*, and launch history ordering, honest summaries, unknown
architectures and redacted environments. All of them use a private `UserDefaults` suite and synthetic PE images.

`swift build` succeeds. `NapoleonCLI game add|list|resolve` was exercised against a scratch library and refused
honestly (*The Wine backend is unavailable*). The app binary was started; **UI verification is incomplete and is
reported as such**: this session's screen is locked, so macOS registered the process as `BackgroundOnly`, no window
was created, and neither screenshots nor accessibility automation could run. The screens are covered by
`swift build`, the 296 tests and the CLI smokes, not by clicks.

No game, build, download, install, VIctory run, prefix write, Geonix write or Whisky/CrossOver/D3DMetal change was
performed; the real game library and preferences were never written; nothing was committed or pushed.

## 15.53 — External Game Storage and Geonix Path Integration

GTA VI's files were moved off the internal disk onto a dedicated external APFS volume, and the internal copy was
deliberately deleted. This section records what could be verified, what Napoleon now does about it, and what remains
unverified because the drive was not connected during this work.

### 15.53.1 What was actually found

The mission described `/Volumes/Geonix/Games/GTA 6`. **That volume was not mounted during any part of this work, and
neither was any other external disk.** Verified independently, not inferred:

| Check | Result |
| --- | --- |
| `mount \| grep -i geonix` | no match |
| `df -h /Volumes/Geonix` | `No such file or directory` |
| `ls /Volumes` | only the `Macintosh HD -> /` symlink |
| `diskutil list` | one internal physical disk (`disk0`); **no external device at all** |
| `diskutil apfs list` | three containers, all on `disk0` |
| `~/Documents/Data` | does not exist (confirms the described deletion) |

Because no volume was present, the following **could not be verified and are not claimed anywhere in the code or this
document**: that Geonix is APFS, the game directory's contents, the presence of `game_scarlett_master.exe`,
`MicrosoftGame.Config`, any RPF archive, file sizes, executable permissions, hashes, free space. They are reported as
**unknown**, not as expected or assumed. Nothing was invented to fill them in.

### 15.53.2 Path model

`GamePathResolver` (NapoleonCore) classifies a path **read-only** into a `GameFilesState`: `available`, `missing`,
`volumeUnmounted`, `permissionDenied` or `volumeMoved`. `GameFilesState.isStorageProblem` is the single predicate the
whole app uses to decide whether the *drive* is at fault rather than the *game*:

- **An unplugged drive is never rendered as a deleted game.** The library entry stays, the card badge reads *Game files
  unavailable*, and the detail says which drive is missing and that the game is still in the library.
- A refused read is `permissionDenied`, never `missing`: "invisible" and "gone" are different facts.
- Storage problems produce a **Warning**, not a blocking **Failed** check, and the wine/GDK `executable-exists` check
  becomes **Unknown** rather than Failed — the file's state is genuinely unknown while the drive is away.
- `GameListRow.storage` is classified once per refresh and shared by the report, the plan and the row, so the list,
  the per-game diagnostics and the launch plan cannot describe three different situations.
- Volume presence is checked on every probe (`/Volumes/<name>` must exist); nothing caches "the drive was there".

### 15.53.3 Launch preparation

`GameLaunchService.plan` probes storage first. A storage problem yields the new typed blocker
`GameLaunchBlocker.gameFilesUnavailable(state:volumeName:path:)`, whose message is
*"Game files unavailable — “Geonix” is not connected. The game is still in your library; reconnect the drive and refresh."*
— deliberately distinct from `executableMissing`. The existing `executableMissing` is now only produced when the
volume *is* mounted and the file is genuinely absent.

### 15.53.4 Persistence, and why `register` exists

A profile may only normally be added for a file Napoleon can inspect right now, and that rule was not weakened: with
Geonix disconnected, `game add` correctly refuses (*"This executable cannot be added…"*, and the CLI now appends the
real cause, *"“Geonix” is not connected"*).

To store the profile for a drive that is currently away, `GameLibraryService.register` was added. It is deliberately
narrow: it may only be used when the storage is unavailable **for a reason other than "there is no such file"**, it
refuses with *"This path's storage is available, so add it normally instead"* when the drive is present, and it records
PE facts as `unknown`/`Unknown` rather than guessing. It writes through the same `GameLibraryStore` — the one existing
persistence path — so the UI, the CLI and the tests cannot diverge. Exposed as `napoleon game add --register`.

The registered profile (`~/Library/Application Support/Napoleon/Library/games.json`, schema 1):

```
displayName        GTA VI
executablePath     /Volumes/Geonix/Games/GTA 6/game_scarlett_master.exe
backend            xboxGDK   (Xbox GDK Title — GDK Backend)
workingDirectory   /Volumes/Geonix/Games/GTA 6
runtimePreference  none  (GDK never carries a Wine runtime)
detectedFormat     unknown / Unknown  (registered while the drive was away)
```

The scan directory preference `napoleon.gameDirectory` was set to the same path. It is a **preference, not a constant**:
`GameStorageLocations` holds the external and legacy defaults in `NapoleonCore` so the app and the CLI cannot drift,
and `defaultGameDirectory` only ever returns a directory that really exists, falling back honestly.

### 15.53.5 GDK and Wine stay separate

Nothing routes GTA VI through Wine. The entry's backend is `xboxGDK`, its `runtimePreference` is `nil`, and the plan's
target is reported as *not applicable (no Wine runtime)*. The backend is still reported **Unavailable/experimental** and
its external **VIctory** dependency is disclosed in the readiness report rather than hidden. The GDK backend was never
executed.

### 15.53.6 Tests

`Tests/NapoleonTests/ExternalVolumeTests.swift` — 18 tests, all with temporary directories, a synthetic PE image and
injected resolver overrides; no real external disk is required: mounted volume, absent volume, remounted volume, a
volume that came back under a disambiguated name, missing executable on a mounted volume, missing
`MicrosoftGame.Config`, permission denied, paths containing spaces and Unicode (including CJK), working-directory
resolution (explicit and defaulted), GDK-never-gains-a-Wine-runtime, `register` refusing when storage is reachable,
a registered entry surviving an absent drive, the *Missing executable* filter ignoring an unplugged drive, the plan
blaming the drive, and the defaults staying honest.

| Measure | Value |
| --- | --- |
| Discovered / excluded `testReal*` | 314 / 4 |
| Selected / passed / failed | 314 / **314** / **0** |

### 15.53.7 Limitations, stated plainly

1. **The new location is entirely unverified.** Geonix was absent, so no file was listed, no size measured and no hash
   computed. When the drive is connected, `napoleon game revalidate <id>` will fill in the real PE facts, and only then
   can the executable's size, SHA-256, the RPF inventory and free space be recorded.
2. **The UI was not verified visually for this work.** The app launches and the profile loads through the CLI, but the
   session's screen was locked for the relevant window and the one capture available showed the user's own browser
   rather than Napoleon, so no claim is made about the rendered screens.
3. **Nothing was launched.** No `game_scarlett_master.exe`, no VIctory, no Wine, no GDK backend.


---

## 15.54 — Napoleon Runtime Installer, Wine Acquisition, Installation and Validation

Scope: give Napoleon a *real* first-party runtime path — its own x86-64 Wine
build, acquired from verified upstream source, built in isolation, validated
before publication, and managed afterwards — without disturbing Whisky,
CrossOver, GPTK, VIctory or any game. This section records what was built,
what was actually executed on this machine, and what is **still blocked**.

### 15.54.1 The one thing that is not done

**No runtime was built or published in this phase.** That is a deliberate
constraint, not an oversight: the mission forbade installing dependencies,
starting a multi-hour Wine compile, and downloading the source archive
automatically. Everything leading up to that point was implemented and
executed for real; the last step was refused *by the code*, not by a
missing implementation.

The installer refuses to start on this machine for five reasons, each of
which it reports verbatim (`NapoleonCLI runtime readiness`, exit 1):

| # | Blocker | Consequence |
|---|---------|-------------|
| 1 | `pkg-config` at `/opt/homebrew/bin/pkg-config` is arm64 | An x86-64 build cannot link against it |
| 2 | `x86_64-w64-mingw32-gcc` is arm64 | The mingw cross-compiler emits the wrong guest |
| 3 | `x86_64-w64-mingw32-widl` is arm64 | Wine's IDL compiler would run as the wrong arch |
| 4 | `gpg`/`gpgv` is not installed | Archive authenticity cannot be established |
| 5 | WineHQ's checksum-list signature is unverified | Integrity rests on an unauthenticated list |

Reason 5 is the hard one. The mission states: *never extract an archive before
its authenticity and integrity have been verified*, and *if signing-key
verification cannot be completed, stop before extraction and report the exact
blocker*. Wine source signatures are OpenPGP signatures. This machine has no
OpenPGP implementation (`gpg`, `gpg2`, `gpgv` were all probed and are absent),
and the WineHQ web key directory used for key discovery,
`openpgpkey.winehq.org`, does not resolve from this network. Napoleon therefore
cannot verify the signature, and the acquisition service stops at that exact
point — before extraction, before configuration, before a single compiler
invocation.

### 15.54.2 Correcting a false claim in the runtime profile

`RuntimeProfile.referenceX86_64` advertised `windowsArchs: ["i386", "x86_64"]`,
which promised 32-bit Windows games a runtime that has never been built or
validated. The reference recipe runs `configure --enable-win64` and has no
WoW64 32-bit target, so the honest value is `["x86_64"]`. This is a metadata
correction, not a capability change, and it is now asserted by a test
(`testProfilesDoNotClaimArchitecturesTheyNeverBuilt`) so it cannot regress.

Rosetta 2 is likewise described accurately: it *translates x86-64 executables,
not ARM64 executables into x86-64*. A build that produced an ARM64 Mach-O
could never run under Rosetta, so the toolchain preflight compares each tool's
real Mach-O header against the architecture the build needs, and names the
mismatch ("…is arm64, but the build runs as x86_64 under Rosetta") instead of
failing later inside `make`.

### 15.54.3 What was verified live

All of the following were measured on this machine, not assumed:

| Fact | Value | How |
|------|-------|-----|
| Host | Apple M1 Pro, `arm64`, macOS `26.6.2` | `NapoleonCLI runtime preflight` |
| Rosetta 2 | available | `/usr/bin/arch -x86_64 /usr/bin/true` |
| SDK | `MacOSX27.2.sdk` | `xcrun --show-sdk-path` |
| Free disk | 221.1 GB (need ≈10.3 GB peak) | `freeBytes` on the workspace volume |
| Pinned Wine | `11.23` | `dl.winehq.org/wine/source/11.x/` directory listing |
| Archive | `wine-11.23.tar.xz` | HTTPS HEAD of the pinned URL |
| Signature | `wine-11.23.tar.xz.sign`, 833 bytes | HTTPS GET |
| Checksum list | `sha512sums.asc`, 4277 bytes, PGP-cleartext | HTTPS GET |
| SHA-512 | `1b90677301529e9c … b4bdad4f5` | read from the published list |
| Signature issuer | `DA23579A74D4AD9AF9D3F945CEFAC8EAAF17519D` | parsed from the `.sign` packet |

Two separate integrity checks were performed against the live upstream: the
SHA-512 pinned in `RuntimeReleaseCatalog.pinnedSHA512` was compared
byte-for-byte with the entry in WineHQ's published `sha512sums.asc`, and the
`11.23` archive's presence, size class and signature file were confirmed
directly. The pinned digest matches.

**Honesty note on the fingerprint.** `DA23…519D` was recovered from the
`wine-11.23.tar.xz.sign` packet itself, i.e. from the same untrusted channel
as the archive. It is recorded as *evidence of what the signature claims*, and
explicitly **not** as independent proof that the archive came from WineHQ. The
code models this honestly: `WineRelease.signatureStatus` is a fourth state
(`unavailable(why)`), and `WineRelease.blocker` returns a non-nil reason
whenever verification could not complete. No fingerprint was invented, and no
verification was upgraded to "passed" because the archive *looked* right.

### 15.54.4 The culprit, precisely

Napoleon's OpenPGP verifier runs `gpg` with a **throwaway** `GNUPGHOME`, a
`--status-fd 1` pipe, and no trust in the user's keyring, and it never imports
a key automatically. It parses `[GNUPG:] VALIDSIG <fingerprint>` and insists
the fingerprint equals the expected one. Absent the binary, it reports
`NO_PUBKEY` / absence as `unavailable` rather than as `invalid`. Until an
OpenPGP implementation is present *and* the WineHQ key is obtainable, the
installer cannot pass step 3 of `WineSourceAcquisition.acquire` and therefore
cannot reach extraction — which is precisely the required ordering.

### 15.54.5 Implementation map

New sources live in `Sources/NapoleonCore/Runtime/NapoleonInstall/`:

| File | Responsibility |
|------|----------------|
| `RuntimeInstallState.swift` | the 15 lifecycle states, stages, typed errors, `gib(_:)` |
| `WineRelease.swift` | release metadata, HTTPS + trusted-host rule, blocker derivation, checksum-list parsing |
| `RuntimeReleaseCatalog.swift` | the pinned, described releases and their provenance |
| `HTTPSDownloader.swift` | `URLSession` transfer to `.part`, then atomic rename |
| `WineSourceAcquisition.swift` | the enforced order: blocker → HTTPS → download → SHA-512 → signature → only then return |
| `OpenPGPVerifier.swift` | detached-signature verification in a throwaway GPG home |
| `ToolchainPreflight.swift` | Mach-O header inspection (never executes the tool) and per-tool verdicts |
| `ToolchainInspector.swift` | locates tools, measures disk, SDK, macOS version, Rosetta |
| `RuntimeDependency.swift` | the pinned dependency manifest; an unknown hash is never called verified |
| `RuntimeBuildProfile.swift` | `reference-x86_64` recipe, workspace layout, pure command lines |
| `SafeArchive.swift` | tar member inspection (absolute, `..`, escaping symlinks) and `DiskSpaceGuard` |
| `RuntimeBinaryValidation.swift` | existence, architecture, exec bit, helper trees, and a version probe in a throwaway prefix |
| `RuntimeInstallCoordinator.swift` | state machine, cancellation, legal transitions, readiness |
| `RuntimeInstallPhases.swift` | acquire → dependencies → configure → compile → stage → validate → manifest → publish |
| `RuntimeInstallWorkspace.swift` | extraction, build directories, `runPhase`, atomic publication |
| `RuntimeLifecycleService.swift` | update candidacy, rollback, removal assessment |
| `RuntimeInstallCommands.swift` | `runtime preflight`, `runtime releases`, `runtime readiness` |

App side: `Sources/Napoleon/UI/RuntimeInstallerView.swift`,
`RuntimeInstallerModel.swift`, wired into `RuntimeManagerView` as a new section,
and the onboarding runtime step rewritten to offer **inspect existing** or
**configure later** instead of its previous (now false) claim that Napoleon
never installs a runtime.

### 15.54.6 Safety properties, as code

| Requirement | Where it is enforced |
|-------------|----------------------|
| Never publish a partial runtime as ready | `RuntimeInstallState.isUsable` is `== .ready`; only `publish` sets it |
| Never overwrite a working runtime in place | staging directory + `RuntimeStore.publish` (atomic), the old tree is never touched |
| A failed operation leaves the previous runtime untouched | every failure path throws before `publish`; `publish` cleans its staging on failure |
| Never build inside Napoleon, VIctory, GTA VI or Geonix | `RuntimeBuildWorkspace.isAcceptableBuildRoot` refuses `/Volumes/` |
| Refuse an archive that could escape its destination | `SafeArchive.inspect` rejects absolute paths, `..`, and escaping symlinks |
| Refuse work that would fill the disk | `DiskSpaceGuard` (peak) and `belowSafetyFloor` (per phase) |
| Never validate inside a real prefix | `VersionRunner.live` uses a throwaway prefix under `$TMPDIR` and a temporary `HOME` |
| Do not create a second runtime database | the installer uses `RuntimeStore.shared` |
| Removal refuses pinned / in-use / external runtimes | `RemovalAssessment.isRemovable` + `RuntimeLifecycleService.remove` |
| Removal cannot follow a symlink out of the store | `SafeArchive.isContained` + `outsideManagedRoot` |

### 15.54.7 Testing

22 new fixture-only tests in `Tests/NapoleonTests/RuntimeInstallerTests.swift`,
allowlisted in `Scripts/safe-tests.txt`:

- state labels are unique and only `.ready` is usable; in-flight states are
  exactly the cancellable ones; an illegal transition throws instead of being
  silently applied; cancellation flips the shared flag
- only the WineHQ host is trusted (a lookalike host fails); an unverified
  signature is reported as a **blocker**, not as success; the pinned checksum
  list is *signed but unverified here*
- archive members escaping the destination, absolute paths and empty archives
  are all refused; containment rejects the parent directory and a sibling
  whose name merely starts with the root's name
- insufficient space is refused *with the numbers*
- a file named `wine64` that does not run is **not** a usable runtime; a
  missing binary fails with a reason; no profile claims an architecture it
  never built
- a mismatched toolchain architecture is named with Rosetta in the message;
  the dependency manifest never claims an unverified hash
- version comparison is numeric (`11.23` > `11.9`); removal is refused while a
  prefix pins the runtime, for external installations, and without explicit
  confirmation; an unready report says nothing was installed

Ran through the project's own harness, never bare `swift test`:

```
Scripts/run_safe_tests.sh --check   # selection validated
Scripts/run_safe_tests.sh           # Executed 336 tests, with 0 failures
```

One genuine bug was caught by these tests and fixed: `WineReleaseCatalog.pinned()`
constructed a release **without** its SHA-512 and provenance, so a release whose
integrity was known was indistinguishable from one whose integrity was unknown —
`readiness` printed "0 recorded" for a digest that exists. `pinned()` now reads the
single described record from `RuntimeReleaseCatalog`, and a missing pinned entry is
a `preconditionFailure` rather than a silent, less-informative release.

### 15.54.8 The exact remaining work before a first build

In order, and nothing else blocks it:

1. **Install an OpenPGP implementation** (`gpg`/`gpgv`) and make the WineHQ
   signing key reachable, so `WineSourceAcquisition` can complete signature
   verification. Nothing can be extracted before this.
2. **Procure x86-64 versions of `pkg-config`, `mingw-w64` (`gcc` and `widl`)**.
   The current `/opt/homebrew` copies are arm64 and cannot be used by an x86-64
   build. This is an explicit, user-authorised Homebrew change — Napoleon will
   not perform it (`readiness` names each tool and its path).
3. **Pin the dependency hashes.** 7 of 9 required dependencies are declared but
   not yet hash-pinned, so `InstallReadiness.isReproducible` is `false`. The
   manifest reports this instead of claiming verified sources.
4. **Then** run `runtime readiness` until it prints `ready to install`, and
   start the build deliberately. Expect a long compile (Wine is large); the
   recipe uses `-j4` so a 16 GB M1 Pro stays responsive, and the disk guard
   reserves ≈10.3 GB peak against the currently available 221 GB.
5. After it publishes, validate the result through `runtime validate` and the
   Runtime Manager before any game uses it.

### 15.54.9 What this section does not claim

- It does **not** claim a runtime was installed. None was built or published.
- It does **not** claim Wine signatures were verified. They could not be, and
  the blocker is named.
- It does **not** claim the installer UI proves installation works. The UI was
  built and launched; it renders the same readiness verdict the CLI does, and
  the install button stays disabled while blockers remain.
- It does **not** route, touch or reinterpret GDK. VIctory and GTA VI were not
  executed, modified or read beyond the already-recorded §15.53 facts.

**Verdict for §15.54: implemented, tested and honest — Not ready to first
build.** The remaining blockers are exactly the five listed in §15.54.1, and
each requires a deliberate, user-authorised change that Napoleon is designed
not to make on its own.

---

## 15.55 — Reproducible Wine Build Readiness, OpenPGP Trust and Dependency Provenance

Scope: make a *green* readiness result mean something. §15.54 produced an
installer that reported blockers; this phase asks a harder question — when it
says yes, is the yes trustworthy? Every claim below was re-derived from the
current filesystem and the current toolchain, not carried forward from the
previous report. Where the two disagree, this section records the new
measurement.

### 15.55.1 What changed, in one paragraph

Readiness is now one engine (`ReadinessEngine`) that both the CLI and the UI
call; it evaluates seventeen named checks and returns a status, evidence, a
failure reason, a remediation and an explicit *system-change* consequence for
each. OpenPGP trust gained a real state model with eleven mission states,
reached by mapping actual `gpg --status-fd` output in a throwaway keyring.
Dependencies gained an integrity model (`contentHash` with algorithm and
provenance, `delegatedToPackageManager`, `systemIdentified`) and a verifier
that checks bytes with CryptoKit and reports a named failure for each way an
input can be wrong. The toolchain audit stopped conflating host, execution and
target architectures, and began reading versions instead of mere presence.
**No Wine source was downloaded, no configure step ran, nothing was compiled,
and nothing was installed.**

### 15.55.2 The measurements that changed since §15.54

§15.54 listed five blockers. Re-measuring them changed three of them, which is
exactly why "do not assume the previous report" is a rule rather than a
formality.

| Claim in §15.54 | Current measurement | Why it differs |
|---|---|---|
| x86-64 `pkg-config` missing | `/opt/homebrew/bin/pkg-config` exists, is arm64, and lists `/opt/homebrew/lib/pkgconfig` before any x86_64 directory | It was never missing; it was *wrong for this profile*, and the old check could only say "absent" |
| MinGW tools missing | `x86_64-w64-mingw32-gcc` 16.2.0 (arm64) and `x86_64-w64-mingw32-widl` are installed under `/opt/homebrew/bin` | Homebrew's mingw-w64 formula installs a native arm64 driver that emits x86_64-w64-mingw32 PE; requiring the driver itself to be x86-64 was incorrect |
| `bison`/`flex` missing | `flex` 2.6.4 present; `bison` present at `/usr/bin/bison` **but version 2.3** | Wine 11.23 aborts below bison 3.0, so *presence* is not *readiness* |
| No OpenPGP tool installed | Still true: no `gpg`/`gpgv` in `/usr/local/bin`, `/opt/homebrew/bin`, `/usr/bin` | Unchanged, and still the single concrete trust blocker on this machine |
| Seven of nine hashes unpinned | All nine manifest entries are honestly `integrity: .none`; TOML-style "partially pinned" was itself an overstatement | No hash was obtainable from an authoritative source without downloading an archive, which the mission forbade |

Wine 11.23's `configure` requirements were re-read from the upstream
`configure.ac` rather than assumed: `AC_CHECK_PROGS(FLEX,flex,none)` and
`AC_CHECK_PROGS(BISON,bison,none)` both `AC_MSG_ERROR` when absent, followed by
recency probes that reject flex older than 2.5.33 and bison older than 3.0.
macOS ships bison 2.3, so a presence-only check would have passed a machine
that cannot configure. That is precisely the class of bug this phase exists
to remove, and it was found in Napoleon's own code, not upstream.

### 15.55.3 OpenPGP trust: eleven states, one acceptable one

`OpenPGPTrustState` has the eleven mission states plus `notChecked`, which
exists only so readiness can be evaluated before any verification is
attempted. `missionRequiredStates` lists exactly the eleven; a test asserts
the count and asserts that exactly one of them (`signatureValid`) may
authenticate a source.

| State | How Napoleon reaches it | Authenticates? |
|---|---|---|
| `keyNotFound` | `NO_PUBKEY` / `ERRSIG`, or a key file with no importable packet | no |
| `keyUntrusted` | key present, provenance not acceptable | no |
| `fingerprintMismatch` | `VALIDSIG` fingerprint ≠ pinned fingerprint, or import refused | no |
| `fingerprintVerifiedIndependently` | fingerprint confirmed via `keys.openpgp.org` | **no** — a verified fingerprint is not a verified signature |
| `signatureValid` | `VALIDSIG` from the pinned fingerprint | **yes** |
| `signatureInvalid` | `BADSIG` | no |
| `signatureExpired` | `EXPSIG` | no |
| `signingKeyRevoked` | `REVKEYSIG` | no |
| `signingKeyExpired` | `EXPKEYSIG` | no |
| `unsupportedSignatureFormat` | PK algorithm outside {RSA, DSA, ECDSA, EdDSA} or hash outside {SHA-256, SHA-384, SHA-512} | no |
| `verificationToolUnavailable` | no `gpg`/`gpgv` found | no |

The mapping lives in one function (`OpenPGPVerifier.mapStatuses`), separate
from process handling, so every state is provable with recorded status lines
and no gpg installed. Key import happens only *after* the fingerprint matches,
inside a throwaway `GNUPGHOME` created with mode 0700 and deleted afterwards.
Napoleon never writes to `~/.gnupg`, never exports a secret, and never
generates a key — three source-level assertions in the safety suite.

**The trust gap, stated plainly.** WineHQ serves
`D43F640145369C51D786DDEA76F1A20FF987672F` ("WineHQ packages") at
`https://dl.winehq.org/wine-builds/winehq.key`, but signs source archives with
`DA23579A74D4AD9AF9D3F945CEFAC8EAAF17519D` ("Alexandre Julliard") for which
no WineHQ-controlled publication exists: `openpgpkey.winehq.org` does not
resolve, `/wine/source/` carries no `.key`, and no wiki page documents one.
Napoleon therefore cannot call any keyserver result authoritative. The
strongest available evidence — `keys.openpgp.org`'s e-mail verification, plus
continuity of the same issuer fingerprint across five releases — is recorded
as `fingerprintVerifiedIndependently`, which does **not** authenticate.
`authoritativeSourceKeyURL` is `nil`, deliberately, rather than pointing at a
URL that does not serve the key.

### 15.55.4 Dependencies: missing is missing

The manifest holds nine entries; every one carries `integrity: .none`, because
no digest could be obtained without downloading the artifact. The report says
so: zero fully pinned, zero content-verified, six required without an anchor,
`isReproducible == false`. `dependencyManifest` is a **blocking** check,
which is the correct behaviour for an unpinned build and the reason a green
screen is not available today.

Two §15.54 entries were removed, each with the build-system evidence in
`DependencyAudit`: Homebrew is the *channel* through which tools arrive and is
never looked for by `configure`; gpg is verification tooling that no Wine
command invokes. One genuinely required tool, `flex`, was missing from the
manifest and is now present. The verification service distinguishes
`missingSource`, `missingHash`, `hashMismatch`, `versionMismatch`,
`sourceMismatch`, `architectureMismatch`, `signatureRequiredButUnavailable`,
`signatureInvalid` and `notInstalled`, and never substitutes a version.

### 15.55.5 Toolchain: judged per tool, not by bitness

Requiring every build tool to be x86-64 was wrong. Each tool now carries a
requirement — `hostExecution`, `peTargetX86_64`, `x86_64HostImage`,
`x86_64PkgConfigPath` — and is judged against it. A native arm64 compiler
that emits x86_64-w64-mingw32 PE satisfies the PE requirement; an arm64
library resolver does not satisfy an x86-64 search path. `pkg-config` is
judged by *order*: a path list that reaches `/opt/homebrew` before
`/usr/local` links the wrong slice even though a correct entry exists.

| Tool | Path | Executes as | Judgement |
|---|---|---|---|
| clang | `/usr/bin/clang` (Apple clang 21.0.0) | universal | ok — host execution |
| ld | `/usr/bin/ld` (ld-27106.1) | universal | ok |
| make | `/usr/bin/make` (GNU Make 3.81) | universal | ok |
| bison | `/usr/bin/bison` 2.3 | universal | **blocked — needs ≥ 3.0** |
| flex | `/usr/bin/flex` 2.6.4 | universal | ok (≥ 2.5.33) |
| pkg-config | `/opt/homebrew/bin/pkg-config` | arm64 | **blocked — searches arm64 paths first** |
| x86_64-w64-mingw32-gcc | `/opt/homebrew/bin` (GCC 16.2.0) | arm64 | ok — targets x86_64-w64-mingw32 |
| x86_64-w64-mingw32-widl | `/opt/homebrew/bin` | arm64 | ok |
| gpg / gpgv | — | — | **blocked — not installed** |
| SDK | `MacOSX27.2.sdk` on macOS 26.6.2, arm64 | — | ok |

The isolated strategy is written down and executed by nobody. A test asserts
that no proposed command relies on whichever `brew` the PATH finds, that
`/opt/homebrew/bin/brew install` never appears, that no shell startup file is
named, that no `sudo` is required, and that `fullSequence` is not empty.

### 15.55.6 Readiness: one engine, two renderers

`ReadinessEngine.evaluate(_:)` is a pure function of a `ReadinessContext`.
`InstallReadiness` is now a projection of its `ReadinessReport`, so the CLI
(`napoleon runtime readiness [--json]`) and `RuntimeInstallerModel` cannot
disagree — there is no second set of checks. The verdict is computed as
blocked > unknown > warnings > ready, so an unknown prerequisite can never be
read as satisfied and a warning can never upgrade a failure. `--json` emits
schema `napoleon.runtime.readiness/1` with per-check evidence, failure reason,
remediation and system-change label, plus `blockerIdentifiers`,
`unknownIdentifiers` and `warningIdentifiers`.

The current, unstaged result on this machine:

```
Blocked — 9/17 checks passed, 5 blocking, 2 unknown, 1 warnings
  ✗ dependencyManifest      six required inputs have no integrity anchor
  ✗ dependencyAvailability  freetype, gnutls not installed
  ✗ verificationTool        no gpg or gpgv found
  ✗ buildTools              bison 2.3 < 3.0
  ✗ pkgConfigPaths          /opt/homebrew searched before any x86_64 path
  ? sourceAuthenticity      unknown: nothing can check the signature
  ? signingKeyTrust         unknown: no key evidence
  ! archiveIntegrity        SHA-512 pinned, checksum list's own signature unverified
```

### 15.55.7 The tests that make this believable

385 allowlisted safe tests, 385 executed, 0 failures. The five new suites add
49 of them. All are
fixture-only: synthetic OpenPGP packets, recorded gpg status streams, temporary
directories, no network, no Wine, no game.

| Suite | Cases | What it pins down |
|---|---|---|
| `OpenPGPTrustFixtureTests` | 14 | all eleven states reachable and mapped; only `signatureValid` authenticates; armor and binary parse alike; unsupported algorithm reported as such; a lookalike binary is not a verifier; garbage is never imported; no secret-key handling in the source |
| `DependencyProvenanceTests` | 9 | a match passes; a tamper fails with both digests; a missing hash and a missing source stay blockers; SHA-512 honoured; arm64 refused for an x86-64 pin; the report is computed; no `latest`; removals justified |
| `ToolchainAuditTests` | 8 | native arm64 PE compiler accepted; arm64 resolver rejected; host/execution/target kept apart; optional tools do not block; bison 2.3 rejected; an unreported version is not assumed recent; no Rosetta or no SDK fails the audit; architecture read from the binary |
| `ReadinessEngineTests` | 11 | seventeen checks exactly once; remove bison → only `buildTools` blocks; lose Rosetta → only `rosettaTranslation`; unpinned manifest blocks; unknown never permits; no non-valid signature is a warning; warnings never upgrade a failure; a clean context reaches plain `ready`; JSON matches the engine |
| `RuntimeSafetyTests` | 7 | no PATH `brew`; ARM Homebrew and shell files untouched; unverified archive has no path to success; a checksum is never authenticity; `/Volumes/Geonix` refused as a build root; the installer never names GDK, D3DMetal, VIctory or GTA VI; report commands write nothing |

### 15.55.8 What is still blocked, and what would unblock it

Each item requires a deliberate action by the user; Napoleon performs none of
them, and its installer refuses to start while any remains.

1. **OpenPGP verifier absent.** Blocks `verificationTool`, and makes
   `sourceAuthenticity` and `signingKeyTrust` unknown. Unblocks with an
   OpenPGP implementation installed for the host architecture.
2. **Signing-key provenance has no authoritative publication.** Even with gpg
   installed, the release key can only be confirmed through an e-mail-verified
   keyserver. Napoleon records that and does not call it trusted.
3. **No dependency digests.** Requires obtaining upstream release manifests
   or artifacts; a missing checksum is kept as a blocker rather than filled
   with a placeholder.
4. **`bison` 2.3 on the system.** Requires a bison ≥ 3.0 for the x86-64 build.
5. **`pkg-config` resolves arm64 before x86-64.** Requires an x86-64 pkg-config
   whose path list reaches `/usr/local` first.
6. **freetype and gnutls absent** for the x86-64 profile.

### 15.55.9 What this section does not claim

- It does **not** claim a runtime was built, configured, downloaded or
  published. None was; `configure` was never invoked.
- It does **not** claim WineHQ's signature was verified. There is no verifier
  on this machine and no authoritative key publication, and both facts are
  reported as blockers rather than smoothed over.
- It does **not** claim bit-for-bit reproducibility. Reproducibility here is
  *configuration* reproducibility — exact versions, sources and integrity
  anchors — and it is currently false because the anchors are missing.
- It does **not** touch GDK, VIctory, D3DMetal or GTA VI; the safety suite
  asserts the installer never names them.

**Verdict for §15.55: NOT READY — MULTIPLE BLOCKERS.** Four independent
blocker groups remain — trust (no verifier, no authoritative key source),
dependencies (no integrity anchors, two libraries absent), toolchain (bison
too old, pkg-config in the wrong slice) and the resulting unknown
authentication state. The readiness screen is red today, and now every red
cell names a fact that was actually measured.

---

## 15.57 — Overnight GTA VI Live Validation and Xbox GDK Progression

Mission: `§15.57 — Continuous Xbox GDK Compatibility, Runtime Debugging and Live Game
Validation`. Objective: get GTA VI to reach and display its main menu on the Mac.
This section records what was run, observed, diagnosed and fixed, with the evidence
class attached to every claim.

### 15.57.1 Recovery (mission §1)

| Fact | Value |
| --- | --- |
| Branch / HEAD | `main` / `6577efdf6adc16a284accd30e21d2694c9111464` (unchanged, same as §15.5x) |
| Stashes | 0 |
| Reset / clean / stash / checkout | **not run** — no destructive git action was taken |
| Interrupted §15.56 work | **preserved**, not restarted and not overwritten |
| Ordinary Wine removal | **left exactly as the interrupted session left it** (no Wine component was recreated) |
| Xbox GDK backend | **intact** (`Sources/NapoleonCore/Backends/XboxGDKBackend.swift`) |
| Game profile | `E97F3834-…`, `GTA VI`, backend `xboxGDK`, `/Volumes/Geonix/Games/GTA 6/game_scarlett_master.exe` — **unmodified** |
| Geonix | **mounted**: `/dev/disk5s1 on /Volumes/Geonix (apfs, local, journaled)` |

No game file was moved, renamed, deleted, patched or overwritten. No download was
made. The registered game path was not altered.

### 15.57.2 Configuration used (identical for every run below)

| Item | Value |
| --- | --- |
| Executable | `/Volumes/Geonix/Games/GTA 6/game_scarlett_master.exe`, 120,181,760 bytes |
| Title / build | `7952987A`, `1.0.2.1 (b99f876b74d4a77f…)`, Anaconda (Xbox Series X), RETAIL |
| VIctory checkout | `/Users/apple/Documents/VIctory-macOS-main` |
| `victory.exe` | release build, 102,285,312 bytes (rebuilt in place with `--features diagnostics`) |
| Wine | patched CrossOver `wine-11.0`, x86-64 Mach-O, via Rosetta 2 |
| D3DMetal | 4.0 beta 3 |
| Prefix | `target/wineprefix-play` (VIctory-owned, never re-initialized) |
| Presentation | title output 1280x720, windowed |
| Platform | Apple M1 Pro, macOS Tahoe 26.6.2, arm64 |

### 15.57.3 Attempts

Logs are kept under `/tmp/gta57/`, one file per run, none overwritten.

| # | Building change | Result | Stage |
| --- | --- | --- | --- |
| baseline | none | `int3` `+0x1dac734` after ~11 s | 4 (frames rendered, no licensing) |
| 02 | second checkout `VIctory-macOS-main` | `int3` `+0x1dac734`, same | 4 |
| 03 | **corrected package root** | **no exception**, alive > 4,000 frames | **5 (setup UI, pre-menu)** |
| 04 | + `VICTORY_KEYS` (no diagnostics) | ignored, same as 03 | 5 |
| 05 | + `VICTORY_DIAGNOSTICS=1` rebuild | keys still not delivered | 5 |
| 06 | scripted keys, `nohup` process group | keys not delivered | 5 |

### 15.57.4 Verified result

**VERIFIED — the title renders its real interface and stays alive.** Attempt 03/06
screenshots show the GTA VI setup screen `ACCOUNT PICKER (Y) / PLAYER (A)` in the
window titled `Americas`, at 29-30 fps, 13 draws/frame, growing to
`frame=4096 draws=26624 dispatches=2048` with **0 exceptions**. The frame counter
advances across captures, so the image is live, not a stale frame.

This is **stage 4-5, not stage 6**. The interactive main menu (the operator-verified
milestone in VIctory `RESEARCH.md` §13.1) needs the title to progress past this
setup screen, and on this host the title does not accept the input required to do so.

### 15.57.5 The fix that produced the progression (root cause was documented, the artifact had been lost)

VIctory `RESEARCH.md` §15.24 proved that the pre-menu `int3` at `image+0x1dac734`
is **not** a title or HLE logic fault: the title's own appx layout declares

```xml
<FileGroup SourcePath=".\..\..\packs\core_licenses\content\" DestinationPath="\pack\core_licenses\" Include="core_licenses_data.rpf" />
```

and `pack/core_licenses/core_licenses_data.rpf` was absent from the package root.
The documented correction (a symlink overlay at `/tmp/gta-root`) was **lost**,
because `/tmp` does not survive. Recreating it against the current Geonix install
reproduced the documented outcome exactly:

```
dstorage: file opened path="G:\\pack\\core_licenses\\core_licenses_data.rpf"
```

and the run no longer traps. The overlay contains **only symlinks**; the 13,536-byte
original is untouched (SHA-256 `6ca2574a…e93751`, mtime unchanged 2025-11-22 23:49).

**This is the reusable health check for this configuration:** if a run traps at
`+0x1dac734`, the `core_licenses` symlink is missing from the package root.

### 15.57.6 Blocker (reproducible, and the reason the mission target was not reached)

**Input does not reach the title on this host.** Evidence:

- OS keyboard events were delivered (the `wine` app is frontmost,
  `AXIsProcessTrusted=true`), and the screen did not change;
- VIctory's own scripted path `VICTORY_KEYS` / `VICTORY_KEYS_FILE` did not take
  effect either, and the `a key was asked for` trace was never emitted;
- the title never requests the input object: the second-process candidate
  (`0x1b8`, which VIctory `RESEARCH.md` §6 records as gating this assert) is still
  reported `E_NOTIMPL` by this VIctory build.

An unattended path to the menu therefore **does not currently exist on this machine**.
Reaching the menu needs a human at the keyboard (as the operator did in §13.1), or
the `0x1b8` virtual-input implementation in VIctory.

**Correction to the recorded offset.** VIctory `RESEARCH.md` records the post-Start
trap at `image+0x29defb1`. VIctory maps the image itself
(`victory-image-b99f876b74d4a77f.dll`), so this session reports image offsets
relative to the image base. An earlier reading of `+0x1dac734` must not be compared
with `+0x29defb1` as if they shared a base: they are **not shown to be different
sites**. `RESEARCH.md` §15.30/§15.37 has the Start sequence; this session did not
verifiably pass the setup screens, so it makes **no claim** about which of the two
trapped.

### 15.57.7 Experiments performed and outcome

| Experiment | Hypothesis | Outcome |
| --- | --- | --- |
| Same binary, other checkout | The two VIctory lineages differ | **REJECTED** — both trap identically |
| Recreate the package-root symlink for `core_licenses` | The §15.24 data-layout fault is still the blocker | **CONFIRMED — the run stops trapping** |
| `VICTORY_KEYS` without diagnostics | Scripted keys need no special build | **REJECTED** — the flag is inert without the feature |
| `VICTORY_DIAGNOSTICS=1` then `VICTORY_KEYS` | Scripted keys then reach the title | **REJECTED** — no key trace, screen unchanged |
| `VICTORY_KEYS_FILE` line injection | Polled keys reach the title | **REJECTED** — no key trace |
| Two VIctory trees built at once | A second build corrupts the first binary | **REJECTED** — sizes distinct (102,285,312 vs 97,069,568) both before and after |

No PowerShell-level or memory-write experiment was attempted, so no GPU heap slot,
descriptor index or unknown address was written.

### 15.57.8 Graphics (verified vs hypothesis)

- **VERIFIED:** frames are presented and read back on the host (29-30 fps, 13
  draws/frame, 26,624 draws by frame 4096); the window shows the title's own text
  and button glyphs, not a placeholder.
- **VERIFIED:** `victory_gpu::pipeline` still logs `shader does not translate …
  not a DXBC container` for a subset of stages, so some draws are dropped. This
  affects content, not the ability to present a frame.
- **UNKNOWN:** the UI-scaling question recorded in §13.2. No scaling setting was
  changed by this session.

### 15.57.9 Xbox GDK progress

- `NapoleonCLI gdk status` runs against the live machine and reports the checkout,
  the patched Wine, D3DMetal 4.0b3, `victory.exe`, the prefix and Rosetta 2 as
  **detected**, and states explicitly that ordinary Wine is not managed by Napoleon.
- The GDK launch contract in `XboxGDKBackend` is what produced every run above, so
  the backend path is exercised, not inferred.
- The returned output is a **detection report**. It says what was found on disk; it
  does not demonstrate title compatibility, and no complete-API claim is made.

### 15.57.10 Safety confirmations

- `git reset`, `git clean`, `git stash`, destructive checkout: **not run**.
- Commits and pushes: **none**.
- Game files: **not modified** (read-only access; the only write is the symlink
  overlay under `/tmp`, which points at them).
- Game path in the profile: **unchanged**.
- VIctory: one in-place rebuild of `victory.exe` with the `diagnostics` feature that
  the project itself gates behind `VICTORY_DIAGNOSTICS=1`; no source was edited.
- Instances: **one at a time**; every run was confirmed stopped (`pgrep` empty, no
  window list entries) before the next one started.
- `Scripts/run_safe_tests.sh`: **not run** in this session; the suite state is
  unchanged from §15.56 and its allowlist still needs the Wine-only cases removed.

### 15.57.11 Highest-priority next mission

Implement `0x1b8` (the input object) in VIctory so scripted keys reach the title,
then replay this exact configuration with `VICTORY_KEYS` to reach Start and
confirm whether the post-Start trap is the same site.
This is the only remaining automated route to the menu.

---

## §15.59 — Complete Architecture Restoration, Runtime Engineering, VIctory Integration, GTA VI Launch, and Xbox Controller Gameplay

**Session date:** 2026-12-08 (UTC). All log timestamps below are UTC; screen captures
are local time (UTC+5:30).

**Host:** Apple M1 Pro, 16 GB, macOS Tahoe 26.6.2, arm64. Rosetta 2 is installed and
functional (`arch -x86_64 /usr/bin/true` exits 0; `/usr/libexec/rosetta` exists).

**Repository:** `main` at `6577efdf6adc16a284accd30e21d2694c9111464`, with the user
uncommitted changes preserved. Nothing was reset, cleaned, stashed, checked out
destructively, committed or pushed.

**Mission status: NOT COMPLETE.** The title is launched through Napoleon Play, it
renders, and its profile/account screen accepts input. The story-mode loading path
then stops at title-side `int3` consistency checks, so the main menu, a playable
Jason, and controller-driven gameplay were **not** reached. The Xbox controller is
paired but not connected, so controller stages 1-6 are all unverified in this session.
No keyboard/mouse result is presented as controller verification.

### 15.59.1 What this section answers

| Question | Answer |
|---|---|
| Does Napoleon Play start GTA VI? | **VERIFIED**, repeatedly, through `AppState.launch` → `ExecutionManager` → `XboxGDKBackend` → `tools/macos/victory.sh run --execute`. No direct VIctory launch was used for any claim. |
| Does the title render? | **VERIFIED.** The profile/account screen renders at 30 fps, 33.3 ms/frame, 13 draws/frame; the story loading art renders at 10-12 draws/frame. |
| Is the title interactive? | **VERIFIED for the profile screen**: scripted pad `A` (Enter) advances it to story-mode loading. `Y`, `X`, `Escape` and the D-pad did not change that screen. |
| Is the actual main menu reached? | **NOT VERIFIED.** The screen reached is the pre-game profile/account picker (`ACCOUNT PICKER (Y)  PLAYER (A)`). Pressing `A` starts story-mode loading, not a menu with Story/Online/Settings, and the load traps before any such menu was observed. |
| Is Jason playable? | **NOT VERIFIED.** Jason appears only as loading artwork. |
| Is the Xbox controller controlling the game? | **NOT VERIFIED.** The controller is paired (`14:CB:65:F2:BE:05`) but not connected; `GCController.controllers()` reports zero devices. |

Definitions used in this section: *rendered* means the title presented non-black
frames; *interactive* means the title reacted to an input by changing state;
*menu* means the title main menu with its options, not a splash, loading art, or
the profile picker. The profile picker is interactive but is not counted as the menu.

### 15.59.2 Confirmed bug and the code fix applied this session

#### (A) An explicitly chosen Xbox GDK backend was vetoed by the catalogue heuristic

**Symptom.** Pressing Play for the saved GTA VI profile failed with:

```text
Failed — Backend VIctory — Xbox GDK (experimental) cannot launch this executable.
```

**Root cause.** `ExecutionManager.launch()` refused an explicitly requested backend
when `backend.canLaunch(request.file)` was false. `XboxGDKBackend.canLaunch` requires
console/GDK import markers in the PE image; the GTA VI executable carries none, even
though VIctory runs it. The marker test is a **discovery heuristic**, not a launch
gate.

**Fix.** The veto was removed from `ExecutionManager.launch()`
(`Sources/NapoleonCore/Execution/ExecutionManager.swift` lines 198-205). The backend
still re-validates the image at the point of launch, where a real refusal is recorded
with a real reason. Discovery (`availableBackends(for:)`) still uses `canLaunch`.

**Regression test.**
`NapoleonTests.ExecutionBarrierTests/testAnExplicitBackendIsNotVetoedByTheCatalogueHeuristic`
asserts that an explicit backend whose `canLaunchOverride` is false is still launched
exactly once (`launchCount == 1`).

#### (B) Rosetta 2 was reported missing although it is installed

**Symptom.** The Runtime Manager and Library showed "Rosetta 2 is not installed.
Every x86-64 component of the GDK stack needs it." on a host where Rosetta works.

**Root cause.** `AppState.bootstrapRuntimes()` and `refreshRuntimes()` read
`RuntimeManager.rosettaAvailable` but never triggered detection. The property keeps its
`false` default until `detectAll()` runs. `RuntimeManager.detectAll()` is the heavier
Wine/GPTK sweep, so the GUI never obtained the Rosetta fact before displaying it.

**Fix.** A narrow, synchronous detection entry point now exists:

```swift
// Sources/NapoleonCore/Runtime/RuntimeManager.swift:176
@discardableResult
public func detectRosetta() -> Bool {
    rosettaAvailable = RosettaDetector.isRosettaAvailable()
    return rosettaAvailable
}
```

Both GUI paths call it (`Sources/Napoleon/App/AppState.swift:94` and `:177`). This is a
pure filesystem check (`/usr/libexec/rosetta`), not a substitute for full runtime
detection.

**Status.** Build-verified (release app bundle rebuilt); runtime verification of the
corrected warning requires the next app relaunch and is therefore still pending.

#### (C) The §6 readiness/refresh guarantees remain intact

No regression was introduced in the earlier barrier work:

- `ExecutionManager.prepare()` is the single awaitable barrier
  (`ExecutionManager.swift:106-132`); concurrent callers share one `initialization`
  task, there is no sleep, and readiness is never inferred from a process.
- `ExecutionManager.launch()` calls `await prepare()` itself (`:183-187`), so the
  execution boundary is safe even if a caller forgets.
- `GameLaunchService.launch()` calls `await execution.prepare()` before building the
  plan (`Sources/NapoleonCore/Library/GameLaunch.swift:64-76`).
- `AppState.launch()` awaits `execution.prepare()` before reading readiness
  (`Sources/Napoleon/App/AppState.swift:439-443`).
- `GameCommandRunner.backendInfos()` awaits `execution.prepare()`
  (`Sources/NapoleonCore/Library/GameCommandRunner.swift:278-280`).
- The catalogue is built once in `ExecutionManager.makeCatalogue()`; backends are
  refreshed only inside initialization and explicit refresh.

These are covered by `ExecutionBarrierTests` (six cases), including
`testConcurrentPrepareRunsDetectionExactlyOnce`,
`testReadinessIsIdleUntilPrepareIsAwaited`, and
`testPrepareAfterReadyDoesNotRefreshAgain`.

### 15.59.3 End-to-end path that was exercised

```text
User presses Play in Napoleon
        |
        v
AppState.launch(title, backendID: "victory-xbox")
        |  await execution.prepare()             (barrier)
        v
ExecutionManager.launch(LaunchRequest)
        |  prepare() again (idempotent)           (§6D)
        |  backend readiness checked in catalogue
        |  resolveSelection -> .xboxGDK
        v
XboxGDKBackend.launch(request, selection)
        |  VIctory installation validated
        |  dry-run: victory.exe run <exe>  (94 HLE, 421 host, 72 title, 0 missing)
        |  package root: symlink-only overlay (no game file touched)
        v
tools/macos/victory.sh run --execute "GTA 6/game_scarlett_master.exe"
        |
        v
Wine (CrossOver 11.0) + Rosetta 2 + D3DMetal
        |
        v
GTA VI (Series 1.0.2.1, b99f876b...)
        |
        +--> profile/account picker  (rendered, accepts A)
        +--> story-mode loading art  (rendered, Lucia then Jason)
        +--> title int3 checks       (loading does not complete)
```

VIctory remained the user checkout at `~/Documents/VIctory-macOS-main`; its binary
timestamp is 2026-12-03 01:37 and was **not rebuilt** in this session.

### 15.59.4 Launch attempts in this session

Every attempt below used Napoleon Play. The session directory is under
`~/Library/Application Support/Napoleon/Logs/`. `A` means the scripted pad `A`
(`Enter` through `VICTORY_KEYS_FILE`); it is a diagnostic input path, not a controller.

| # | Session (UTC) | Configuration | What happened |
|---|---|---|---|
| 1 | `11-39-13` (B3B85FCC) | first launch of the session | trapped at `+0x1dac734`, the package-root/licence consistency check, before the picker. |
| 2 | `11-41-14` (85CF46A7) | package-root overlay re-checked | no `int3` recorded; session ended during setup probing. |
| 3 | `11-48-53` (55030EF9) | Play → picker → `A` | profile picker rendered; `A` started loading; artwork; trap `+0x29defb1` at 11:52:26. |
| 4 | `11-57-10` (B0EF07EC) | repeat, same inputs | picker rendered; `A`; artwork; trap `+0x29defb1` at 12:00:30. Reproduces attempt 3. |
| 5 | `12-06-42` (75EFF907) | picker input probes | `Y`, `X`, `Escape` produced no state change; no trap; session stopped for the next experiment. |
| 6 | `12-10-42` (8AD8AA23) | `VICTORY_STEP_OVER=0x29defb1` | 12:14:09 stepped over `+0x29defb1`; loading art advanced; next trap `+0x2afc8b0` unhandled. |
| 7 | `12-15-40` (B2D6A8AB) | windowed then AX fullscreen | picker at 1512x949; the fullscreen frame showed the same footer and no hidden menu; no trap; session stopped. |
| 8 | `12-19-52` (A944C175) | `VICTORY_STEP_OVER=0x29defb1,0x2afc8b0` | 12:22:57 `+0x29defb1` n=1; 12:23:00 `+0x2afc8b0`; 12:23:10 `+0x29defb1` n=2; then unhandled `+0x29df437`; frames: black → Lucia art → Jason art. |

Attempts 3, 4, 6 and 8 each reached the picker after roughly 110 s from Play and
showed the same window title format:

```text
Americas | VIctory 30 fps 33.3 ms/frame 13 draws/frame
```

During loading the draw count fell to 3 (black), then 10-12 (artwork), always at
30 fps. Sound, if any, was not used as evidence.

### 15.59.5 The title-side stop: what is verified and what is hypothesis

#### `image+0x29defb1`

The instruction sequence in `game_scarlett_master.exe` is:

```asm
29defa1  e8 fa f7 ff ff      call 0x29de7a0
29defa6  8b 07               mov  eax, [rdi]
29defa8  f7 d0               not  eax
29defaa  a9 ff ff 3f 00      test eax, 0x3fffff
29defaf  75 01               jne  0x29defb2
29defb1  cc                  int3
```

The called routine returns `0x003fffff` when its table lookup misses. The guard
therefore breaks exactly when the lookup returned the invalid sentinel. Stepping over
the `int3` continues into the title error-report path and lets the loading sequence
proceed to the next check.

VIctory prior research (the halfwave50 checkout `RESEARCH.md`, §1 and §15) identifies
this guard as a **ScriptStore handle lookup consistency check**: the map was not empty
(`used=1`, sole key `0xb407af85`) while the cached current ID was `0x27eb33d7`, which
was absent. That identification is **accepted as prior evidence, not re-derived here**.
This session verified the instruction shape, the `0x003fffff` sentinel, and that the
trap is deliberate.

Classification:

- **VERIFIED:** the trap is title code, not HLE; it fires on the sentinel from the
  lookup; `VICTORY_STEP_OVER` can step over it and execution continues.
- **ACCEPTED:** the lookup is the ScriptStore ID→handle map and the miss is a
  current-ID/registration mismatch.
- **HYPOTHESIS:** the mismatch is caused by the story-mode script registration
  lifecycle not completing under this HLE/runtime configuration. Bypassing the check
  does not repair the registry state; it only exposes the next check.
- **REJECTED:** a pool-allocator trap. `VICTORY_STEP_OVER=pool` produced no step-over
  log, and the bytes behind the `int3` are not a pool-shape `xor reg,reg`.
- **REJECTED:** window cropping as the reason no menu is visible. At 1512x949 the
  same screen was larger, not more complete.

#### `image+0x2afc8b0`

```asm
2afc8a8  81 fa 23 2b b2 31   cmp edx, 0x31b22b23
2afc8ae  75 01               jne 0x2afc8b1
2afc8b0  cc                  int3
```

This guard fires when a specific 32-bit ID equals `0x31b22b23`. With
`VICTORY_STEP_OVER` listing it, execution continued and the loading art advanced from
Lucia to Jason. The meaning of `0x31b22b23` is **UNKNOWN**; no claim is made that it is
the same ScriptStore problem.

#### `image+0x29df437`

After the second `+0x29defb1` step-over the process died at `+0x29df437` (also a
deliberate breakpoint). It was not stepped over, because the run had already shown
that each bypass moves the failure to another consistency check rather than reaching
a menu. Its code was not analysed and its meaning is **UNKNOWN**.

### 15.59.6 Input evidence

`VICTORY_KEYS_FILE=/tmp/gta/keys.txt` is read by VIctory GameInput and each new,
newline-terminated line is pressed once. The log records:

```text
2026-12-08T12:12:42.849961Z  INFO victory_hle::modules::gameinput:
  a key was asked for (VICTORY_KEYS_FILE) key=Enter
```

That `A` press changed the picker to a black loading screen (3 draws/frame). Earlier
`Y` presses were also consumed by the HLE (logged) but did not change the picker; `X`
and `Escape` likewise produced no visible state change. The conclusion is limited to
this: **scripted pad input reaches the title and `A` is accepted at the profile
screen.** It says nothing about the controller pipeline.

### 15.59.7 Xbox controller pipeline: six stages, all still open

`swift run -c release NapoleonCLI controller` on 2026-12-08 printed:

```text
Controller pipeline stops at: macos detects a controller (unavailable).
[Unavailable] macOS detects a controller
  macOS reports no game controller. Pair and power on an Xbox Wireless Controller,
  then check again.
[Unavailable] Napoleon discovers the device
  Napoleon has not observed a device. Observation is active.
[Unavailable] Ownership is established
  Ownership needs a device first.
[Unverified] The runtime receives input
  Not verified. Napoleon has no evidence yet that the VIctory runtime received a pad
  reading for this title.
[Unverified] A Windows-side interface exists
  Not verified. VIctory HLE ships a GameInput module backed by XInput, but no reading
  from this Mac has been observed crossing into Windows-side XInput.
[Unverified] The title reacts to input
  Not verified. No title reaction to a controller input has been recorded.
```

`system_profiler SPBluetoothDataType` lists `Xbox Wireless Controller`
(`14:CB:65:F2:BE:05`, `Minor Type: Gamepad`) but no live connection; an earlier
`IOHIDDeviceOpen` attempt returned `-536870186`. The controller was not connected
during any launch in this session, so no controller event can be claimed in the game.
The controller is the intended gameplay device; the scripted `A` above is only a
title-side diagnostic and is explicitly **not** offered as controller verification.

### 15.59.8 Build and test evidence

| Step | Command | Result |
|---|---|---|
| Debug/test build | `swift build --build-tests` | `Build complete! (8.26 secs)` |
| Safe suite | `Scripts/run_safe_tests.sh` | **198 tests, 0 failures**, 6.486 s (2026-12-08 17:55 local) |
| Release build | `swift build -c release` | `Build complete! (19.60 secs)` |
| App bundle | `bash Scripts/build_app.sh` | built and ad-hoc signed; `build/Napoleon.app/Contents/MacOS/Napoleon` 5,364,048 bytes |

The suite is the allowlisted set in `Scripts/safe-tests.txt`; no bare `swift test`,
no `--skip`, and no `testReal*` was run. The Rosetta fix is in the rebuilt bundle;
the currently running Napoleon process predates it, so its UI was not re-checked.

### 15.59.9 Reproducible commands

```sh
# Build and verify
cd ~/Documents/Sanketh/Napoleon
swift build --build-tests
Scripts/run_safe_tests.sh
swift build -c release
bash Scripts/build_app.sh

# What the GUI is configured to use
defaults read com.sanketh.napoleon napoleon.victoryPath
# -> ~/Documents/VIctory-macOS-main

# Launch through Napoleon (no direct victory.exe Play)
open build/Napoleon.app
/tmp/gta/ax/axclick <napoleon-pid> Library
/tmp/gta/ax/axpress2 <napoleon-pid> Play

# Diagnostics used for the title traps (revert after use)
launchctl setenv VICTORY_KEYS_FILE /tmp/gta/keys.txt
launchctl setenv VICTORY_STEP_OVER 0x29defb1,0x2afc8b0
# revert:
launchctl unsetenv VICTORY_STEP_OVER
launchctl unsetenv VICTORY_KEYS_FILE

# Controller stages
swift run -c release NapoleonCLI controller

# Evidence
ls -td ~/Library/Application\ Support/Napoleon/Logs/GTA\ VI-* | head
grep -E "stepped over|unhandled exception|asked for" <session>/stderr.log
```

The package-root overlay is a **symlink-only** mirror of the game directory; it
contains no copied game data. The game executable and all game files were read-only
throughout. `/tmp` overlays do not survive a reboot and are rebuilt when needed.

### 15.59.10 Checklist required by the mission

| # | Requirement | Status |
|---|---|---|
| 1 | Napoleon builds | **DONE** (debug, release, app bundle) |
| 2 | Safe tests pass | **DONE** (198/198) |
| 3 | VIctory is detected | **DONE** (Runtime Manager AVAILABLE; dry run binds 94 HLE / 421 host / 72 title, 0 missing) |
| 4 | Xbox GDK backend initializes | **DONE** (execution catalogue reaches ready; Play accepted) |
| 5 | Saved GTA VI profile resolves | **DONE** (`napoleon.victoryPath` -> `~/Documents/VIctory-macOS-main`) |
| 6 | The game launches through Napoleon Play | **DONE** (sessions 3, 4, 6, 8; no direct launch used for claims) |
| 7 | The title renders | **DONE** (30 fps; picker 13 draws/frame; art 10-12) |
| 8 | The interactive main menu | **UNVERIFIED** (profile picker is interactive; no menu with options was observed) |
| 9 | Controller navigates the menu | **UNVERIFIED** (controller not connected) |
| 10 | Jason is reached | **UNVERIFIED** (Jason loading art only) |
| 11 | Jason is controllable | **UNVERIFIED** |

### 15.59.11 Honest status by report category

- **Investigated:** the Play refusal, Rosetta reporting, the readiness barrier, the
  post-`A` loading path, the three title `int3` sites, fullscreen vs windowed layout,
  and controller stage reporting.
- **Implemented:** explicit-backend launch fix (`ExecutionManager.swift:198-205`);
  Rosetta detection entry point (`RuntimeManager.swift:176`) and its two GUI call
  sites (`AppState.swift:94`, `:177`).
- **Build-verified:** debug/test build, release build, and app bundle.
- **Test-verified:** 198 allowlisted tests, 0 failures, including the explicit-backend
  regression test and the six barrier tests.
- **Runtime-verified:** VIctory detection, Wine/Rosetta/D3DMetal start, profile
  resolution, and process launch through Napoleon Play.
- **Launch-verified:** four Play launches reached a rendered title screen this session
  (sessions 3, 4, 6, 8); two more probed the picker without a trap (5, 7).
- **Rendering-verified:** the profile screen, black loading frames, and Lucia/Jason
  loading art were captured live at 30 fps.
- **Menu-verified:** **NO.**
- **Controller-verified:** **NO.**
- **Jason-verified:** **NO** (artwork only).
- **Gameplay-verified:** **NO.**
- **Unverified:** main menu, controller stages, Jason, gameplay, and the meaning of
  `0x31b22b23` / `0x29df437`.

### 15.59.12 Remaining work, in order

1. Repair the ScriptStore current-ID/registration path (or the HLE behavior it
   depends on) so `+0x29defb1` does not fire. `VICTORY_STEP_OVER` is a diagnostic,
   not a fix, and must not be shipped as one.
2. Re-run through Napoleon Play and confirm the menu this time, with a rendered menu
   frame and an accepted menu input.
3. Connect the Xbox Wireless Controller (it is paired but not connected) and
   investigate the `-536870186` open failure; then repeat the six-stage check until
   every stage has evidence.
4. Only after 1-3, verify Jason and actual controller-driven gameplay.

### 15.59.13 Safeguards observed

- `git reset`, `git clean`, `git stash`, destructive checkout: **not run**.
- Commits and pushes: **none**.
- Game files: **not modified** (read-only; only the `/tmp` symlink overlay).
- Game path, saved profile, VIctory source, D3DMetal and Wine prefix: **unchanged**.
- VIctory binary: **not rebuilt** in this session.
- Only environment diagnostics were set through `launchctl setenv`
  (`VICTORY_KEYS_FILE`, `VICTORY_STEP_OVER`); the revert commands are in 15.59.9.

### 15.59.14 Provenance

Pre-append file: **211,718 bytes**, **2,938 lines**, SHA-256
`619433fb7453a1e7d58569f13da3c08590726e5fae47f062ed3bc1979175d81a`.
This section is appended after line 2,938; no earlier byte was edited.

### 15.59.15 Later run: stepping over the third check yields a stable stall, not a menu

After the provenance note above was written, one more Play launch was made. It used
the rebuilt app bundle (`build/Napoleon.app`, built 17:55 local) and all three known
title checks in `VICTORY_STEP_OVER`.

| Field | Value |
|---|---|
| Session | `GTA VI-2026-12-08T12-31-13Z-312DDB46` |
| Napoleon launch | 18:01:13 local (12:31:13Z) |
| Step list | `0x29defb1,0x2afc8b0,0x29df437` |
| Input | picker `A` (Enter) at 12:33:10Z |
| `+0x29defb1` | stepped at 12:34:40.746Z (n=1) |
| `+0x2afc8b0` | stepped at 12:34:43.787Z |
| `+0x29defb1` | stepped at 12:34:54.034Z (n=2) |
| `+0x29df437` | stepped at 12:34:56.193Z |
| After that | **no crash**; process alive for more than ten minutes |
| Frame state | 30 fps, 33.3-33.5 ms/frame, 10-11 draws/frame, Lucia loading art |
| Further input | `Enter`, `Escape`, `Y`, `Down`, `Right`, `X` all consumed by the HLE at 12:38:37Z; no visual or state change |

This differs from the previous run: there the same third check was **not** stepped
over and the process died. Here the process survived, which proves that the skip
removes the crash but does not repair whatever the check was guarding. The renderer
keeps drawing a static frame and the HLE keeps consuming input, but the title does
not transition. It is a stalled loading screen, not a menu.

Classification:

- **VERIFIED:** with all three checks skipped, GTA VI remains alive and renders
  continuously in a non-interactive loading state.
- **REJECTED:** "skipping `+0x29df437` lets the load complete". It does not.
- **HYPOTHESIS:** the loading sequence is waiting on the same script/registry state
  that the three guards check. Bypassing the guards only prevents the diagnostic
  break; it cannot create the missing registry entries.
- **Menu status:** still **UNVERIFIED**.

#### Rosetta fix verified live

The same app build was used for this run. In Diagnostics, the Native macOS execution
card now reads "Launches Mach-O executables and .app bundles directly on Apple
Silicon. Rosetta 2 is installed for Intel binaries." and the former "Rosetta 2 is not
installed" warning is absent. This is the runtime confirmation of the fix in
15.59.2(B), on this host, after the rebuild.

#### Updated provenance

The first version of 15.59 ended at 231,787 bytes / 3,340 lines with SHA-256
`e048c5d971b4ba57f9c4f41243790682172a9b2ec2d0e15054a53e6411076c0a`. The bytes
before it still hash to `619433fb7453a1e7d58569f13da3c08590726e5fae47f062ed3bc1979175d81a`
at offset 211,718.

## §15.61 — The Resumed ScriptStore Investigation: A Different Break, and the Same Wall

Resumed the interrupted §15.60 diagnosis. This pass did not converge on a fix. It
resolved part of the §15.60 question, ruled out the hypotheses it was carrying, and
found a **different** invalid-handle break on the way into the front end. Everything
below is what the logs and the images actually showed; nothing is inferred from an
assert alone.

### 15.61.1 What actually launched

Napoleon's Play action is `AppState.launch` → `execution.launch` → the Xbox GDK
backend, which resolves Wine at `<checkout>/target/wine-cx/bin/wine`, runs the
dry-run, then executes `<checkout>/tools/macos/victory.sh run --execute <title>`
with Napoleon's own environment. Every figure below comes from Napoleon's own
launch (`Logs/GTA VI-2026-12-09T14-1*`), not from a hand-started process.

### 15.61.2 The §15.60 hypothesis is ruled out, and the real key is known

§15.60 suspected the assert at title RVA `0x29defb1` was asking the ScriptStore
for `joaat("main")` = `0x27eb33d7` while the store held only `0xb407af85`.
Disassembling the function that holds that call changed the picture:

- `0x29de7a0` is not a store lookup at all. It computes a *mode* handle: it calls
  `0x2afeea0`, which calls `0x938930` (`lea rax,[rcx+0xc8]; ret`) on the object at
  RVA `0xaae3b70` and, when that word is non-zero, copies it to the current-mode
  cache at RVA `0x697ee34`. It then runs one map lookup on the ScriptStore and
  falls back to `0x003fffff` on a miss.
- The caller at `0x29defa1` does `mov eax,[rdi]; not eax; test eax,0x3fffff;
  jne ok; int3`. `not(x) & 0x3fffff == 0` is true only for `x == 0x003fffff`,
  so the assert fires exactly when the mode handle is the miss sentinel.
- Therefore the key the failing lookup asks for is **whatever the mode manager
  reports**, and the ScriptStore entry `0xb407af85` is irrelevant to it — it is a
  tracked content id, not a mode name. `0x27eb33d7` is only the initial value of
  the cache.

So the §15.60 framing ("wrong key: `main` versus `Story000`") is **rejected**. The
open question is now "why does the mode manager return `0x003fffff` at the moment
the front end asks for it", i.e. why the cached mode id was still zero.

### 15.61.3 A different break catches the load before the old one

A launch with the historical skip list (`VICTORY_STEP_OVER=0x29defb1,0x2afc8b0,
`0x29df437`) no longer reached the old assert. It died 11 s in, at frame 128, with

- `VIctory: unhandled exception 0x80000003 at victory-image-b99f876b74d4a77f.dll+0x1dac734`
- title crash log: `Game State: Game Init`, `Frame: 0`, `Script: Current script
  program: 0x0, running script threads: 0`.

The frame at `0x1dac734` is a third invalid-handle check, in the same idiom:

- `lea rdx,[rip+0x4554ac8]` -> RVA `0x63011dc` (a printable guard string),
  `call 0x1d5ec00` returns a byte, `test al,al; je 0x1dac735`;
- `mov rcx,[rip+0x6153dec]` -> RVA `0x7f00510`,
  `call 0x1d77d90` again, `test al,al; jne 0x1dac735; int3`.

`0x1d77d90` re-reads the same determination value and returns whether it changed.
So the second break is the same shape as the first: a status read the title
expects to move on this pass, has not moved. The `0x461e92af`, `0x20789eeb`,
`0xe8046e9f` result hashes it branches on have no printable preimage in the title
image (joaat scan of every string 4 to 64 characters), so they are not script
function names and the site is not the "align to ground" family.

### 15.61.4 What is now known about the ordering (verified by disassembly)

- The content pipeline exists and is static but unreachable: dispatcher
  `0x5bdbc20` (`[rcx+0x30]==1`, vtable `+8`, states 6/5/4 -> `0x1dd66a0`,
  `0x2f59090`, `0x2f59070`) has no static caller; the updater `0x1dd66a0` clears
  `[rdx+0x10]` to `0xffffffff` and tails into completion `0x2f591b0` only when
  `[rdi+0x131]==1`.
- The descriptors that would arm it live in managers the title never builds in
  this run (Ponton: the title ships no `.ysc` at all — `script.rpf` has zero
  `function.`/`aligned` strings and the image's string block has no script
  function names).
- `0x5ae8980` reads the store through vtable `+0x10` (`0x1d3d110`, read-only
  lookup) and hardcodes `{type 3, hash 0xb407af85}`; it never inserts.
- `0x2994200` (vtable `+0xe0`) is the only insert path and has indirect callers
  only; nothing in this run reached it.

Conclusion: the title stalls during `Game Init` *before* the front end. The
ScriptStore assert of §15.59/§15.60 is downstream of this stall, not its cause.

### 15.61.5 Setup hazard found and removed

Earlier in this pass Napoleon's *compatibility validation* was being poisoned by
a stray `WINE=/tmp/gta/wine-wrap.sh` in the app's environment, which made every
Play fail with "no Wine at /tmp/gta/wine-wrap.sh". Napoleon uses
`target/wine-cx/bin/wine` and never reads `WINE`. The app was relaunched with a
clean environment; Play then launched VIctory directly. Do not export `WINE` for
diagnostics.

### 15.61.6 Diagnostics binary

`target/x86_64-pc-windows-gnullvm/release/victory.exe` was a release build
(`probe call site diagnostics=false`, no probe strings). The diagnostics build at
`target/x86_64-pc-windows-gnullvm/diag/victory.exe` carries the ScriptStore hooks,
but Napoleon resolves only the release path. The release binary was backed up to
`/tmp/gta/victory-release-1209.exe` and the diagnostics build was copied into its
place for one comparison run. The run reproduced the release result exactly (same
`Game Init`, frame 128, `0x1dac734`), so the two builds behave identically on this
stall and **the release binary must be restored** before handing the checkout back.

### 15.61.7 Classification

| Item | Status | Evidence |
| --- | --- | --- |
| `image+0x29defb1` explained | **YES** | mode-handle miss sentinel, §15.61.2 |
| `image+0x29defb1` fixed | **NO** | still fires when the mode manager is empty |
| Root cause of the stall | **NOT FOUND** | new break at `+0x1dac734`, §15.61.3 |
| Code changed | **NO** | 52 pre-existing entries untouched |
| Controllers tested in game | **NO** | gameplay unreachable |
| Milestone | **8 / 11** — process alive, rendering, non-interactive |

### 15.61.8 Next step (unchanged in shape, narrower in scope)

Trace why the mode manager at RVA `0xaae3b70` has an empty `+0xc8` word when the
front end reads it, and why the determination value behind `0x1d77d90` does not
change on the pass that checks it. Both are reads of state the title expects a
system module to have written; both need the same missing platform step, which is
the actual blocker for reaching a menu.
