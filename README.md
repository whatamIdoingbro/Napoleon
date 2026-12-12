# Napoleon

A native macOS game launcher with a real execution engine, engineered for
**Apple M1 Pro · 16 GB unified memory · ARM64 · macOS Tahoe**.

Swift 6 · SwiftUI · SwiftPM · strictly native ARM64 · zero third-party dependencies.

---

## Execution architecture (v2)

```
NapoleonCore/
├── Execution/
│   ├── ExecutionManager.swift   # validate → launch → verify → monitor → record
│   ├── RunningGame.swift        # per-session process tracking, exit codes, logs
│   ├── ProcessMonitor.swift     # real CPU/memory sampling via proc_pid_rusage
│   ├── LaunchHistory.swift      # persisted JSON history + exportable reports
│   ├── OutputCapture.swift      # bounded stdout/stderr capture flushed to disk
│   ├── ShellRunner.swift        # bounded auxiliary commands (wine --version, wineboot)
│   └── ExecutionModels.swift    # requests, errors, statuses
├── Backends/
│   ├── LaunchBackend.swift      # backend protocol + graceful/tree terminator
│   ├── NativeMacBackend.swift   # Mach-O + .app bundles (NSWorkspace), verified
│   ├── WineBackend.swift        # real Wine execution for genuine Windows PC games
│   ├── GamePortingToolkitBackend.swift  # GPTK/D3DMetal path-based detection
│   └── XboxGDKBackend.swift     # experimental Xbox GDK via external VIctory (subprocess)
├── VIctory/
│   ├── VIctoryRuntimeManager.swift # discovery + component validation (read-only)
│   └── VIctoryRuntime.swift     # models, launch-stage parser (real VIctory output)
├── Runtime/
│   ├── RuntimeManager.swift     # Wine/GPTK/Rosetta detection & validation
│   ├── RuntimeEnvironment.swift # centralized child-process env builder (WINEPREFIX, PATH)
│   ├── WinePrefixManager.swift  # isolated prefixes under Application Support
│   └── NapoleonRuntime/         # Phase 1 managed-runtime store contract (UI-free)
```

### Backends

