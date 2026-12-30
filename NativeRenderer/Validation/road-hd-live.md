# HD driving checks for Screamer and Screamer 2

Local builds 17 and 18 of 0.4.0 used the original games from an existing import. The checks used isolated save folders and the packaged session engines. The normal guest keyboard API delivered inputs. Nothing was sent to the desktop.

## Screamer

- A ten-car race in Palm Town exercised acceleration, steering, F1 bonnet, F2 cockpit, F3 near chase and F4 far chase. When time ran out, the original results display appeared. Retry returned to the lights, and changing tracks started Time Attack on track two with a working cockpit.
- A separate one-car Time Attack in build 18 exercised the four views in Palm Town. It reached the Play Again prompt. Neither run finished a complete course.
- The display publisher now preserves the last referenced frame while the replacement dashboard is pending. The renderer can show the original frame during these transitions.

## Screamer 2

In England, build 17 reached lap two, paused and resumed, then restarted from the grid in cockpit view. Build 18 exercised F1 through F4 and completed three laps in fourth place in 8:24.40. Steering and braking recovered the car after a spin and contact with stopped traffic. The bridge kept the native race camera and HUD active through both lap changes and the finish. The captured finish camera rendered the same position and time in Metal.

The results menu opened a replay with external, cockpit and chase views. Escape returned to the menu and Race Again started a new race with the previous best time on the HUD. Two connection attempts occurred before the input worker was ready during startup. The worker connected automatically and reported no further input errors.

The HUD publisher waits for a matching display after camera changes, including changes made by the second player.

### Combat Mode

Enable **HD scenery, interface and anti-aliasing** in Upgraded. A two-player run exposed an assumption that both owner records would report a 200-row height. That check kept build 17 on the original framebuffer. Both owners report 400. Each rendered view uses a 640 × 198 grid centered vertically at row 128, with four logical rows between views. In 480-line display coordinates, the corresponding height and center are 237.6 and 153.6. Rally retains its own projection.

Build 18 sampled 40.5 seconds of two-player driving. Up and W accelerated the two cars, and D steered the second car. F3 and F4 changed the first camera and F8 changed the second. The bridge supplied two cameras with complete HUD coverage in 550 of 587 sampled race updates. The original combined display covered 35 samples during initial loading and two samples around view changes. These are periodically sampled bridge states. They do not measure display FPS.

The packaged Metal renderer replayed all four bonnet and chase pairings at 1920 × 1080. Each replay used the two distinct live camera positions and the overlay from that update. Both player views were active in all four reports, each with 25 HD car textures, 212 HD scenery textures, 13 HD effect textures and zero GPU or parser errors. Pixel checks placed the divider at rows 534 through 544 at 1080p. The original HUD can draw over part of the divider.

## Scope

Build 18 passed 318 source regression tests and the geometry checks. Across builds 17 and 18, 39 Metal reports recorded zero GPU or live parser errors. This includes 24 reports from build 18. Live single-player Metal captures used short windows of changing state. The two-player Metal checks replayed individual samples. The [HD comparison tool](../NativePreview/Tests/README.md#private-hd-comparison) also checks synthetic viewport composition independently.

These checks leave complete two-player races, sustained displayed cadence, other course and weather combinations, transient HUD elements, smoke and palette effects open. Imported data, captures, saves and local comparison pages stay outside Git.
