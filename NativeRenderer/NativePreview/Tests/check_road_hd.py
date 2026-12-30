#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Compare packaged Metal output at a fixed, privately captured pose. No game input."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
PROFILES = {'Screamer': 'screamer1-original', 'Screamer 2': 'screamer2-3dfx-v1',
            'Screamer Rally': 'screamerrally-3dfx-v1'}


def refresh_legacy_assets(title, state, content, out):
    """Replay the stock import worker on a private copy of old captured data."""
    assets = state['assets']
    if title == 'Screamer Rally' or 'condition_variants' in assets:
        return
    source = Path(assets['cars_scene']).parent.parent
    if not (source / 'ram.bin').is_file():
        return
    job = out / 'capture'
    job.mkdir()
    if title == 'Screamer':
        runtime = ROOT / 'Games/screamer/Runtime'
        subprocess.run([sys.executable, '-B', runtime / 'Tools/export_dynamic.py',
                        '--ram', source / 'ram.bin', '--metadata', source / 'snapshot.json',
                        '--game-root', content / 'game', '--world-scene', assets['world_scene'],
                        '--output', job / 'Dynamic'], check=True, timeout=90)
        if (job / 'World/scene.json').is_file():
            assets['world_scene'] = str(job / 'World/scene.json')
        assets.update(cars_scene=str(job / 'Dynamic/scene.json'),
                      sky_texture=str(job / 'Dynamic/sky/texture.png'))
    else:
        import shutil
        runtime = ROOT / 'Games/screamer2/Runtime'
        sys.path.insert(0, str(runtime / 'bridge'))
        from guest_memory import Snapshot
        from s2_sky_assets import export_capture_sky
        import s2_sky_state
        for name in ('metadata.json', 'ram.bin'):
            shutil.copyfile(source / name, job / name)
        capture = Snapshot.load(job / 'ram.bin', job / 'metadata.json')
        assert capture.sha256 == assets['ram_sha256']
        subprocess.run([sys.executable, '-B', runtime / 'bridge/asset_jobs.py', '--job', job,
                        '--extractor', runtime / 'extractor', '--game-root', content / 'game'],
                       check=True, timeout=90)
        sky = export_capture_sky(capture, content / 'game', job)
        state['sky'] = s2_sky_state.state(capture, {
            capture.link(link, 4): capture.bytes(capture.link(link, 4), 4)
            for link in s2_sky_state.LINKS.values()})
        assets.update(world_scene=str(job / 'world/scene.json'), cars_scene=str(job / 'cars/scene.json'),
                      sky_texture=str(job / sky['path']))
    assets['condition_variants'] = json.loads((job / 'condition-variants.json').read_text())


def fixture(title, path, content, out):
    state = json.loads(path.read_text())
    assets = state['assets']
    if not state.get('camera') or not state.get('hud', {}).get('complete'):
        raise ValueError('Use a captured camera with complete original overlay coverage')
    if title == 'Screamer' and not Path(assets['world_scene']).is_file():
        track = int(state['track_id'])
        assets['world_scene'] = str(content / f'S1Scenes/track{track}/scene.json')
    refresh_legacy_assets(title, state, content, out)
    if title == 'Screamer 2' and not assets.get('sky_texture'):
        sys.path.insert(0, str(ROOT / 'Games/screamer2/Runtime/bridge'))
        from s2_sky_assets import export_sky
        sky = export_sky(content / 'game', state['track_id'], state.get('condition', 0), out)
        assets['sky_texture'] = str(out / sky['path'])
        state['sky'] = dict(kind='rally', enabled=True, ground_rgb=[64, 64, 64], flat_rgb=[0, 0, 0])
        state['diagnostic_ground_fill'] = True
    for name in ('world_scene', 'cars_scene', 'sky_texture'):
        Path(assets[name]).resolve(strict=True)
    Path(state['framebuffer']['path']).resolve(strict=True)
    for layer in state['hud'].get('layers', []):
        Path(layer['path']).resolve(strict=True)
    mode = 'attract' if state.get('mode') == 'attract' else 'race'
    state.update(diagnostic_capture_replay=True, running=True, status=mode, mode=mode,
                 profile=PROFILES[title], scene_epoch=assets['epoch'], error=None, asset_error=None)
    return state


