# Ray tracing: evidence-based improvement audit

Scope: fork `main` (`e49b7c5`) — port hooks/patches in `src/` plus the vendor
renderer in `Steelnight/x86recomp` (`vendor/x86recomp/src/runtime/gfx/rt_*`,
the actual tracing). Baseline claims in-tree: ~40 fps in the city at
3440×1440 on an M3 Pro (`README.md:48`, `docs/fixes-and-options.md:93-104`);
"short hitches while new parts of the city enter the traced scene"
(`docs/known-issues.md:11-14`). RT tests verified passing on this build:
`gtaiv_rt_lights_test`, `gtaiv_rt_cascades_test`, `gtaiv_rt_anticull_test`
(rc=0), plus the nine shader `*_game` tests in the full-game test run.

Architecture boundary (why some items are vendor-side): `src/` traces
nothing. It hands the renderer the frame's light list
(`src/rt_lights.cpp:144-160`), suppresses cascade draws so casters feed the
scene cheaply (`src/rt_cascades.h`), anti-culls so off-screen casters are
drawn at all (`src/rt_anticull.h`, hooks in `src/native.cpp:497-699`), and
patches D3D9 bytecode + registers consumers for the vendor
(`src/shadows_lights.cpp:373-509`). TLAS/BLAS, shadow masks, reflections,
bounce, many-lights live in vendor `rt_scene.mm` (4019 lines), `rt_shadow.mm`,
`rt_reflection.mm`, `rt_many_lights.mm`, `rt_accumulate.mm`.

## Performance (ranked)

### P1. Anticull hook reads guest floats before the perspective bail-out
`src/native.cpp:618-622` reads camera (3), sphere (3) and radius floats —
7 guest reads — then checks `perspective` at line 621. Orthographic
viewports (every cascade shadow pass) pay all 7 reads and then discard the
result. Fix: read the perspective byte first; only read cam/sphere/radius
for perspective viewports. Same hook then does `KeptStatic` (dist²) on every
test from 32 call sites (`src/rt_anticull.h:21-35`). The hook body is
currently untested (only the pure rules in `tests/rt_anticull_test.cpp`).

### P2. Shadow-rule candidates re-read all 24 frustum-plane floats per test
`src/native.cpp:658-661`: every sphere not kept by near/static reads 24
guest floats (6 planes × 4) to run `KeptShadow`. Planes change once per
view per frame, so cache them thread_local keyed by (viewport, frame
counter) exactly like `SunToward` already does at `src/native.cpp:544-559`
(the A6 fix made the sun fetch skip negative caching; the same stamp works
here). Expected saving: 24→0 guest reads for all but the first candidate
per view/frame.

### P3. `TrainPlaces()` rescans up to 4096 pool cars every frame
`src/rt_lights.cpp:115-138`: full pool walk + `places.clear()`/reinsert per
frame, gated only by `RayTracedShadows()`. Trains are rare; the scan is
not. Cache keyed by (pool ptr, count, stride) and re-scan on change, or
throttle to every N frames — train places move slowly and
`SetRtPlainPlaces` consumers tolerate stale-by-a-few-frames data. Verify
with the scene perf line (`rt_scene.mm:1846-1898` prints instances/BLAS
builds per frame) before/after.

### P4. Measure the already-built vendor knobs (zero code)
All implemented, all default-off "to measure":
- `RECOMP_RT_BLAS_FAST_TRACE=1` — static BLAS for fast intersection,
  needs macOS 26+ (`rt_scene.mm:1962-1991`); this Mac runs 27.2.
- `RECOMP_RT_BLAS_POOL=n` — scratch pool vs per-build buffers (`rt_scene.mm:1947-1958`).
- `RECOMP_RT_TLAS_QUALITY=1` — opposite direction (quality), for the visual side of the trade.
Measure with the in-tree scene stats; pin every other `RECOMP_RT_*` env
first (the knobs interact: measurement envs in `rt_many_lights.mm:605-719`,
`present.cpp:296-330`).

### P5. `RECOMP_RT_BOOST` ×2 shadow atlas is mostly wasted in Sparse mode
Launcher doubles the cascade atlas/maps when the shadow tier is High
(`src/launcher_options.h:574-585`), but the default cascade mode is Sparse:
nearer cascades are never drawn and the far one draws 2 of every 16 turns
(`src/rt_cascades.h:65-67`). The ×2 (4× texels) far map is redrawn at that
cadence; the nearer quarters sit empty. Gate the boost on mode
(`GTAIV_RT_CASCADES=all` or hybrid), or drop far-map boost in Sparse.
Clear-skip already quantifies the stakes: 0.21 ms clear + 0.17 ms copy per
nearer cascade per frame at 4096²/8192×2048 (`src/rt_cascades.h:132-136`).

