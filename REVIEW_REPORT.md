# Full-repository review: liberty-pro-max

Branch `review/full-audit-20261211`, from `main` at `ea436ae`. Every fix below is a separate
commit on the branch; nothing was pushed and the remote was not touched.

## 1. Executive summary

The port is in good shape: it builds end to end from the user's own GTA IV 1.0.8.0
install and runs on this Mac (Apple M5, Metal), the 89-test ctest suite and the 32 Python
tool tests pass, and the nine shader-patch tests pass against the game's real shaders.
The highest-risk area is the hand-written parsing and file handling around the edges of
the game (achievement store JSON, save/iCloud backups, mods and update folders, the
Python lifter), where a corrupt or hostile file can crash or hang instead of being
refused. Thirteen fixes were applied and verified with tests (one of them a
guest-reachable out-of-bounds read that crashed the test process before the fix).
The rest of the confirmed findings are listed as proposed: they need a device, an
in-game session, a runtime API change or a design decision, and are not safe to
change blind. The game itself (the lifted code, the renderer, the audio) is not in this
repository and was not reviewed; the pinned x86recomp runtime was treated as a
dependency.

## 2. Baseline vs. final results

Environment: macOS 27.2.1 on arm64 (Apple M5), Apple clang 21, CMake 4.5.1, Ninja,
Python 3.9.6, Homebrew. `vendor/x86recomp` cloned at the pin in `X86RECOMP`
(`liberty 94d677c`). `llvm@23` was used because `llvm@22` (what the presets name) is not
installed; SDL3, glslang, SPIRV-Cross and FFmpeg were installed with Homebrew.

| Check | Baseline (`main`) | Final (audit branch) |
|---|---|---|
| Configure | OK with `-DRECOMP_LLVM_ROOT=/opt/homebrew/opt/llvm@23` | same |
| Full build (`gtaiv` target, 269 lifted files + 397 native functions + port) | OK after FFmpeg; before it, the link failed with `library 'recomp_dsound' not found` | OK |
| ctest | 84/84 before FFmpeg (audio tests did not exist), 89/89 after | 89/89, 88 s |
| Python tool tests | 32/32 | 32/32 |
| Shader patch tests on the game's own shaders (`GTAIV_GAME_DIR`) | not run at baseline | 9/9 pass |
| Sanitizers (ASan+UBSan) on changed test binaries | n/a | 4/4 clean |
| Game smoke run (20 s, Metal) | runs, ~120 fps on the start screens | runs, ~91-110 fps on the start screens |

Known-failing/flaky at baseline, not caused by this branch: the vendor test
`metal_archive` failed twice while a second build was saturating the machine and passed
on an idle machine - a load-sensitive flake, recorded here separately.

There is no CI configuration in the repository (no `.github` workflows); the test entries
are opt-in (`GTAIV_TESTS`), so a default build runs none of them.

## 3. Applied changes

Each commit ran its targeted tests; the whole branch was then verified with the full
suite above. IDs refer to the finding schema.