def capture(binary, directory, state, name, flags, *, width=1920, height=1080, frames=2):
    # Replay only a copy, with a private input sink. Publish the identical
    # pose until the asynchronous scene load finishes and Metal has drawn.
    live = directory / 'state.json'
    report = directory / (name + '.json')
    image = directory / (name + '.png')
    def publish():
        stamp = time.monotonic_ns()
        state.update(seq=state['seq'] + 1, sample_monotonic_ns=stamp, published_monotonic_ns=stamp)
        tmp = live.with_suffix('.tmp')
        tmp.write_text(json.dumps(state))
        tmp.replace(live)
    publish()
    command = [binary, '--live', live, '--input', directory / 'sink.json', '--width', str(width),
               '--height', str(height), '--frames', str(frames), '--offscreen', image, '--report', report, *flags]
    with subprocess.Popen(command, env=dict(os.environ, SCREAMER_SUPPORT_DIRECTORY=str(directory))) as process:
        try:
            deadline = time.monotonic() + 60
            while process.poll() is None:
                if time.monotonic() > deadline:
                    raise TimeoutError(name)
                time.sleep(.02)
                publish()
        finally:
            if process.poll() is None:
                process.terminate()
    if process.returncode:
        raise subprocess.CalledProcessError(process.returncode, command)
    r = json.loads(report.read_text())
    assert not r['gpu_errors'] and not r['live_parse_errors'], r
    assert r['presentation_mode'] == 'native-world-with-original-HUD', r
    if '--conditions' in flags:
        preset = flags[flags.index('--conditions') + 1]
        assert r['original_' + preset + '_active'], r
        if preset == 'fog':
            assert not r['hd_sky_active']
    return {key: value for key, value in r.items() if key.startswith('hd_')}


def compare(title, directory, state):
    """Private, offline comparison with the guest framebuffer at its native aspect."""
    import base64
    fb = state['framebuffer']
    if (fb['width'], fb['height'], fb.get('format'), fb['stride']) != (640, 480, 'bgra8', 2560):
        return
    raw = Path(fb['path']).read_bytes()
    if len(raw) != 640 * 480 * 4:
        return
    reference = base64.b64encode(raw).decode('ascii')
    combined = 'tracks' if title == 'Screamer Rally' else 'both'
    html = """<!doctype html>
<html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<title>GAME · Metal comparison</title>
<style>
body{background:#101417;color:#f6f7f6;font:16px system-ui;margin:3vw auto;width:min(94vw,1440px)}
h1{letter-spacing:-.04em;font-size:2rem;margin:.4em 0}p{color:#c3c8cd;line-height:1.5}
section{position:relative;aspect-ratio:16/9;background:black;margin:1.2em 0}
canvas,img{position:absolute;inset:0;width:100%;height:100%;object-fit:contain}
#hd{clip-path:inset(0 0 0 var(--pos))}#bar{position:absolute;left:var(--pos);height:100%;border-left:2px solid #efb246}
nav{display:flex;gap:1.2em;align-items:center;flex-wrap:wrap}
input{flex:1;accent-color:#efb246;min-width:120px}select{background:#242b32;color:white;padding:.5em;border:0;font:inherit}
</style><h1>GAME</h1>
<p>Drag to compare the same captured camera. Select the original 4:3 image to check framing and overlays.</p>
<section id="stage" style="--pos:50%"><canvas id="guest" width="640" height="480" hidden></canvas>
<img id="left" alt="Baseline Metal" src="baseline.png"><img id="hd" alt="HD Metal" src="COMBINED.png"><div id="bar"></div></section>
<nav><select id="base" aria-label="Left image"><option value="baseline">Standard Metal</option>
<option value="original">Original framebuffer</option>EXTRA</select>
<input type="range" min="0" max="100" value="50" id="wipe" aria-label="Image divider"><strong>HD Metal</strong></nav>
<p>Private capture · 1920 × 1080 Metal render · Fixed pose, no physics playback. NOTE
The saved guest frame and pose can differ in timing. Use the center of the widescreen image for the 4:3 comparison.</p>
<script>
const get = id => document.getElementById(id);
const ctx=get('guest').getContext('2d'), pixels=ctx.createImageData(640,480), raw=atob('DATA');
for(let i=0;i<raw.length;i+=4){
 pixels.data[i]=raw.charCodeAt(i+2); pixels.data[i+1]=raw.charCodeAt(i+1);
 pixels.data[i+2]=raw.charCodeAt(i); pixels.data[i+3]=255;
}
ctx.putImageData(pixels,0,0);
get('wipe').oninput=e=>get('stage').style.setProperty('--pos',e.target.value+'%');
get('base').onchange=e=>{
 const original=e.target.value==='original';
 get('left').hidden=original; get('guest').hidden=!original;
 if(!original)get('left').src=e.target.value+'.png';
};
</script></html>"""
    extra = ('<option value="cars">HD cars only</option><option value="tracks">HD scenery only</option>'
             if combined == 'both' else '')
    note = ('This older capture uses the imported day sky and a neutral ground fill.'
            if state.get('diagnostic_ground_fill') else '')
    (directory / 'compare.html').write_text(html.replace('GAME', title).replace('COMBINED', combined)
                                           .replace('EXTRA', extra).replace('NOTE', note).replace('DATA', reference))