### P6. Sun-direction fetch is fixed; lamp caps are the next ceiling
`kRtLightsCap = 4` lights traced per pixel (`vendor rt_shadow.h:308`),
`kRtLightSlots = 16` per pass. In lamp-dense interiors (subway, the known
"worse" case in docs) lights beyond the cap are dropped by winnowing order,
not by importance. `RECOMP_RT_LIGHT_CAP` exists (vendor env list); A/B it
in the subway before raising the constant.

Already tuned, do not regress: siren beams capped at 40 m / 2 cars after a
measured 3→18 ms forward-pass blowup (`src/siren_lights.h:26-30`); sections
anticull measured ~6 fps cost, correctly off (`src/rt_anticull.h:15-17`).

## Visual quality (ranked)

### V1. Shadow anticull reach is tuned for an 18° sun — low sun loses shadows
`kShadowReach = 120` m fixed (`src/rt_anticull.h:127`), derived for a 40 m
caster at 18° elevation. At sunset (sun ≪18°) a tall caster's shadow lands
beyond 120 m of swept capsule and the caster is culled → its shadow
vanishes while the caster is off-screen-top/behind. Fix in pure logic
(house pattern, directly testable in `tests/rt_anticull_test.cpp`): derive
reach from the sun direction already fetched — `reach = clamp(casterH /
tan(elev), 120, 400)` with elev from `toward[1]`, casterH ≈ 40 as today.
`KeptShadow` takes `down` already; pass reach in.

### V2. Occlusion is off for noise; accumulation exists but occlusion doesn't use the budget
1 ray per 16 pixels, "seen as noise in play … until it is accumulated"
(`src/shadows_lights.cpp:335-337`); vendor temporal accumulation exists for
the sun mask (step 3, max 4 samples, `vendor rt_accumulate.h:95-113`) but
the occlusion term (`vendor rt_occlusion.h`, `kRtOcclusionRays=1`,
block 4) runs unaccumulated. Options in order: (a) test
`GTAIV_RT_OCCLUSION=1` with `RECOMP_RT_ACCUMULATE_STEP`/history on the
occlusion term if the vendor wires it the same way; (b) raise rays per
sample at lower radius (`src/occlusion_tokens.h` kRadius=3.0). Needs a
playtest A/B — noise is visible, not measurable in unit tests.

### V3. Hybrid cascade mode is off after square holes; the gap constants are untested knobs
Hybrid (skip rays where cascade map says surely-lit) forces mode All and
was disabled after "square holes in the sun's shadows … where the map and
the traced scene disagree" (`src/shadows_lights.cpp:452-453`). The
surely-lit test is governed by `kCascadeMaxTexel=0.1` /
`kCascadeShadowGap=40` (`src/sun_shadow_tokens.h:165-170`). If hybrid's
perf win (fewer sun rays) is wanted, re-try with a larger gap / texel
tolerance and a playtest at shadow boundaries; the failure mode is
known and localised.

### V4. Filler-light falloff mapping is asserted, not established
`ps10–12/15` (filler) use `(a²−1/3)·1.5` + wrapped diffuse vs the common
`a⁴` form; "which records the game draws with those techniques is not
established here" (`src/rt_lights.h:62-67`). The port maps by flag 0x10 in
00A2C680 order (`ModelAndClass`, `src/rt_lights.h:146-153`), which matches
the technique choice code — but nobody has verified record-by-record in a
live frame that flag⇒technique holds for every record source (sirens,
muzzle-held, night slots). Cheap check: log model/class counts from
`GTAIV_PERF` against a traced frame's volume draws.

### V5. Denoiser: net-win only under upscaling — test it there, not at native res
Off by default because at back-buffer size it "costs what the upscaler
saves" (vendor `device.h:755-760`); launcher checkbox only enables with
`GTAIV_RT_DENOISE=1` in env (`src/launcher_mac.mm:806-809`). With a
render-scale tier below native (the common RT setting, since RT ≈40 fps at
3440×1440), the denoiser's cost is amortised — A/B `GTAIV_RT_DENOISE=1`
at 0.75×/0.5× scale vs native+no-denoise for the same fps budget.

### V6. Reflection sparsity thresholds are single defaults with env overrides unexercised
Sparse reflection tracing gates on cos<0.4 / spec<0.5
(`vendor rt_reflection.h:133-134`), wet-distance 25 m, blur kept ≤0.5.
`RECOMP_RT_REFL_CHECKER` (checkerboard half-rate) exists to measure
(`rt_reflection.mm:1704`). Two A/Bs worth one playtest each: checker on
(same look at moving speed?), sparse-spec 0.5→0.35 (more traced wet-road
pixels — visible at night rain).

