# Presentation regression checks

`python3 NativeRenderer/NativePreview/Tests/check_geometry.py` compiles the actual renderer source and verifies that 16:9 adds horizontal field of view while retaining the central 4:3 framing and vertical scale. It does not create a window or run a game.

On macOS14+, the native fullscreen test uses the actual PreviewApp, PreviewView, PreviewRenderer and MetalDisplayDriver classes with owned local scene/shader inputs. A sentinel live path creates the real game-overlay UI without starting live services; a tiny placeholder framebuffer hides the status label while leaving its constraints active. It enters and exits native fullscreen, changes between 4K and Window Resolution, and checks view/backing/layer/supplied texture agreement and presentation aspect. No engine, game simulation, guest input or save files are used. Fullscreen assertions compare the actual view and content width with the owning screen, so a small centered game window cannot pass on aspect ratio alone. Both render modes use the production live-game presentation branch and retain16:9. A successful test requires observed native fullscreen events and actual presentations, not just a requested transition.

Run from this worktree with an explicit fresh isolated output directory:

```sh
python3 NativeRenderer/NativePreview/Tests/run_fullscreen_regression.py \
  --source "$PWD/NativeRenderer/NativePreview/Sources/NativePreview.mm" \
  --scene /path/to/owned/Scene/scene.json \
  --shader "$PWD/NativeRenderer/NativePreview/Sources/World.metal" \
  --cars /path/to/owned/Cars/scene.json \
  --output /private/tmp/screamer-fullscreen-new-check
```

The probe runs for14seconds after startup and the runner enforces a30second maximum. It briefly activates its own test window. `--compile-only` builds without showing a window. The fresh output directory retains compile arguments, geometry events, metrics and assertions. This validates presentation geometry; it is not a player-race or gameplay/FPS benchmark. See `../../Validation/fullscreen-fill-regression.json` for the verified build0.3.2/7 result.

## Standalone and replay animation

Run `python3 -B NativeRenderer/NativePreview/Tests/check_animation_clocks.py` on an Apple Silicon Mac. The test compiles the production Metal frontend and compares synthetic car and world images with fixed reference frames. It covers standalone captures, missing clocks, explicit zero, 32-bit replay clocks and older resampled recordings. No game files or input are required.

## Live Day / Night / Fog

Run the source-only conditions checks on an Apple Silicon Mac with a Metal device:

```sh
python3 NativeRenderer/NativePreview/Tests/check_conditions.py \
  --output /private/tmp/screamer-conditions-new-check
```

The runner compiles the actual production frontend and shader. Authored synthetic geometry and one-pixel colors check unchanged original artwork and night skies, black night distance haze, the exact original 64-byte grey fog table and independent Glide lookup reference, camera-depth rather than radial fog, the original `BDF7` flat background expansion, alpha-key discard, preserved source alpha, and the original alpha/ONE–SRC_COLOR/2×source×destination glow equations. Modulated light cones retain the original fog exemption. Framebuffer and HUD fragments remain byte-identical across presets. CPU checks cover Day-bank selection for Fog, missing/incomplete tables, unchanged source clock/identity and finite uniforms. Menu probes cover ⌘1/2/3, unsupported Night/Fog availability and unchanged game-input/session state. The CLI tests reject unknown conditions. GPU probes check the 27,000 and 35,000 black haze endpoints and equal haze for off-axis points at the same camera depth.

The headless geometry test replays the 37 Night bank loads and 19 direct Day/Fog changes recorded during the extended race tests. Only preset order and load duration are included. A fresh pose must be rendered with the current bank on every pending tick. The private Metal test also checks each pending frame against the previous fixed-camera image. This catches the two 160-pixel side bars seen in the China capture while a 640×480 game image briefly replaced the 1280×720 scene.