def check_split(binary, directory, state):
    # Controlled second viewpoint for the compositor only. The bridge has
    # separate tests for the guest camera addresses and two HUD halves.
    import copy
    probe = copy.deepcopy(state)
    first = probe['camera']
    first['projection'].update(height=237.6, cy=153.6)
    first['source_view'] = 'player_one'
    second = copy.deepcopy(first)
    second.update(source_view='player_two', camera_mode=3, hidden_instance_ids=[])
    second['position'][0] += 400
    blank = directory / 'empty.bgra'
    blank.write_bytes(bytes(640 * 480 * 4))
    probe.update(mode='race', status='race', race_flags=65, is_split_screen=True, is_attract=False,
                 second_camera=second, camera_mode=3,
                 hud=dict(complete=True, layers=[dict(path=str(blank), width=640, height=480, stride=2560)]))
    capture(binary, directory, probe, 'split', ['--hd-tracks'])
    assert json.loads((directory / 'split.json').read_text())['native_split_active'] is True


def course_scenes(title, content, directory):
    if title == 'Screamer':
        for number in range(1, 7):
            yield number, 'original', content / f'S1Scenes/track{number}/scene.json'
    elif title == 'Screamer 2':
        sys.path.insert(0, str(ROOT / 'Conditions'))
        from s2 import NIGHT_TRACKS, export_world
        from s2_sky_assets import archive_entry
        for index in range(7):
            for condition in ([0, 1] if index in NIGHT_TRACKS else [0]):
                label = 'night' if condition else 'day'
                output = directory / f'world-{index+1}-{label}'
                export_world(content / 'game', index, condition, output, archive_entry)
                yield index + 1, label, output / 'scene.json'


def check_courses(title, binary, content, directory):
    """Exercise the world banks separately from cameras and vehicle snapshots."""
    counts = {}
    for number, label, scene in course_scenes(title, content, directory):
        key = f'course-{number}-{label}'
        report = directory / (key + '.json')
        subprocess.run([binary, '--scene', scene, '--hd-tracks', '--frames', '1', '--width', '960',
                        '--height', '540', '--offscreen', directory / (key + '.png'),
                        '--report', report], check=True, timeout=45)
        data = json.loads(report.read_text())
        counts[key] = [data[name] for name in ('hd_scenery_textures', 'hd_terrain_batches')]
        assert data['hd_track_id'] == number - 1 and not data['gpu_errors'], key
        print(key, counts[key], flush=True)
    (directory / 'courses.json').write_text(json.dumps(counts, indent=2) + '\n')
    assert all(all(pair) for pair in counts.values()), counts


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--build', required=True, type=Path)
    p.add_argument('--output', required=True, type=Path)
    p.add_argument('--game', required=True, choices=PROFILES)
    p.add_argument('--state', required=True, type=Path)
    p.add_argument('--content', type=Path)
    p.add_argument('--check-4k', action='store_true',
                   help='Render 120 offscreen 3840x2160 frames at the captured pose')
    args = p.parse_args()
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=False)
    binary = args.build.resolve() / (args.game + '.app') / 'Contents/MacOS/RallyMetalPreview'
    content = args.content or Path.home() / 'Library/Application Support' / (args.game + ' Metal') / 'Content'
    state = fixture(args.game, args.state, content, out)
    road = args.game != 'Screamer Rally'
    results = {}
    cases = [('baseline', []), ('tracks', ['--hd-tracks'])]
    if road:
        cases.extend([('cars', ['--hd-cars']), ('both', ['--hd-tracks', '--hd-cars'])])
    for name, flags in cases:
        results[name] = capture(binary, out, state, name, flags)
        print(args.game, name, results[name], flush=True)
    if args.check_4k:
        flags = ['--hd-tracks'] + (['--hd-cars'] if road else [])
        results['4k'] = capture(binary, out, state, '4k', flags, width=3840, height=2160, frames=120)
        report = json.loads((out / '4k.json').read_text())
        assert (report['render_width'], report['render_height']) == (3840, 2160)
        assert report['native_world_frames'] >= 120 and report['hd_aa_active']
    compare(args.game, out, state)
    if args.game == 'Screamer 2':
        check_split(binary, out, state)
    if road:
        check_courses(args.game, binary, content, out)
    variants = state['assets'].get('condition_variants', {})
    for preset in ('night', 'fog'):
        if variants.get(preset, {}).get('available') and variants.get('original') != preset:
            flags = ['--hd-tracks', '--conditions', preset]
            if road:
                flags.append('--hd-cars')
            results[preset] = capture(binary, out, state, preset, flags)
    for name, flags in cases:
        hd = results[name]
        assert (hd['hd_car_textures'] > 0) == ('--hd-cars' in flags), hd
        for key in ('hd_scenery_textures', 'hd_terrain_batches', 'hd_interface_active', 'hd_aa_active'):
            assert bool(hd[key]) == ('--hd-tracks' in flags), (name, key, hd)
    assert (out / 'baseline.png').read_bytes() != (out / 'tracks.png').read_bytes()
    (out / 'summary.json').write_text(json.dumps(results, indent=2) + '\n')


if __name__ == '__main__':
    main()