## Measurement plan (the evidence gap)

No number above is measured in-scene yet: this environment has no save, so
`tools/shader_bench.sh` (needs `GTAIV_BENCH` + a save) and the docs' 40 fps
figure are the only city numbers, and both predate the review fixes.
With a save, in order:
1. Baseline: RT off / shadows / reflections × {`RECOMP_RT_BLAS_FAST_TRACE`,
   `RECOMP_RT_BLAS_POOL`, hybrid on/off, BOOST on/off} via
   `shader_bench.sh` summary.json + the scene stats line
   (`rt_scene.mm:1846-1898`, `GTAIV_PERF` counts from `rt_lights.cpp:12-13`).
2. P1/P2/P3 fixes: same bench; anticull changes show as CPU frame time and
   would also be caught by `GTAIV_RT_TRACE_AT=x,y,z` counts
   (`src/native.cpp:518-519`) during a shadow-pop repro.
3. V1/V2/V5/V6: screenshot pairs at fixed spots (low sun, subway, wet
   night street) — visual claims need eyes; the bench only proves cost.

## Test-coverage gaps (from the audit)

Hook bodies are untested everywhere (`rt_cascades.cpp`, `rt_lights.cpp`
incl. `Muzzle::Apply`/`TrainPlaces`, `native.cpp` anticull wrappers,
`shadows_lights.cpp` gate wiring); `GTAIV_RT_FORWARD_LIGHTS_HALF` has no
test (`tests/forward_light_test.cpp` covers non-half only); no GPU/visual
assertion exists in `tests/` at all. P1–P3 should land with the pure-logic
extractions the house pattern prefers (the P2 plane cache and P3 scan
throttle both extract cleanly next to `KeptShadow`/`TrainCarAddress`).

## Not audited

Vendor kernel internals line-by-line (`rt_shadow.mm`/`rt_reflection.mm`
MSL bodies) — inventoried constants and envs only. FusionFix shader path
through RT (explicitly unpatched, `src/sun_shadow_tokens.h:25-28`).
iPad/iPhone/TV: RT is Mac-only (`docs/known-issues.md:11-14`).

## Measured follow-up (2026-12-13, in-game, M5, 3024x1964)

Setup: Metal backend (`GTAIV_GFX=metal` — the default SDL_GPU backend does
not trace), save loaded (`GTAIV_CONTINUE=1`), static camera on foot,
identical traced work in every run (126 instances, 5,939,136 reflection
pixels, ~1.49M many-light rays). Denoiser engaged 1.00 lit scenes/frame,
0 history resets in all denoise runs.

| Config | GPU busy | Main frame | Denoise cost vs off |
|---|---|---|---|
| RT reflections, denoise off | 12.6 ms | 12.7 ms | — |
| + MetalFX denoise scale 1.0 | 51.5 ms | 56.3 ms | +38.9 ms GPU |
| + denoise scale 0.75 | 36.6 ms | 36.7 ms | +24.0 ms GPU |
| + denoise scale 0.5 | 24.7 ms | 24.9 ms | +12.1 ms GPU |

Attribution (RECOMP_GPU_PASSES): our own denoise passes are negligible
(motion 0.20 ms, guides/masks <0.4 ms); ~36.6 ms at scale 1.0 sits inside
MetalFX's own encode (inherited by the next pass). At reduced scales the
same slot scales with pixel count (21.6 ms @0.75, 10.0 ms @0.5, including
the upsample kernel). This GPU reports MetalFX input scales 1 to 3, so
scaler-native sub-1 input is unavailable; the shipped path runs the
scaler 1:1 at reduced absolute size and upsamples ourselves.

Visual: vendor `GTAIV_SHOT_*` frame captures at 1.0/0.75/0.5 are
indistinguishable in the test scene (dim interior, static camera);
temporal noise benefits need a moving-camera playtest to judge.

### Outdoor bench temporal A/B (2026-12-13, continued)

Bench scene (`GTAIV_BENCH=-421.9,1494,18.9,90,13,1`, sun + reflections in
frame), 60 consecutive presented frames each, static-pixel mask = pixels
with temporal std < 0.5 in the denoise-off run (91% of pixels):

| Config | Masked temporal std (mean / median) | Frame-mean lum |
|---|---|---|
| Denoise off (TAA on) | 0.160 / 0.000 | 98.34 |
| Denoise off, AA off | 0.169 / 0.000 | 98.63 |
| Denoise 1.0 (auto exposure) | 0.709 / 0.423 | 100.21 |
| Denoise 0.75 | 0.404 / 0.340 | 99.11 |
| Denoise 1.0, exposure pinned | 7.743 / 2.936 | 103.03 |