`OriginalConditionsIntegration.mm` additionally exercises the production asynchronous asset loader with a private `screamer-live/v1` fixture containing baseline assets and `assets.condition_variants`. It renders Day → Night (when available) → Day → Fog → Day at 1280×720, checks every captured instance/model identity, verifies Fog's disabled sky and preserved world-distance policy, and requires restored Day images to match byte-for-byte. Unsupported Fog must render the identical original image. It injects immutable captured poses directly into the frontend; it never starts a game, advances physics or publishes input. Fixtures and rendered original assets belong outside version control. An asset-load snapshot can precede the first camera/car placement: use a later recorded pose from the same verified asset epoch and document that provenance when preparing a visual fixture.

For S2 and Rally fixtures with Fog, the integration probe supplies a controlled rear camera and a distinctive guest framebuffer color. It checks that weather changes replace only the centered 320 × 84 mirror, and that the original crop returns with the starting conditions. This isolates viewport compositing from guest camera acquisition, which is covered separately in `bridge/test_live_mirror.py`.

## Private HD comparison

Run this in a GPU queue job on a Mac with a local game import and an existing captured state. The state needs the matching scene files, camera and complete HUD. Keep the output private. Each run writes a local comparison page, images and per-pass reports to a fresh directory.

```sh
python3 NativeRenderer/NativePreview/Tests/check_road_hd.py \
  --build NativeRenderer/build-public --game "Screamer 2" \
  --state /path/to/captured/state.json --output NativeRenderer/build-compare-s2
```

The checker uses a separate input sink. It holds a recorded pose while the production app loads the matching resources, checks the two HD switches independently and together, and renders at 1920 × 1080. Rally uses its public scenery switch only. The second Screamer 2 view is a controlled offset with an empty overlay to exercise viewport composition. Guest camera extraction and HUD coverage have separate synthetic tests. The comparison cannot establish player input, live timing or complete track coverage.

For the first two games it also renders every imported course separately at 960 × 540, including the five alternate night banks in Screamer 2. These are static scene checks with no driver input. The checks require nonzero counts of enhanced scenery and terrain draws on each course.

## Private car motion check

`CarMotionRegression.mm` takes a private S2 or Rally live fixture with articulated cars. It renders each side of every car and changes one wheel at a time. The test requires visible changes near that axle and no pixel changes elsewhere. It holds the body, other parts and texture selectors fixed.

```sh
src="$PWD/NativeRenderer/NativePreview"
out="$PWD/NativeRenderer/build-car-check"
mkdir -p "$out"
xcrun clang++ -std=c++17 -fobjc-arc -O2 -Wall -Wextra -Werror \
  "-DPREVIEW_SOURCE_FILE=\"$src/Sources/NativePreview.mm\"" \
  -framework AppKit -framework Metal -framework MetalKit -framework QuartzCore \
  "$src/Tests/CarMotionRegression.mm" -o "$out/check"
"$out/check" "$FIXTURE" "$src/Sources/World.metal"
```

Set `FIXTURE` to the absolute path of a private race state with readable assets. Keep fixtures and generated images out of Git. These offscreen tests do not start a game, drive a race or measure displayed frame rates.

### Live rendering cadence

`LivePacing.mm` measures GPU-completed native frames from an existing, isolated race. Build it with the same `PREVIEW_SOURCE_FILE` and frameworks as `OriginalConditionsIntegration.mm`. Supply the active session's `state.json`, `World.metal` and a fresh, private report path. The probe reads the live bridge, waits up to eight seconds for the native view, then targets 1,800 frames at 2560×1440 over 30 seconds. A run with fallback frames or GPU errors fails. Check `native_completions_hz` and `completion_p95_ms` in the output for pacing. Displayed FPS requires visible macOS drawable presentations.

The probe sends no game input. A separate test controller can read the temporary readiness fields from `<report>.ready` to maintain the Screamer HUD lease. Keep reports, captures, and session files outside the tracked source tree.