| Backend | Status | Notes |
|---|---|---|
| **Native macOS** | Ready | Mach-O executables and `.app` bundles; verified process creation, pid tracking, stdout/stderr capture, exit codes, graceful stop (SIGINT→SIGTERM→SIGKILL), duplicate-launch prevention. |
| **Wine** | Ready *if and only if* a Wine installation is detected, validated by actually executing `wine --version`, its runtime layout (bin/lib/share/wineserver) is complete, and Rosetta 2 is installed when the binary is x86-64 | Genuine Windows PC executables only. Xbox GDK console executables are refused at the compatibility layer **and** again at the backend. Isolated prefixes are created automatically under `Application Support/Napoleon/WinePrefixes/`. Detects the Whisky shared runtime at `~/Library/Application Support/com.isaacmarovitz.Whisky/Libraries/Wine` plus Homebrew/CrossOver/app-bundle layouts and a user-configured path. **Verified on this machine** with Whisky Wine 7.7 (x86-64 under Rosetta): prefix creation and `wine64 cmd /c echo` succeed. |
| **Game Porting Toolkit** | Ready *iff* a GPTK tree with its Wine binary is detected; D3DMetal availability is reported from detected component files | Path-based detection incl. Homebrew Cellar + a user-configurable root. Napoleon never downloads Apple's proprietary runtime. |
| **VIctory — Xbox GDK (experimental)** | Ready *iff* the external VIctory project (github.com/halfwave50/VIctory-macOS, GPL-3.0) is installed and its whole stack validates: patched CrossOver Wine (`.victory-patches` stamp), D3DMetal.framework, built `victory.exe` at the path its own script resolves (x86-64 PE), a Wine prefix, and Rosetta 2 | Console-marked GDK executables **only** (the mirror image of the Wine backend's gate). Napoleon invokes VIctory's **official** launcher — `sh tools/macos/victory.sh run --execute <title>` — rather than reimplementing its Wine environment. The title is never run as an ordinary PE: victory.exe's loader maps and patches it in-process and runs it against VIctory's Xbox HLE modules. Before any launch Napoleon runs VIctory's own dry pass (`victory.sh run <exe>` without `--execute`) to hash the image, verify the startup archive and bind imports — refusing incomplete packages without starting the game. Launch stages are parsed from VIctory's real stdout (`build`, `mapped at`, `bound`, `title exited with`, `missing dlls`, panics); nothing is invented. Napoleon never edits or installs VIctory; the official script performs VIctory's own incremental cargo build check. Stop kills the whole process tree and, when idle, `wine -k` ends the dedicated prefix. |

### Launch lifecycle

Validate game → validate executable → select backend → validate backend/runtime →
(Xbox GDK only: VIctory dry-pass validation → prefix initialization) →
spawn process → **verify process creation (pid > 0)** →
monitor (2 s sampling; no idle cost) → record exit status → produce diagnostic report.

### Managed runtime (Phase 1: store contract)

The long-term managed runtime — building and distributing upstream Wine, runtime validation and updating, isolated
prefixes, replaceable graphics backends, dependency overrides, licensing, external-volume storage, and a testable
incremental roadmap — is documented in [`Docs/NAPOLEON_RUNTIME.md`](Docs/NAPOLEON_RUNTIME.md). Phase 1 of that
design (the runtime store contract) is implemented; see `Docs/NAPOLEON_RUNTIME.md` §15.46 for the acceptance record and §15.47 for the external-build safety audit.

Napoleon still ships **no** Wine runtime and downloads/compiles nothing. The implemented store is empty by default
and reports that honestly. `NapoleonCLI runtime status|list|inspect|select|resolve|validate` inspects it and lets you
choose a runtime (`runtime select <id>`, `runtime select --auto`), and Runtime Manager shows a collapsible
**Napoleon Runtime** section with the resolved store, volume capability, free space, installed count and a picker that
reports the authority decision — stored preference, resolved runtime and refusal are shown as three different things
(§15.50).
Every existing backend and launch path is unchanged.

### VIctory runtime discovery

Runtime Manager → "VIctory — Xbox GDK (experimental)". A user-configured checkout
path takes precedence; otherwise Napoleon scans one level under the home,
`~/Documents`, `~/Developer` and `~/Projects` for folders containing VIctory's
`.victory-root` marker and `tools/macos/victory.sh`. Paths resolve dynamically —
no home directory is hardcoded. `NapoleonCLI` prints the full per-component
status (repository, patched Wine + stamp, D3DMetal, victory.exe, prefix, Rosetta)
and the overall honest verdict.

### Metrics are measured, not invented

CPU% (delta of `proc_pid_rusage` CPU time), physical footprint, run duration, launch time,
exit codes. When a metric cannot be sampled, the UI shows **unavailable**.

---

## What Napoleon does

- **Game directory discovery** — scans a configurable game directory (default `/Volumes/Geonix/Games/GTA 6`, the external APFS volume dedicated to game storage; the pre-§15.53 `~/Documents/Data/` is still recognised), strictly read-only.
- **External-volume safety** — a disconnected drive is reported as *Game files unavailable* and never as a deleted game. Storage is classified (`available` / `missing` / `volumeUnmounted` / `permissionDenied` / `volumeMoved`) on every probe, and a storage problem never becomes a blocking failure.
- **Executable identification** — parses real binary headers: PE32/PE32+ (x86, x86-64, ARM64) including import tables, Mach-O (ARM64/x86-64/universal), Xbox `.xvd` images. Extension-less native binaries are recognized by magic bytes.
- **Honest compatibility verdicts** — file recognition is never conflated with compatibility. Each title gets a per-executable technical report with the reasoning, not just a status.
- **Modular execution backends** — native Mach-O execution is ready; Windows compatibility layers and Xbox console execution are reported honestly as unavailable, with the technical reason.
- **Hardware diagnostics** — real measurements from sysctl/Mach/Metal (no fabricated numbers), OSLog-structured logging, in-app log viewer, per-app memory footprint.
- **Persistent settings** — game directory, accent color, scan-on-launch, verbose logging (UserDefaults; validated before use).
- **Game library** — the executable browser adds a Windows title by file, never by guessed path; the entry keeps a stable ID, PE facts, backend, per-title runtime preference, working directory, arguments, environment overrides and notes in one versioned, atomically written document. Removing an entry never touches the game files.
- **Explicit backend choice** — *Standard Windows Application (Wine)* or *Xbox GDK Title (GDK backend)*. Only a genuinely **Available** backend permits a launch; the GDK route reports Experimental even when VIctory is runnable and always discloses that dependency. A `.exe` is never treated as proof of either.
- **Honest launch preparation** — one plan per saved game resolves its runtime in a fixed order (per-title → global → automatic), reports the source, and refuses rather than falling back silently. No game is executed by this workflow.
- **Library dashboard** — grid or list, search by title or file name, eight filters computed from real state, four deterministic sort orders, and fallback artwork derived from each title's own initials. View preferences persist across launches.
- **Launch readiness** — independent per-game checks (executable, PE image, architecture, backend, runtime, working directory, configuration) each reporting Passed / Warning / Failed / Unknown / Not applicable. An Xbox GDK title is never called ready from its `.exe`, and `Unknown` never counts as `Passed`.
- **Launch history** — a title's own records from the existing launch store; an unknown architecture stays unknown, and a title that was never attempted says so instead of showing a placeholder success.
- **First-run onboarding** — five skippable steps, persisted and replayable from Settings.
- **Runtime installer (§15.54)** — Napoleon can acquire, build and publish its own x86-64 Wine (`reference-x86_64`, Rosetta 2) in a store it owns. Acquisition is ordered: HTTPS and a trusted host, then SHA-512 against WineHQ's signed checksum list, then detached OpenPGP signature verification — and extraction never happens before that passes. A toolchain preflight inspects real Mach-O headers, so an arm64 `pkg-config` or `mingw-w64` is named as a blocker instead of failing deep inside `make`. A built runtime is validated (architecture, exec bit, helper trees, `--version` in a throwaway prefix) before it can be published, and a failed attempt leaves the previous runtime untouched. `NapoleonCLI runtime preflight|releases|readiness` report the same facts the UI shows.
- **Honest install state** — `runtime readiness` on this machine currently prints *NOT ready* with five named blockers (three arm64 build tools, no OpenPGP implementation, unverified checksum-list signature). No runtime has been built or published, and the installer says so rather than showing a progress bar that never finishes.

- **One readiness authority (§15.55)** — `ReadinessEngine` evaluates seventeen named checks and is the only source both the CLI (`runtime readiness --json`) and the installer UI read; there is no second set of checks. Every failing check carries its evidence, its failure reason, what the user would have to do, and whether that action would change this Mac. *Unknown* is a first-class state and never counts as ready, an optional warning can never upgrade a failure, and a missing checksum stays a blocker instead of being filled with a placeholder. `runtime toolchain` audits each build tool against its own requirement rather than requiring the whole toolchain to be x86-64.
## Current game compatibility status

The configured `~/Documents/Data/` directory contains an **Xbox Series X|S GDK console build**
(`game_scarlett_master.exe`, `gameos.xvd`, GDK/Xbox Live imports). Napoleon's verdict:

> **Xbox Series X|S console build — cannot run on macOS.**

Reasoning (verified at binary level):
1. It is a Windows PE32+ x86-64 image built against the **Microsoft GDK for Xbox console**.
2. It imports **console-only system libraries** (`d3d12_xs.dll`, GDK/Xbox Live runtime) that exist
   only inside the Xbox console OS shipped alongside the title (`gameos.xvd`).
3. Wine/CrossOver/Whisky implement the *Windows* API, not the Xbox console OS — sending the binary to an ordinary Wine runtime would crash or mislead. The only execution path is the external VIctory project's console compatibility stack, which Napoleon invokes as a subprocess when (and only when) it is installed and fully validated on this machine; otherwise the title stays refused.
4. Rosetta translates Intel *macOS* binaries, not Windows PEs.
5. The one experimental execution path is the external VIctory project (halfwave50/VIctory-macOS,
   GPL-3.0), whose custom loader and Xbox HLE modules implement the console environment under a
   patched CrossOver Wine with D3DMetal. Napoleon invokes it as a subprocess only when its whole
   stack is installed and validated on this machine (Runtime Manager → VIctory); otherwise the
   title stays refused. Experimental — presented frames have been demonstrated upstream with known
   initialization crashes; Napoleon reports VIctory's real output stages and never claims more.

Napoleon catalogs the title, displays the full reasoning, and refuses to launch it through ordinary
Wine. It does not modify, decrypt, or circumvent game files, and it never modifies the VIctory
installation. Native (Mach-O ARM64/universal) and Rosetta-capable
(Intel Mach-O) games placed in the directory **will** be launchable through the native backend.

## Build & run

Requirements: macOS with **Command Line Tools** (full Xcode not required) on Apple Silicon.

```sh
cd ~/Documents/Sanketh/Napoleon
swift build -c release --arch arm64   # compile
zsh Scripts/build_app.sh              # build + assemble + sign build/Napoleon.app
open build/Napoleon.app               # run the app
```

On first launch macOS asks for access to your Documents folder (the default game directory).
Choose **Allow**. If access is denied, the Dashboard reports the folder as invalid and links
directly to Privacy & Security → Files and Folders instead of silently showing an empty library.

### Other targets

```sh
swift run NapoleonCLI                 # headless diagnostics (hardware + full scan report)
swift run NapoleonCLI game list       # the saved game library (add | inspect | configure | resolve | remove)
swift test               # NEVER BARE: 4 real-machine opt-ins (see Testing)
swift build                           # debug build
```

### Why SwiftPM instead of an .xcodeproj

Xcode.app is not installed on this machine (`xcodebuild` is unavailable; only Command Line Tools).
SwiftPM is Apple's native build system and produces the same native ARM64 binaries; the
`Scripts/build_app.sh` script assembles a standard `Napoleon.app` bundle with `Info.plist` and
ad-hoc code signature. If Xcode is later installed, a project can be generated from the same sources.

## Architecture

```
Sources/
├── NapoleonCore/            # UI-free core logic (also used by CLI + tests)
│   ├── Models.swift         #   All domain types
│   ├── PEAnalyzer.swift     #   PE header + import-table parsing, Mach-O magic, marker scan
│   ├── CompatibilityService.swift  # Verdict engine (the honesty layer)
│   ├── GameScanner.swift    #   Actor-based read-only directory scanner
│   ├── LaunchService.swift  #   Backend registry: native / Windows-compat / Xbox console
│   ├── HardwareService.swift#   sysctl + Mach + Metal measurements
│   ├── Log.swift            #   OSLog + in-memory ring buffer
│   ├── Library/             #   Game library, executable inspection, launch planning (~15.51)
│   └── NapoleonRuntime/     #   Phase 1 managed-runtime store contract (UI-free)
├── Napoleon/                # SwiftUI application
│   ├── App/                 #   Entry point, AppState (@MainActor @Observable)
│   └── UI/                  #   RootView, Dashboard, Library (+SavedGames/AddGame/Configuration), Details, Settings
└── NapoleonCLI/             # Headless diagnostics runner (build/CI smoke tests)
Tests/NapoleonTests/         # Test runner executable
    └── NapoleonRuntimeTests.swift  # 49 isolated store/validator/prefix tests
```

Design principles:
- **Strict Swift 6 concurrency** — scanner is an actor; UI state is one `@MainActor` observable.
- **Bounded I/O** — scanning reads metadata plus small header regions only; a 207 GB directory
  scans in well under a second. Game archives are never opened.
- **No idle polling** — memory sampling runs only while a view displays it.
- **Measured, not invented** — see Performance below for actual numbers on this machine.

## Verified on this machine (Xcode 27.2 · Swift 6.4.2 · macOS 27.2 SDK)

| Check | Result |
|---|---|
| `swift build` (debug + release, `--arch arm64`) | ✅ clean, **zero warnings** |
| `Scripts/run_safe_tests.sh` (129-test allowlist, no `testReal*`) | ✅ **129/129 pass** |
| `zsh Scripts/build_app.sh` (Phase 1 store) | ✅ release arm64 app builds and launches |
| Native execution self-test (`NapoleonCLI --selftest-native`) | ✅ process created & pid verified → exit code 0 collected → stdout captured |
| Wine / GPTK detection (this machine) | Detection runs and reports honestly: no GPTK installed → GPTK backend correctly Unavailable; **Whisky Wine 7.7 detected, validated and exercised** (real prefix creation, real `cmd /c echo` launch, output captured) |
| Xbox GDK executable classification | ✅ real 120 MB GDK binary classified `windowsGDKConsole`, refused with full reasoning |
| App launch/quit | ✅ `Napoleon.app` opens, scans, logs via OSLog, quits cleanly |
| App bundle | ✅ thin ARM64, ad-hoc signed |
| Runtime detection cost | ✅ runs exactly once per launch (coalesced) |
| Game directory scan (207 GB) | ✅ sub-second, read-only |

## Known limitations

- **Wine execution**: exercised end-to-end on this machine through the **Whisky runtime (Wine 7.7, x86-64 under Rosetta 2)** — real prefix initialization (`wineboot --init`) and a real `wine64 cmd /c echo` process launch with captured output. No actual Windows game was launched (none installed outside the read-only GDK build, which stays refused).
  The backend gates itself on a validated runtime and isolated prefix before any launch.
- **GPTK/D3DMetal**: detection only, same gating. Apple's runtime is never downloaded.
- No `.xcodeproj`; SwiftPM + `Scripts/build_app.sh` produce the signed `.app`.
- The app is not sandboxed; it reads the game directory directly.
- App icon: none yet.

## Testing

```sh
# The safe suite is an explicit positive allowlist (385 specifiers), not a
# "skip the real ones" filter. The runner verifies the allowlist against
# `swift test list`, prints every selected name, and aborts if any
# testReal* appears. See Docs/NAPOLEON_RUNTIME.md §15.47.5.
Scripts/run_safe_tests.sh --check        # verify allowlist; executes nothing
Scripts/run_safe_tests.sh                # run exactly the 385 allowlisted tests

# Covers PE/Mach-O parsing, compatibility verdicts, scanner (.app bundles),
# native execution, execution manager, Wine detection honesty, prefix guards,
# launch history, the managed-runtime store/validator/prefix suites, and the
# §15.51 game library (executable inspection, persistence, migration, backend
# separation, per-title runtime priority, CLI/API parity) and the §15.54
# runtime installer (lifecycle legality, source authenticity honesty, archive
# traversal refusal, disk guards, binary validation, dependency pinning,
# update/removal safety) and the §15.55 build-readiness suites: all eleven
# OpenPGP trust states, dependency provenance (missing hash, missing source,
# tamper, algorithm, architecture), per-tool toolchain judgements (a native
# arm64 compiler that emits x86-64 PE is correct; bison 2.3 is not), the
# seventeen-check readiness engine under one-changed-prerequisite tests, and
# the safety prohibitions themselves.
# Do NOT run bare "swift test": it includes four real-machine tests.
swift run NapoleonCLI --selftest-native # end-to-end native launch verification
swift run NapoleonCLI                   # hardware + runtime + library diagnostics
```
