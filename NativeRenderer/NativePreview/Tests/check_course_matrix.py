#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Offline world/sky smoke tests using a private import and a captured Day pose.

Only the course and condition banks are exercised here. The pose supplies the
live protocol and existing vehicle identities. No simulation or HUD is tested.
All decoded data and rendered frames must stay in the private output folder.
"""
import argparse
import copy
import json
from pathlib import Path
import struct
import sys

from check_road_hd import ROOT, PROFILES, capture, fixture


def rally_world(game, index, folder):
    """Rally shares the world bank across all three conditions."""
    from original_3dfx import RawAssets, archive_entry
    from s2 import NightWorld
    from sky_assets import export_sky
    folder.mkdir()
    (folder / 'textures').mkdir()
    number = index + 1
    archive = game / f'GFX/MAP{number}2.DAT'
    env = game / f'GFX/ENVP{number}02.DAT'

    def read(ext):
        return archive_entry(archive, f'MAP{number}{ext}')[0]

    assets = RawAssets(read('H.UNR'), read('.MLB'), read('.HIC'), folder,
                       env_mlb=archive_entry(env, 'ENV.MLB')[0],
                       env_hic=archive_entry(env, 'ENV.HIC')[0])
    scene = NightWorld(assets, read('H.MMP'), folder, track_id=index, condition=0,
                       provenance={'source': 'Offline Rally course check', 'archive': archive.name}).export()
    # Use the production scene type for the HD material selector.
    scene.update(title='Screamer Rally: captured original track', sky=export_sky(game, index, 0, folder))
    (folder / 'scene.json').write_text(json.dumps(scene))
    return folder / 'scene.json', folder / scene['sky']['path']


def course_pose(scene_path):
    """Look down on a gently sloped triangle near the middle of a large batch."""
    scene = json.loads(scene_path.read_text())
    vertices = (scene_path.parent / scene['vertices']['file']).read_bytes()
    indices = (scene_path.parent / scene['indices']['file']).read_bytes()
    stride = scene['vertices']['stride']
    for batch in sorted(scene['batches'], key=lambda b: -b['index_count']):
        if batch.get('blend') or batch.get('alpha_test') or batch.get('transform_frames'):
            continue
        start, count = batch['first_index'], batch['index_count']
        for offset in range(start + 3 * (count // 6), start + count, 3):
            ids = struct.unpack_from('<3I', indices, 4 * offset)
            points = [struct.unpack_from('<3f', vertices, stride * i) for i in ids]
            a, b, c = points
            area = abs((b[0]-a[0])*(c[2]-a[2]) - (b[2]-a[2])*(c[0]-a[0]))
            if area < 10000 or (max(p[1] for p in points)-min(p[1] for p in points))**2 > area:
                continue
            x, y, z = (sum(axis) / 3 for axis in zip(*points))
            return [x, y + 1250, z + 2600]
    raise ValueError('No suitable ground triangle')


def course_state(title, base, content, index, folder):
    from s2 import NIGHT_TRACKS, export_world
    from s2_sky_assets import archive_entry, export_sky
    from original_glide_fog import original_glide_fog
    state = copy.deepcopy(base)
    assets = state['assets']
    cars = assets['cars_scene']
    game = content / 'game'
    variants = dict(schema='screamer-original-conditions/v1', original='day',
                    night=dict(available=False), fog=dict(available=False))
    if title == 'Screamer Rally' and index == 2:
        # The China HD pack identifies individual textures by the PNG hashes
        # from the live Glide extractor. The offline MLB export has different
        # texture extents and cannot exercise the authored replacements.
        world = Path(assets['world_scene'])
        sky = Path(assets['sky_texture'])
        variants = assets['condition_variants']
        assert variants['night']['available'] and variants['fog']['available']
    elif title == 'Screamer':
        from s1_sky import export_sky as first_sky
        number = index + 1
        world = content / f'S1Scenes/track{number}/scene.json'
        first_sky(game, number, folder / 'sky')
        sky = folder / 'sky/texture.png'
        if number == 1:
            variants['night'] = assets['condition_variants']['night']
            assert variants['night']['available']
        if number == 4:
            variants['original'] = 'night'
        state['track_id'] = number
    else:
        state['track_id'] = index
        day = folder / 'day'
        if title == 'Screamer 2':
            export_world(game, index, 0, day, archive_entry)
            sky = day / export_sky(game, index, 0, day)['path']
            world = day / 'scene.json'
            night_available = index in NIGHT_TRACKS
        else:
            from sky_assets import export_sky as rally_sky
            game = game / 'SR'
            world, sky = rally_world(game, index, day)
            night_available = index != 6
        if night_available:
            if title == 'Screamer 2':
                night = folder / 'night'
                export_world(game, index, 1, night, archive_entry)
                dark_world = night / 'scene.json'
                dark_sky = night / export_sky(game, index, 1, night)['path']
            else:
                dark_world = world
                dark_sky = day / rally_sky(game, index, 1, day)['path']
            variants['night'] = dict(available=True, world_scene=str(dark_world), cars_scene=cars,
                sky_texture=str(dark_sky), sky=dict(kind='rally', enabled=True, ground_rgb=[0]*3, flat_rgb=[0]*3),
                night_fog=dict(enabled=title != 'Screamer 2' or index != 3, near=6000, far=35000))
        if title == 'Screamer Rally' or index != 6:
            variants['fog'] = dict(available=True, world_scene=str(world), cars_scene=cars,
                sky=dict(kind='rally', enabled=False, ground_rgb=[184,188,184], flat_rgb=[184,188,184]),
                glide_fog=original_glide_fog())
    assets.update(world_scene=str(world), sky_texture=str(sky), condition_variants=variants)
    position = course_pose(world)
    state['camera'].update(position=position, origin=position, angles=[0, 0, 0],
                           rotation=[-1,0,0, 0,-.96,.28, 0,-.28,-.96])
    blank = folder / 'transparent.bgra'
    blank.write_bytes(bytes(4))
    state.update(is_attract=False, hud=dict(complete=True, layers=[
        dict(width=1, height=1, stride=4, path=str(blank))]))
    state.pop('mirror_camera', None)
    return state


def check_course(title, binary, base, content, index, folder):
    folder.mkdir()
    state = course_state(title, base, content, index, folder)
    variants = state['assets']['condition_variants']
    results = {}
    for preset in ('original', 'night', 'fog'):
        if preset != 'original' and not variants[preset]['available']:
            continue
        flags = ['--hd-tracks']
        if preset != 'original':
            flags.extend(['--conditions', preset])
        hd = capture(binary, folder, state, preset, flags)
        assert hd['hd_track_id'] == index, hd
        assert hd['hd_scenery_textures'] and hd['hd_terrain_batches'] and hd['hd_aa_active'], hd
        if preset != 'original':
            assert (folder / (preset+'.png')).read_bytes() != (folder / 'original.png').read_bytes()
        results[preset] = hd
        print(title, index+1, preset, hd['hd_scenery_textures'], hd['hd_terrain_batches'], flush=True)
    (folder / 'results.json').write_text(json.dumps(results, indent=2))
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--game', required=True, choices=PROFILES)
    parser.add_argument('--state', required=True, type=Path)
    parser.add_argument('--content', type=Path)
    args = parser.parse_args()
    sys.path[:0] = [str(ROOT / p) for p in ('Conditions', 'Games/screamer2/Runtime/bridge',
                                             'Games/screamer/Runtime/Tools', 'extractor')]
    out = args.output.resolve()
    out.mkdir(parents=True, exist_ok=False)
    binary = args.build.resolve() / (args.game + '.app') / 'Contents/MacOS/RallyMetalPreview'
    content = (args.content or Path.home() / 'Library/Application Support' / (args.game+' Metal') / 'Content').resolve()
    base = fixture(args.game, args.state, content, out)
    if base.get('is_split_screen') or base['assets']['condition_variants']['original'] != 'day':
        parser.error('Use a single-player Day capture')
    if args.game == 'Screamer' and base['track_id'] != 1:
        parser.error('Screamer needs a Palm Town Day capture for its matching Night bank')
    if args.game == 'Screamer Rally' and base['track_id'] != 2:
        parser.error('Rally needs a China Day capture for its texture-specific HD pack')
    results = {}
    errors = []
    for index in range(6 if args.game == 'Screamer' else 7):
        try:
            results[index+1] = check_course(args.game, binary, base, content, index, out / str(index+1))
        except Exception as exc:
            import traceback
            traceback.print_exc()
            errors.append((index+1, str(exc)[:100]))
    (out / 'summary.json').write_text(json.dumps(results, indent=2))
    if errors:
        raise RuntimeError(errors)


if __name__ == '__main__':
    main()