| Commit | Finding | Change |
|---|---|---|
| `1ca46d4` | BUG-01 (achievements) | `Lookup` compared `int(id) > kCount`; ids over `INT_MAX` wrapped negative and indexed the 65-entry catalog out of bounds (guest-reachable through xlive writes and `achievements.json`). Now unsigned. Test crashed with SIGBUS before, passes after. |
| `fdd0c12` | BUG-02 (colour_filter) | `Cool` averaged the three timecyc columns in `int32` (overflow UB on modded data) and clamped only above 255, writing negative colours. Float average, clamp 0-255, no float-to-int overflow. |
| `b0066d3` | BUG-01 (shaders/occlusion) | The occlusion patch inserted a temp at the top of the register file, but the shared `Find` check used the pre-patch bound, so `IsPatchedOcclusionShader`/`OcclusionConsumer` rejected the shader the patch had just made (the renderer then bound nothing at s7). `Find` accepts the post-patch count; the patch enforces the real allocation bound. |
| `f9791e4` | BUG-02 (shaders/forward lights) | `PatchForwardLights` re-found its own output and added four more rays per light set on a second call. It now refuses an already ray-patched stream, like every other patch. |
| `8243c65` | BUG-01, BUG-02 (save_cloud) | Backups used one folder per run, so a second replacement of the same save deleted the first backup (`removeItem` then copy), against the file's "nothing is ever deleted"; and a failed backup was ignored before the only other copy was overwritten. Backups get unique folders; a failed backup skips the replacement. New `save_cloud` test. |
| `ece6822` | REL-02 (achievements) | `WriteAtomic` used a fixed `.tmp` name with `fopen("wb")` (follows a symlink, truncates the target; two writers share it) and never flushed. `mkstemp` + `fflush` + `fsync` before the rename. Test plants a symlink at the old name and checks the victim survives. |
| `969622b` | SEC-01 (achievements) | The JSON skipper recursed once per nested array/object of an unknown key with no bound: a deeply nested file exhausted the stack. Depth capped at 32; past it the file is refused and quarantined. |
| `f0f225e` | SEC-02 (achievements) | The store file was slurped whole with no bound (and re-read per unlock / enumerator page). Reads stop at 16 MiB + 1; a larger file is refused and quarantined. |
| `4900edc` | BUG-02 (achievements) | `ParseUnix` accepted a missing zone, trailing junk and dates `timegm` normalises (month 13, Feb 31); a wrong time was silently rewritten in canonical form. It now requires the exact writer form, in-range fields and the date read back unchanged (`timegm` normalises in place). |
| `cffa63e` | BUG-04 (pad_feedback) | The native-handler cache held 16 entries but the frame reads 18 commands, so the last two were looked up in the guest every frame. Room for 32. |
| `ac38aab` | BUG-03 (siren_lights) | `t_flashing` was not reset between lights of one siren scope, drawing the game's roof light for later turning-bulb-only lights too. |
| `779cebf` | BUG-01 (jobs) | `HelpWithJobs` trusted the pool count though the pointer array holds 8 (`perf.cpp` already caps it); a torn count made it dereference and write through adjacent globals. Capped. |
| `36ddfb2` | BUG-06 (diagnostics) | `GTAIV_ALLOC_LOG=foo` parsed as level 54 (`'f'-'0'`), putting the tally's lock and map on every allocation. A digit only, capped at 2. |

## 4. Proposed, not applied

Confirmed by code inspection (and in several cases by one of the subagents' synthetic
harnesses), but not applied: they need hardware, an in-game run, a runtime/vendor API
change, or a design decision, or a fix could not be verified here.

### Saves and launchers (`src/save_cloud.mm`, `save_sync_mac.mm`, `launcher_*`)

| ID | Finding | Why not applied |
|---|---|---|
| LAUNCH-03 | `CloudDir()` caches a transient `nil` forever: if iCloud's container is not ready on the first lookup, nothing syncs for the session, though the code says "once it does". | Needs iOS/iCloud to exercise; retrying on the main thread risks blocking it on the slow ubiquity-container call. Design decision (throttled retry). |
| LAUNCH-04 | `Settled()` is evaluated for every local save before any time comparison, and a future mtime (set from a clock-ahead device) never settles: 2 s per file per round, on the main thread, under the sync mutex. | Same iCloud dependency; the lazy-evaluation change is small but untestable here. |
| LAUNCH-05 | A cloud copy whose sidecar never matches its content blocks uploads forever, with no log line. | Needs a policy decision (grace period + quarantine). |
| LAUNCH-10 | Both syncers' `IsSave` accepts `SGTA4*` (temp files `*.part`/`*.sync`, empty files, directories, any suffix), unlike the game's exact `SGTA4` + two digits + non-empty. | Needs the shared predicate in `save_paths.h` plus the syncers' tests; a behavior change to what is synced. |
| LAUNCH-06 | Apple TV sync: a failed or unparseable `devicectl` listing is indistinguishable from "device has no saves", so every Mac save is pushed over the TV's with no backup of the TV copy. | Needs `devicectl`/device to verify; executor injection for tests. |
| LAUNCH-07 | `save_sync_mac` backups collide (one folder per second per device) and copy failures are ignored. | Same device dependency. |
| LAUNCH-08 | Save sync has no overall time budget and runs on the launcher main thread and at game exit (20 s per devicectl call, sequential). | Needs a real paired TV to judge; a budget can silently skip files. |
| LAUNCH-09 | `Launch()` always exits the process, so the "could not be started" alert is dead code and a LaunchServices failure is silent from Finder. | Small, but it changes an exit path and needs a manual broken-bundle test. |
| LAUNCH-12 | iPad frame-limit "Off" never unsets `GTAIV_FPS_LIMIT` (tvOS does), and `RECOMP_RENDER_SCALE` is never unset when MetalFX is turned off. | One-liners; the iPad side is UIKit-only (untestable on the Mac), the render-scale unset changes a deliberate shell pass-through policy. |
| LAUNCH-13 | The launcher snapshot dev-aid writes the Achievements tab where the "advanced" file is expected (tab index 2, Advanced is 3). | Dev aid only. |
| LAUNCH-14 | If no window scene appears within ~10 s the iOS/tvOS launcher creates a sceneless (invisible) window and loops forever. | Needs a device or simulator. |
| LAUNCH-15 | A second left-half touch hijacks the virtual stick; lifting either finger zeroes the axis of the survivor. | Touch controls need an iPad. |