The measured interval reports `held_ticks` for callbacks that kept the previous image and `fallback_ticks` for original frames. Neither counts toward `native_completions`. A hold still fails the strict 1,800-frame test. The CPU geometry suite replays the camera ages from the three brief Screamer 2 interruptions and checks the 250 ms cutoff.

The geometry suite also checks the [CPU stall limits](../../bridge/README.md#cpu-stalls) with publication and camera ages from the 5K Palm Town and China runs. It covers interrupted delivery, a late dashboard, a silent publisher and a return to regular updates. The private original conditions test drives the Metal encoder through a simulated stall on each game's captured scene. It verifies that holds submit no work, clear readiness and resume on the first complete update.

### Frame timing

Compile `FrameMetrics.cpp` as C++17 and run it without a display. The test covers
an hour of synthetic frames, callbacks arriving out of order, duplicate timestamps
and a subsequent change in frame rate. The title shows the most recent 240
presentations. Reports retain session-wide counts, average rates and mean GPU
time. Percentiles use up to 240 recent samples per series. The report exposes
this limit as `metrics_window_samples` and the title rate as `recent_presented_fps`.

### Private visual comparisons

On an Apple Silicon Mac, run the following from the repository root with the
original build 18 audit directory still in place. Use a new output name each time.

```sh
python3 -B NativeRenderer/NativePreview/Tests/check_captures.py \
  NativeRenderer/build-visual-audit-b18 NativeRenderer/build-visual-check-01 \
  --s2-game "/Applications/Screamer 2.app/Contents/Resources/game"
```

Each case needs its original `shots/NNN/shot.json`, framebuffer, alpha layers
and referenced scene cache. Screamer 2 also needs the race snapshots and
matching game archives to regenerate car artwork. The original capture omitted
the active cockpit height. For these fixtures the runner supplies the measured
height for each selection to the production projection function.

The default run checks 44 focused frames. It freezes each matched pose and
requires native Metal output. The tests compare the road, team paint, particles,
window tint and HUD shading against the original framebuffer. The Palm Town
test also checks both visible rims of car 57 against their original pixels.
Spectator detail
uses adjacent-row contrast. A separate 1280 × 720 render tests both dashboard
seams and outer edges because the original has no widescreen reference.

Add `--all` to replay all 374 matched race frames in `measurements.csv`.
This includes 15 Screamer F2 frames where build 18 only displayed the
original framebuffer. Replay uses their saved camera, sky and exact HUD layer
to check the native windshield, instrument pixels and widescreen trim.
These frames have no previous native score.
The runner checks the position strip in every Screamer 2 and Rally frame. For
the 359 previous native renders it excludes HUD rectangles and nontransparent layer pixels, checks
the remaining pixel count and rejects any frame whose mean absolute RGB error
exceeds build 18 by more than one level on a 0–255 scale. The output directory
contains `results.json`, rendered PNGs and raw frames.

Keep these files private and outside Git. Hosted CI runs synthetic tests and
compiles the harness without the private captures. Replay does not launch a game
or measure live frame rates.

Add `--check-4k` to `check_road_hd.py` to exercise the HD path for 120
offscreen frames at 3840 × 2160 using one captured pose. The report records
GPU work. Verifying displayed FPS requires an unlocked display, a foreground
window and actual drawable presentations during a race.

### Private course and weather matrix

Run `check_course_matrix.py` once per game under the GPU queue. It accepts the
same `--build`, `--game`, `--state`, `--output` and optional `--content` arguments
as `check_road_hd.py`. Use a single-player Day capture with complete assets.
For Screamer, use Palm Town with its matching Night bank. For Rally, use
China with both alternate conditions. Its HD artwork matches the texture
hashes produced by the live Glide extractor.

The test loads 20 course banks, including Palm Town Night, and requests each
supported alternate night or fog preset. It places a fixed camera over the
geometry and supplies a transparent overlay. It checks course identity,
HD materials, anti-aliasing, preset activation, changed output and Metal
errors. Use separately captured races for HUD, vehicle and simulation checks.
Keep the entire output private.