Verdict: at full resolution on this GPU/scene the denoiser does **not**
improve temporal stability over the shipped off configuration — it
adds variance (jittered sampling + history rejection vs an already
temporally accumulated sun mask) and, with auto exposure, a systematic
+1.9/255 brightness shift. Pinning exposure measured far worse
(reverted). The cost side is real too (+39 ms GPU at 1.0, +24 ms at
0.75, §above). Shipped defaults therefore stand: denoiser off at native
resolution, on under MetalFX upscaling where its cost replaces the
upscaler's. A moving-camera ghosting test was not done (bench camera is
static; ambient traffic moves but does not separate the configs).

### Moving-content metrics and native-default removal (2026-12-13, continued)

Same outdoor bench (3024x1964, save loaded), static camera with ambient
traffic moving; no input injection was available (AppleScript/CGEvent
blocked in this environment), so no moving-camera playtest. Motion-pixel
fraction 2.3% off / 5.4% @1.0 / 4.1% @0.75; lag1/lag5 change ratio
0.234 / 0.286 / 0.257; trail residual 6.8 / 8.6 / 7.3 lum (off / @1.0 /
@0.75 in each list). With the masked temporal std above (0.160 off vs
0.709 @1.0 / 0.404 @0.75) and +39 ms GPU @1.0 / +24 ms @0.75, the
denoiser at native resolution loses on temporal stability, moving
content, and cost.

Decision: the launcher's native-resolution `RECOMP_RT_DENOISE_SCALE`
fill (0.75) is removed — `ApplyOptions` no longer sets or unsets that
variable. The vendor env path remains honored when a player sets it
explicitly. The upscaling-regime default (`GTAIV_RT_DENOISE` on under
MetalFX upscaling) is unchanged, but was not measured in this bench.

### Denoise A/B knobs (2026-12-13, continued)

Vendor env knobs added (`RECOMP_RT_DENOISE_NO_DILATE`,
`RECOMP_RT_DENOISE_NO_JITTER`, defaults unchanged), same bench scene,
60 consecutive frames, masked static-pixel temporal std (mask from
denoise-off run), frame-mean luminance:

| Config | Masked std mean/median | Frame-mean |
|---|---|---|
| Denoise 1.0 (baseline) | 0.709 / 0.423 | 100.21 |
| + NO_DILATE | 0.934 / 0.528 | 100.20 |
| + NO_JITTER | 0.314 / 0.340 | 100.30 |
| Denoise off (baseline) | 0.160 / 0.000 | 98.34 |

Findings: reactive dilation helps (removing it worsened variance);
scene jitter interaction is the main excess-variance source (zeroing
jitter recovers ~75% of the gap) but NO_JITTER still does not beat the
off baseline, and it carries a confound — RT accumulation loses its
per-frame sampling diversity, so part of the gain may be frozen noise
rather than cleaner filtering (spatial grain metrics were unchanged,
which neither confirms nor rules this out). Neither knob is defaulted
on; they remain investigation tools. The +1.9 lum auto-exposure shift
persists in every denoise arm (pinning exposure measured worse and was
reverted). Conclusion unchanged: full-resolution denoising is not
shipped by default on this GPU/scene; the native-res scale fill was
removed, the upscaling-regime default remains unmeasured.

### Jitter decoupling A/B (2026-12-13, continued)

`RECOMP_RT_DENOISE_DECOUPLE_JITTER=1` zeroes jitter only to the denoise
guides/scaler (scene/RT/TAA jitter untouched; motion vectors carry no
jitter term). Same bench protocol, masked static-pixel temporal std:

| Config | Masked std mean/median | Frame-mean |
|---|---|---|
| Denoise 1.0 + DECOUPLE | 11.861 / 6.633 | 104.27 |
| Denoise 0.75 + DECOUPLE | 0.416 / 0.300 | 98.91 |
| Denoise off (baseline) | 0.160 / 0.000 | 98.34 |

Decoupling is refuted: at 1.0 the scaler is told zero jitter while the
scene samples jitter ±0.5 px, so reprojection is wrong by a
frame-varying amount and history thrashes; at 0.75 it is neutral
(0.416 vs 0.404 undecoupled). Combined with NO_JITTER (0.314, frozen-
sampling confound), the excess variance tracks the jittered input
itself, not the consumers' jitter plumbing. Neither variant beats the
0.160 off baseline, so neither ships as default; both knobs remain
env-gated investigation tools. Full-resolution denoising on this
GPU/scene remains refuted; defaults unchanged (off at native, on under
upscaling where it replaces the upscaler).