### Mods / update folder / redirection

| ID | Finding | Why not applied |
|---|---|---|
| MODS-01 | `mods.cpp` `Scan()` uses `stat` and recurses through directory symlinks with no cycle or depth bound: a cyclic link in downloaded mod content can multiply the walk (hang/OOM at startup). | The fix (`lstat`, don't recurse links) is small, but the proof is an integration run with a crafted mods tree; nested symlinked content would stop being indexed (release note). |
| MODS-02 | `update_folder.cpp` scan uses `follow_directory_symlink` with no visited set, lacks `skip_permission_denied`, and one directory-open error silently ends the whole scan. | Same as above; also changes what mod packs may contain. |
| MODS-03 | Plain `static` once-flags in two guest hooks (`hook_0041E550`, `hook_00AC659A`) are data races if ever reached concurrently. | Reachability unproven; hard to test. |
| MODS-04 | `BloomMenuRedirect` caches failures (empty path) permanently before attempting the work. | Experimental menu-owner path; manual test needed. |
| MODS-05 | A crafted >4 GiB GXT truncates the guest block size to 32 bits before a full-size copy. | Needs a 4 GiB fixture; one-line guard is easy but unprovable here. |
| MODS-06 | Bundled-FusionFix mount: a real non-empty directory at the mount point fails every start with an opaque warning. | Diagnostic-only change; opt-in path. |
| MODS-07 | Within one mod, duplicate keys resolve by `readdir` order, not the documented own-path preference. | Narrow trigger; plumbing needed. |
| MODS-08 | Three copies of the data-dir rule; the launcher's uses `NSHomeDirectory()` where the game uses `$HOME`, so an overridden `HOME` shows a folder the game never reads. | Low impact; touches launcher behavior. |

### Tools (`tools/`)

| ID | Finding | Why not applied |
|---|---|---|
| TOOLS-01 | `x86n.py`: a 1-2 byte store suppresses the guest fallback for a later wider load, which then reads uninitialized host stack bytes; the `movlps/movq` and `cvtps2pd` memory paths bypass the fallback entirely. | Changing the lifter changes compiled native code; needs the Unicorn oracle (not in this repo) and a re-lift + full rebuild to verify. High value, high care. |
| TOOLS-02 | `x86n.py`: `mov reg, ebp` in local mode breaks frame aliasing (two storage locations for one slot). | Same. |
| TOOLS-03 | `x86n.py`: `adc` carry is stale after a narrow (8/16-bit) `add`. | Same. |
| TOOLS-04 | `x86n.py`: `add/sub/and esp, imm` leaves the previous flags model in place. | Same. |
| TOOLS-05 | `x86n.py`: a failed callee-float probe is silently read as "no float result". | Same (annotation-only today). |
| TOOLS-06 | `x86n.py`: dead callee probing (full-file scans, recursive subprocesses) for values the runtime macro discards. | Performance; must be measured on a lift first. |
| TOOLS-07 | `x86n.py`: `lahf` emits SF=0 for "less" (0x03 instead of 0x83). | Same re-lift concern; one-character fix. |
| TOOLS-08 | `x86n.py`: `cw_changed` never resets after restoring a saved control word, emitting needless `CheckCw` calls. | Same. |
| TOOLS-09 | `x86n.py` has no in-repo tests (it runs at import; the real oracle is out of repo). | Test harness design needed. |
| TOOLS-10 | `ios_push_game.py`: the resume state is not scoped to source/device/app/destination, so a run to a new device sends nothing yet marks it "ready"; an empty/failed source also marks "ready"; a truncated last state line poisons the next append. | Needs a device to verify; mock tests would be the proof. |
| TOOLS-11 | `fixes_table.py` applies its FusionFix filter to the normal table but not Extras (latent count/list inconsistency). | No current row triggers it. |
| TOOLS-12 | `shader_bench_report.py`: unclosed file (the `ResourceWarning` in the test output) and `KeyError` on summaries predating newer perf fields. | Minor tooling; easy but no test yet for the second. |
| TOOLS-13 | `shader_bench.sh` masks report failures (no `pipefail` in `report()`). | Needs the benchmark farm. |
| TOOLS-14 | `complete_jumptables.py` treats `jae` as `ja` (one entry too many). | Lifter-adjacent; test with the real jump tables needed. |
| TOOLS-15 | `fxc_shaders.py` raises `IndexError`/`struct.error` on truncated effects (aborts the batch) and exits 0 after errors. | Small, but no fixture yet. |
| TOOLS-16 | `findpat.py` crashes on wildcard-only/empty patterns; output truncates to 8 hits while the docstring says each. | Minor tooling. |
| TOOLS-17 | `hle_missing.py` has a dead "lifted modules" filter; docstring and code disagree. | Minor tooling. |
| TOOLS-18 | `apple_deps.sh` downloads without checksums and treats "directory exists" as complete (interrupted downloads stay broken). | Build-machine hygiene; needs checksums for each pinned source. |

### Builder (Swift)

| ID | Finding | Why not applied |
|---|---|---|
| BUILDER-01 | An existing installed app is removed before its replacement is copied; a failed copy leaves no working app. | Needs a coded Swift test with a filled destination volume; design decision on backup naming. |
| BUILDER-02 | All Builder processes share one fixed work folder (`generated/`, `obj/`, staged app); two concurrent builds can corrupt each other's output. | Needs the packaged Builder and a concurrency test. |
| BUILDER-03 | Headless exit status does not mean "installed": a cancelled build with no app returns 0, an installed app with a radio failure returns 1. | Contract decision needed. |
| BUILDER-04 | `Run.run` loses a cancellation that arrives before the process starts. | Small lock-based fix; needs a check-target test. |
| BUILDER-05 | `make_recipe.py` validation bypasses (`/usr/local/...` accepted, joined `-isysroot` forms, embedded `@KIT@`). | Needs a reference build to know which forms occur. |
| BUILDER-06 | Tools preflight fails open when `recipe.json` is missing/corrupt, and the recipe is loaded only after lifting. | Small; needs the packaged Builder to verify. |
| BUILDER-07 | Malformed `--build`/`--snapshot` arguments fall through to the GUI; snapshot failures still exit 0. | Small; needs the compiled Builder. |
| BUILDER-08 | `check_builder.sh` never compiles `App.swift`. | Small; needs xcrun swiftc. |

### Achievements

| ID | Finding | Why not applied |
|---|---|---|
| ACH-REL-01 | `Store::Load` mutates the file on read paths (renames to `.bak`, overwriting any older one), conflates unreadable with missing (an unreadable file is later overwritten), and a failed rename blocks saving/resetting forever. | Changes documented behavior the existing test asserts; needs a design decision. |
| ACH-PERF-01 | Disk I/O under `g_mu` couples the game/enumerate threads to the render thread's toast path; the enumerator re-reads and re-parses the file per page. | Needs a threading test (TSan) and a lock-split design. |
| ACH-BUG-03 | `ToastQueue` uses `start_ms == 0` as "not started" and clamps a future start into "now". | Low impact; changes synthetic-clock semantics the tests rely on. |
| ACH-BUG-04 | `EnumBufferBytes` wraps for huge counts. | Unreachable through xlive today (`count <= 128` gate); defense in depth. |
| ACH-MAINT-01 | `achievements.h` says the option is on when unset; it is off (as the test and launcher default). | Comment-only; trivially safe, left for the next touch of the file. |

### Shader/RT and runtime glue

| ID | Finding | Why not applied |
|---|---|---|
| RT-BUG-03 | `TrainPlaces` trusts the vehicle pool's stride with 32-bit offset arithmetic (garbage stride wraps to arbitrary guest addresses). | Runs every frame under RT shadows, but only reachable with a corrupt pool; needs in-game verification. |
| FF-PERF-01 | `FrameConstants` makes ~30 individual guest `Set*ShaderConstantF` calls per frame plus a mutex and map lookup; batching contiguous registers could cut it to ~5. | Requires measurement in a live frame before claiming a win. |
| GLUE-BUG-02 | `RtSunToward` takes a mutex on every non-kept sphere test (thousands per frame with RT shadows on). | Needs a profile before/after on a shadow scene. |
| GLUE-BUG-03 | `bench.cpp`'s `Native` leaves a stale output word when a native lookup fails, and the caller uses it as a ped pointer. Play-log is on by default. | Needs a deliberately broken hash to test; small fix (zero the slot, skip on 0). |
| GLUE-BUG-04 | CRT check counters are plain `uint64_t` updated from several guest threads (checking mode only). | Diagnostic only; needs TSan. |
| GLUE-BUG-05 | The CRT check's ulp distance is meaningless across sign/zero. | Diagnostic only. |
| GLUE-BUG-08 | Perf thread naming matches by (entry,arg) FIFO, so threads sharing both can get swapped names. | Needs a stubbed test. |
| GLUE-BUG-09 | `f_00957450` does not save/restore `t_holds` across nested verdicts (trace tool only). | Trace-only. |

## 5. Open PR notes

Ten PRs are open upstream (as of 2026-12-12); their heads were fetched read-only into local `pr/<n>` refs. Full notes were produced per PR; the essentials:

| PR | Verdict | Key notes |
|---|---|---|
| #147 iPad fullscreen aspect | Ready | Replaces the fixed 4:3 iPad presets with the device's native aspect. Stored resolution *index* now means different pixel counts per device (a saved tier can be heavier on a 12.9" Pro); stale comments in the launcher and README still describe the old presets. |
| #146 MetalFX resolution | Ready | Backward compatible (codes 0-3 unchanged). Separator menu item shares tag 0 with "Native"; `%.2f` is locale-sensitive; UI half untested. Must merge before #145 and keep `selectedTag`. |
| #145 Frame generation | Needs work | Conflicts with #141 on the `X86RECOMP` pin (second merged must re-pin). Stored "on" survives on unsupported machines while the UI shows Off; vsync/frame-limit env still exported; `RECOMP_FRAMES_IN_FLIGHT` keyed on a non-effective mode; unrelated bundle-rename CMake machinery rides along. |
| #144 KoreanPatch | Needs work | `cols=0` in a malformed ini divides by zero in the glyph hook; web-table entry length not validated against the pool; atlas mutex held across guest calls and not taken by readers; Russian + Korean leaves the mapping on with no atlases; 840 lines with no logic tests. |
| #141 Multiplayer LAN | Needs work (minor) | Pin conflicts with #145. Empty Network fields leak shell env; the 15-character name limit is not enforced in the launcher; CGNAT addresses labelled VPN; no tests; no `NSLocalNetworkUsageDescription`. Incidentally fixes main's snapshot-index bug (Advanced tab). |
| #132 Builder icon | Needs work (minor) | The new WTD/DXT parser and IconCheck index without bounds checks and trap (fatal in Swift) instead of falling back to the default icon. |
| #117 Trainer menu | Needs work | Saves registers *after* guest calls already clobbered them (the repo's hooks save first); always on, no option gate, patches 13 native handlers and intercepts F4-F9 on iOS/tvOS too; patches a `const` lifted table via `mprotect`; log flood on a missing hash; teleports to z=100 before loading the scene; no tests or docs. Conflicts with #71 in `bench.cpp`. |
| #108 HDR | Needs work | No consumer of `RECOMP_HDR*` exists anywhere in the tree: the option does nothing yet (presumably needs a runtime PR). Off-branch also leaves its sub-variables set. |
| #77 TLAD bike camera | Conflicts | Conflicts with `main` (and #71/#108) in `README.md`; docs table not regenerated, so `test_fixes_table.py` fails; the preset-7 table patch is global and persists for the session (no TLAD gate) and silently does nothing on unfamiliar values. |
| #71 Now playing | Ready (minor) | Hook discipline is the best of the set (`KeepRegs` before any call). ZiT title stripping assumes a word count per language; text scale/colour not restored after drawing; the pure logic has no test. Conflicts with #117 (`bench.cpp`) and #108 (docs). |

Cross-PR merge guidance: #147 anytime; #146 before #145; #145 and #141 cannot both land without a combined re-pin; #71 and #117 touch `bench.cpp`, #71 and #108 the docs table.

## 6. System map (condensed) and cross-cutting observations

**What it is.** A native Apple-silicon port of GTA IV 1.0.8.0. x86recomp (external, pinned in `X86RECOMP`) statically recompiles the game's x86 into `generated/` (not committed); `src/` is the port: hooks into lifted code, whole-function replacements, options, launchers, save/achievement handling and a shader-bytecode patch layer that the Metal renderer interprets.

**Components.** Startup/config (`main`, `game_args`, `options`, `language`, `episodes`, `integrity`, `paul`, `mods`, `update_folder`, `saves`, `diagnostics`); launchers and platform glue (`launcher_mac/ios/tvos`, `touch_ios`, `save_cloud`, `save_sync_mac`, `pad_*`, `spatial_audio`); gameplay/render hooks (`fixes`, `community_fixes`, `gameplay_misc*`, `camera_controls*`, `vehicles_misc`, `high_fps_fixes`, `shadows_lights`, `ff_*`, `rt_*`, `widescreen`, `coronas`, `stability*`, `water_surface`, `siren_lights`, `night_shadow_slots`); the shader patch DAG (`*_tokens.h`, rooted at `sun_shadow_tokens.h`); performance glue (`native`, `perf`, `jobs`, `threads`, `bench`, `crt_math`).

**Critical paths.** `main -> RunProcess -> lifted code`; per-frame hooks on 008A1860 (main handoff: bench, bloom, pad icons/feedback, touch, achievement vehicle poll), 00A2E9D0 (light list), 008FC09A (vehicle lights/indicators), 008CBF50 (cascades), 007F8AA0 (clock/timecycle); shader token patching at shader load; `read_redirect` on every game file read (language, mods, update folder, bloom, title artwork); render-target creation (water); save/achievement JSON I/O; launch-time mod/update-folder scans.

**Concurrency and shared state.** Game memory is shared across main, render and job-worker threads; hooks run on whichever thread the game uses. Some port state is mutex-guarded (`achievements g_mu`, `vehicles_misc g_mu`, `ff_timecycext g_mu`, `ff_shaders g_sky_mu`, `update_folder g_text_mu`), much is main-thread-only by convention. The toast overlay runs on the render/encode thread; save-cloud and device sync run their own threads or block the launcher.

**Cross-cutting observations.**
1. **The trust boundary is the user's own files.** Almost every confirmed Medium+ finding is a parser or file-handler fed by a save, a mod, an update folder, an ini or the game's own memory: bounds, overflow and normalisation checks are the recurring gap. The established good pattern is the one `save_file.h` follows (walk with exact bounds, tested at every truncation length under ASan).
2. **Hooks that call into the guest must state what they preserve.** The repo's own contract (`hook_util.h`) is clear, and the hooks mostly follow it; the exceptions found were either refuted by verifying the lifted code around the hook (the widescreen cursor hook is followed immediately by another guest call, so caller-saved registers are dead there) or are in PRs (#117). The `KeepRegs` pattern should be the default at every non-call site.
3. **Failure paths are where the data-loss bugs sit.** Fixed-temp-name writes, backups that silently fail, "directory exists means complete" in the installers, and scans that stop at the first error all fail open. The applied save-cloud and achievement-write fixes close two of them.
4. **Test coverage follows the pure-logic extraction pattern well.** The game-coupled glue is untested by design; the shader tests' real-shader halves silently skip without `GTAIV_GAME_DIR` and then report success (TEST-01 in the coverage review) - they should be a visible Skip, or wired with the variable in CI.
5. **Documentation drifts from code in small ways** (`docs/using.md` names an old runtime commit and an install step that no longer exists; README says x86recomp upstream while the build uses the Awis13 fork; README says macOS 15 while every code floor says 14).

**Refuted after verification** (claims that did not survive the gate): the timer-floor hook leaving `xmm0` stale (the next lifted instruction overwrites it); the widescreen cursor hook's register clobber (the next instruction is a guest call, so caller-saved registers are dead); `EnumBufferBytes` overflow as guest-reachable (xlive caps the count at 128); the jobs ring's semaphore protocol (no double-run or lost wakeup found); `Launch`'s completion handler deadlocking on the main queue (Apple delivers it on a concurrent queue); the static-init re-entrancy of `Russian()`/`Chinese()` (no probe path re-enters).

## 7. Coverage statement

**Reviewed.** All 90 files of `src/` (23,456 lines) were read in full by the lead agent; the Swift Builder, shell installers, docs and manifests were read in full; all 35 files in `tests/` and the Python tools were read by subagents. **Excluded:** `vendor/x86recomp` (external dependency, pinned; read only where needed to verify a claim), `generated/` (produced from the game's copyrighted code), `out/` (build output), the user's GTA IV install (read only), and PR branches beyond review notes.

**Subagents.** Thirteen, all `general`, all on **Muse Ember 1.1 Free** with the **Max** reasoning setting (`opencode-go/muse-ember-1.1-free#max`; the model and the `max` variant were confirmed available in this environment before spawning): core startup/config; launchers and save sync; achievements; gameplay/camera/vehicle hooks; shader/RT pipeline; runtime glue and perf; mods/update folder; Python tools; Swift Builder; test coverage; build system and docs; PR review A (#147/#146/#145/#144/#141); PR review B (#132/#117/#108/#77/#71). Every High/Critical finding and every applied change was re-checked by the lead agent against the code, and the applied ones were re-run as described above.

**Not verified.** Anything requiring the actual consoles of the game: in-game behavior of the hooks (no save was available to reach gameplay), iPad/iPhone/Apple TV runs, iCloud and `devicectl` sync, DualSense and touch controls, the Builder on a packaged app, and the contents of the two new `X86RECOMP` pins in the PRs. Performance magnitudes are unmeasured except where noted: the in-game scene could not be reached without a save, so no fps claim is made for any fix. The x86n translator's output correctness rests on the out-of-repo Unicorn oracle; the findings about it were made with a synthetic PE harness.

## 8. Follow-ups

- Wire the shader tests' real-shader half into CI with `GTAIV_GAME_DIR` (or make it a visible Skip) - a green run without the game proves much less.
- Device/session work: save-cloud and Apple TV sync (backups, waiting, listing failures), touch controls, the iPad launcher - the proposed launcher fixes need a paired TV and an iPad.
- Lifter work with the Unicorn oracle: the `x86n.py` findings (uninitialized frame reads, `ebp` aliasing, narrow-add carry, esp flags) change compiled native code and need a re-lift plus full rebuild and a play session.
- A design decision on achievement-store semantics (`Load` mutating the file, `save_blocked`) and on splitting the toast/store locks.
- Builder install-replacement and per-session work folders (needs the packaged Builder).
- The PRs' own known gaps (see section 5); #108 and the #145/#141 pin conflict need upstream sequencing.

Review the branch with:

```sh
git log main..review/full-audit-20261211
git diff main...review/full-audit-20261211
```
