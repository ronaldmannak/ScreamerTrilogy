# Screamer Trilogy for Apple Silicon

Play **Screamer**, **Screamer 2** and **Screamer Rally** on Apple Silicon Macs running **macOS 27.2 or later** using native ARM64 DOSBox Staging and an experimental Metal renderer. Rosetta is not required.

This [repository](https://github.com/ronaldmannak/ScreamerTrilogy) contains source, build tools and [independent Rally artwork](NativeRenderer/RallyArtwork/PROMPTS.md). **There is currently no downloadable binary release.** Build the apps locally, then import your own supported game copies. Original games, discs, music, textures, loading art and icons are excluded from the repository.

## Classic and Upgraded

Each app offers two experiences after setup:

- **Classic:** original graphics, original 4:3 framing and original draw distance.
- **Upgraded:** Metal rendering at the window/display's pixel resolution, including Retina scaling, a wider **16:9 field of view**, and **full-track draw distance**. Widescreen extends the horizontal view. In Rally, **HD scenery, interface and anti-aliasing** enhances all seven tracks, adds 8× anisotropic road filtering, and reconstructs the original cockpit, HUD and menus at display resolution. Every course has its own scenery artwork and panorama. Rally also adds a vector tachometer, contact shadows, a widescreen menu surround and experimental two-player Metal views. The optional personal car kit enables live track reflections on supported windows. This [optional pack](NativeRenderer/Tools/RallyTextures/README.md#optional-track-textures) starts off and uses your local game import.

In **Screamer** and **Screamer 2**, Upgraded offers two independent options. Both start off.

- **High-resolution car textures** reconstructs paint, decals and keyed wheel faces from the local game. Compatible tire surfaces use the wheel's rotation to orient the tread.
- **HD scenery, interface and anti-aliasing** adds road and verge materials, local sky detail, scenery reconstruction and 8× anisotropic road filtering. The renderer smooths scene edges before drawing the live HUD. This option also enables experimental two-player Metal rendering in Screamer 2. The original combined picture remains available when the two cameras or overlays cannot be validated.

These two games use the player's own liveries and panoramas with additional procedural detail. They do not require a separate car kit. See the [material and fallback notes](NativeRenderer/NativePreview/README-live.md#screamer-and-screamer-2-hd-materials).

The original game logic runs in DOSBox. Physics retains approximately **50 Hz** for Screamer and Screamer 2, and **33 Hz** for Rally. Metal presentation targets **60 FPS**, interpolating camera/car snapshots between game updates. Menus, loading screens and unsupported views use the original framebuffer.

## Live race conditions

In **Upgraded** mode, use the **Conditions** menu during a race:

- **Day** — **⌘1**: original track colors and sky.
- **Night** — **⌘2**: original night artwork, skies, reflections and light effects, where the game supplies them.
- **Fog** — **⌘3**: the original 3dfx fog table, grey background and daytime asset banks.

Day restores the original track appearance. Night and Fog select visual assets and rendering state in the frontend; they do not change the game's condition variables, physics, grip or timing. HUD colors, menus and other original-framebuffer views retain their original appearance. Asset preparation happens once per race in the local session cache.

Night availability follows the original assets. Screamer supports Palm Town's compatible night materials and its existing Palm Town Night course; its other tracks have no matching night bank. Screamer 2 supplies night banks for tracks 1–4 and 6. Rally supplies night skies and night cars for tracks 1–6, while its world textures are shared. Night is unavailable on unsupported tracks rather than substituting a blue tint. On an originally night course, **Original (Night)** restores its baseline appearance.

Fog reproduces the original 64-byte Glide table generator and its camera-depth lookup, `B8B8B8` fog color, sky-off `BDF7` constant fill and 25,000-unit fog falloff parameter. The game's draw-distance policy remains separate. Fog uses Day world/car/reflection banks even when switched from Night. It is available on Screamer 2's six regular tracks and all seven Rally tracks, including Stadium. Screamer 2's bonus track explicitly disables the original condition effects. The first Screamer has no verified native Fog mode, so its Fog item is disabled. An originally foggy race is labeled **Original (Fog)**. The software renderer's `DEPTH*.DPT` files are separate palette maps; the 3dfx versions generate their hardware fog table in code.

Screamer uses the original palette tables for indexed light and shadow masks when available. HD filtering blends the resolved colors at mask edges. Screamer 2 and Rally preserve the original light-cone blend equations, including destination-color modulation. Original game data stays in your local import or private app bundle.

## First launch: import your game

1. [Build the apps](#build-on-macos), then open the matching locally built `Screamer.app`, `Screamer 2.app` or `Screamer Rally.app`.
2. Choose your owned GOG macOS `.app`, GOG `.pkg`/`.dmg`, or an extracted game installation folder. The importer verifies recognized game versions, copies the required data and prepares local artwork/scene resources.
3. Choose Classic or Upgraded and start the game.

Installer packages are expanded as data; their installer scripts are not run. Disk images are mounted read-only. Raw ISO/disc images alone are unsupported. The importer checks exact supported file hashes, so other editions or modified executables may be rejected.

**Screamer 2 also requires a compatible, owned `GLIDE2X.OVL` DOS Glide driver.** If prompted, select that file or an owned Screamer Rally installation containing it.

Imported content and per-game configuration live in `~/Library/Application Support/Screamer Metal/`, `Screamer 2 Metal/` or `Screamer Rally Metal/`. These support-folder names retain `Metal` for save compatibility. The signed app remains unchanged. See [import and command-line instructions](docs/PUBLISHING.md#importing-owned-game-files).

Each Upgraded launch keeps the three most recent completed sessions for that
game in `Sessions/` and clears older recognized session caches. Active sessions,
unrecognized folders, manual captures and incomplete records are skipped.
Saves in `GameData/`, imported content and launch preferences are separate.

## Build on macOS

Use an Apple Silicon Mac with Xcode command-line tools, CMake, Ninja, pkgconf and framework Python 3.14. Engine dependencies include SDL2/SDL3, SDL2_image, asio, opusfile, iir1, speexdsp, mt32emu, fluid-synth and libslirp. The tested SDL2 build uses SDL2-compat and loads SDL3. See the [engine recipe](NativeRenderer/Tools/Engine/README.md) and [runtime packaging requirements](NativeRenderer/Tools/Packaging/README.md).

All three apps require **macOS 27.2 or later**. If a bundled native library requires a newer version, the packager raises that build’s minimum to match.

From the repository root, build the pinned DOSBox Staging **0.83.1** source with the retained bridge patches:

```sh
python3 NativeRenderer/Tools/Engine/build_engine.py \
  --output NativeRenderer/build-engine
```

The engine tool downloads the official source archive and checks its pinned SHA-256 and patch hashes. An existing archive can be supplied with `--archive /path/to/dosbox-v0.83.1.tar.gz`.

Supply an official DOSBox Staging resources tree containing `shaders/interpolation/sharp.glsl`, then build the three game-data-free apps:

```sh
python3 NativeRenderer/Tools/Packaging/build_public.py \
  --engine NativeRenderer/build-engine/build/dosbox \
  --engine-resources "/path/to/official/DOSBox-Staging.app/Contents/Resources" \
  --python-prefix /opt/homebrew/opt/python@3.14 \
  --output NativeRenderer/build-public
```

The output contains `Screamer.app`, `Screamer 2.app` and `Screamer Rally.app`. Both output directories must be fresh. Build outputs stay in ignored `NativeRenderer/build-*/` directories. `--game screamer`, `--game screamer2` or `--game screamerrally` builds a selected game; the default builds all three. Public packages default to **0.5.0 / build 19** and bundle their ARM64 engine, Python and libraries. Homebrew and build tools are build-time dependencies.

The public builder takes runtime and compiler inputs without original game files. It checks for known game payloads, signing credentials and changes to the startup placeholder. Local builds default to ad hoc signatures. For distribution, use the [Developer ID and notarization workflow](docs/PUBLISHING.md#signing-and-notarizing-on-a-mac) on a Mac with the signing identity and notary credentials in Keychain. Review dependency notices and corresponding source before publishing a binary release.

## Current limitations and validation

The upgraded renderer follows the original animation clocks for scenery and texture changes. Screamer 2 and Rally read each car's steering, wheel rotation, suspension and moving reflections from the game, including computer-controlled cars. Smoke, shadows, tyre marks and props follow the game's active object list. The first Screamer also restores destination shading on previously missing faces.

In Screamer 2 and Rally, Night uses the original black Glide haze table for the current camera. When you switch weather, the rear-view mirror uses the game's separate rear camera. If that camera is unavailable, the mirror keeps the guest pixels, which can show the race's initial weather.

Metal remains experimental. Very fast wheel motion can alias between samples. Older recordings or unreadable car archives can fall back to fixed part poses. Transparency, palette shading, split-screen and race transitions still need broader comparison with the originals. Full-track drawing can reveal gaps in the original scenery. Unsupported composition falls back to the original framebuffer.

Source-only tests cover import validation, failure cleanup and publication guards. Local data-import, packaging, launch-option and offscreen checks do not establish complete player-race coverage or compatibility across Macs. See [HD driving checks](NativeRenderer/Validation/road-hd-live.md) for player races and split-screen coverage. Historical renderer measurements and their scope are documented in [renderer validation](NativeRenderer/README.md#verified-milestone-and-limitations) and [per-game coverage](NativeRenderer/Games/README.md).

## Tests without original game data

CI runs the publication and packaging checks, three game adapters, physics timing guards, replay and rendering tests on Linux with Python 3.12. Run them from the repository root without original game data.

```sh
python3 NativeRenderer/run_regressions.py
c++ -std=c++17 -O2 NativeRenderer/NativePreview/Tests/FrameMetrics.cpp -o /tmp/screamer-timing
/tmp/screamer-timing
python3 -m unittest discover -s Tools/Publication/tests -v
python3 -m unittest discover -s NativeRenderer/Importer -p 'test_*.py' -v
python3 -m unittest discover -s NativeRenderer/Tools/Packaging -p 'test_public*.py' -v
python3 Tools/Publication/audit_repository.py --history --report /tmp/screamer-source-audit.json
```

The macOS CI job cross-compiles the production frontend for ARM64 on an Intel Mac and verifies projection, car and wheel motion, geometry and support directories. These headless tests check code and math. They do not measure displayed FPS or require a Metal device.

```sh
python3 NativeRenderer/bridge/verify_metal_contract.py --report /tmp/screamer-contract.json
python3 NativeRenderer/NativePreview/Tests/check_geometry.py
```

The audit checks current source and reachable history for non-source payloads, known credential patterns and personal paths. It assists review; it does not determine copyright permissions. [Publication instructions](docs/PUBLISHING.md) explain sanitized source exports and binary-distribution requirements.

## How it fits together

```text
NativeRenderer/Launcher/          First-launch import and Classic/Upgraded selection
NativeRenderer/Importer/          Owned-data validation, copying and extraction
NativeRenderer/NativePreview/     AppKit/Metal renderer and shaders
NativeRenderer/Games/             Screamer and Screamer 2 runtime adapters
NativeRenderer/bridge/            Rally snapshots, HUD/sky and live protocol
NativeRenderer/Tools/Engine/      Pinned DOSBox build recipe and bridge patches
NativeRenderer/Tools/Packaging/   Self-contained, game-data-free app packaging
wrappers/                        Classic ARM64 launchers and enhancement recipes
Tools/Publication/               Source/history audit and sanitized source export
```

A separate DOSBox process executes the game. Python adapters publish live state and extracted resources; the Metal frontend renders those snapshots. See [renderer architecture](NativeRenderer/README.md) and the [live bridge contract](NativeRenderer/bridge/README.md).

## Credits and license

The native extractor and transform/material work builds on [Rick Barber's ScreamerRally-Recomp](https://github.com/Rick-Barber/ScreamerRally-Recomp). Enhancement recipes credit [AkitaOnRails/rea-screamer-trilogy](https://github.com/akitaonrails/rea-screamer-trilogy). [DOSBox Staging](https://github.com/dosbox-staging/dosbox-staging) supplies the emulator/runtime foundation.

First-party source defaults to **GPL-3.0-only**. MIT enhancement contributions, GPL-2.0-or-later DOSBox code/shaders and other dependencies retain their respective licenses and notices. See [LICENSE](LICENSE), [license scope](LICENSING.md) and [third-party notices](NativeRenderer/THIRD_PARTY_NOTICES.md). Original game assets remain the property of their rights holders and must be supplied by each user.
