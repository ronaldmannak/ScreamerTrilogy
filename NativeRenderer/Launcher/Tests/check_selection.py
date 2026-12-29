#!/usr/bin/env python3
"""Validate the two production launch presets without running a game."""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import uuid


def compile_launcher(source, destination, regression=None):
    command = ['xcrun', 'clang', '-arch', 'arm64', '-mmacosx-version-min=12.0',
               '-fobjc-arc', '-O2', '-Wall', '-Wextra', '-Werror',
               '-framework', 'AppKit', '-framework', 'Foundation']
    if regression:
        command += ['-DLAUNCHER_SOURCE_FILE="' + str(source) + '"', str(regression)]
    else:
        command += [str(source)]
    subprocess.run(command + ['-o', str(destination)], check=True)


def check_dispatch(binary, output):
    """Use an isolated bundle and --dry-run; inert stubs are never executed."""
    app = output / 'Dispatch Check.app'
    contents = app / 'Contents'
    resources, macos = contents / 'Resources', contents / 'MacOS'
    resources.mkdir(parents=True)
    macos.mkdir()
    launcher = macos / 'GameLauncher'
    launcher.write_bytes(binary.read_bytes())
    launcher.chmod(0o755)
    (contents / 'Info.plist').write_bytes(plistlib.dumps({
        'CFBundleExecutable': 'GameLauncher', 'CFBundleIdentifier': 'local.screamer.selection-test',
        'CFBundlePackageType': 'APPL', 'CFBundleName': 'Dispatch Check'}))
    (resources / 'SelectionConfig.json').write_text(json.dumps({
        'game': 'screamer', 'title': 'Screamer',
        'support_name': 'Screamer Selection Regression ' + str(uuid.uuid4())}))
    classic = resources / 'Classic/Game.app/Contents/MacOS/GameLauncher'
    classic.parent.mkdir(parents=True)
    classic.symlink_to('/usr/bin/true')
    upgraded = macos / 'RallyMetalPreview'
    upgraded.symlink_to('/usr/bin/true')
    cases = [([], 'upgraded', upgraded, ['--window-resolution', '--widescreen', '--extended-distance']),
             (['--upgraded'], 'upgraded', upgraded, ['--window-resolution', '--widescreen', '--extended-distance']),
             (['--classic'], 'classic', classic, ['--no-settings', '--original-aspect', '--distance-level', '0'])]
    results = []
    for arguments, mode, executable, expected in cases:
        completed = subprocess.run([str(launcher), '--dry-run', *arguments],
                                   check=True, text=True, capture_output=True, timeout=10)
        actual = json.loads(completed.stdout)
        assert actual['executable'] == str(executable), actual
        assert actual['arguments'] == expected, actual
        assert actual['settings'] == {'mode': mode}, actual
        results.append({'mode': mode, 'arguments': actual['arguments'], 'passed': True})
    # A pack alone must never enable replacements. Use a private profile so the
    # user's own launch settings cannot influence the result.
    profile = output / 'test-options'
    profile.mkdir()
    pack = resources / 'RallyCarsHD'
    pack.mkdir()
    terrain = resources / 'RallyTracksHD'
    terrain.mkdir()
    for game, installed, choice, mode, expected in [
            ('screamerrally', False, True, 'upgraded', False),
            ('screamerrally', True, None, 'upgraded', False),
            ('screamerrally', True, False, 'upgraded', False),
            ('screamerrally', True, 'true', 'upgraded', False),
            ('screamerrally', True, 1, 'upgraded', False),
            ('screamerrally', True, True, 'classic', False),
            ('screamer', True, True, 'upgraded', False),
            ('screamer2', True, True, 'upgraded', False),
            ('screamerrally', True, True, 'upgraded', True)]:
        (resources / 'SelectionConfig.json').write_text(json.dumps({
            'game': game, 'title': 'Test', 'support_name': 'Selection Test'}))
        (pack / 'manifest.json').write_text(json.dumps({
            'format': 'rally-cars-rgba8-8x-v1' if installed else 'unsupported'}))
        (terrain / 'manifest.json').write_text(json.dumps({
            'format': 'rally-terrain-v1' if installed else 'unsupported'}))
        settings = {'mode': mode}
        if choice is not None:
            settings['hd_tracks'] = choice
            settings['hd_cars'] = choice
        (profile / 'LaunchOptions.json').write_text(json.dumps(settings))
        plan = json.loads(subprocess.check_output(
            [launcher, '--dry-run', '--support-directory', profile], timeout=10))
        assert ('--hd-cars' in plan['arguments']) == expected, plan
        assert ('--hd-tracks' in plan['arguments']) == expected, plan
        assert plan['settings']['mode'] == mode, plan
    for flag in ('cars', 'tracks'):
        (profile / 'LaunchOptions.json').write_text(json.dumps({'mode': 'upgraded', 'hd_' + flag: True}))
        plan = json.loads(subprocess.check_output(
            [launcher, '--dry-run', '--support-directory', profile], timeout=10))
        assert [s for s in plan['arguments'] if s.startswith('--hd-')] == ['--hd-' + flag], plan
    road = resources / 'RoadHD'
    road.mkdir()
    for game in ('screamer', 'screamer2'):
        (resources / 'SelectionConfig.json').write_text(json.dumps({
            'game': game, 'title': 'Test', 'support_name': 'Selection Test'}))
        for mode, cars, tracks, expected in [
                ('classic', True, True, []), ('upgraded', 1, 'true', []),
                ('upgraded', True, False, ['--hd-cars']),
                ('upgraded', False, True, ['--hd-tracks']),
                ('upgraded', True, True, ['--hd-cars', '--hd-tracks'])]:
            (profile / 'LaunchOptions.json').write_text(json.dumps({
                'mode': mode, 'hd_cars': cars, 'hd_tracks': tracks}))
            for version in ('rally-terrain-v1', 'road-hd-v1'):
                (road / 'manifest.json').write_text(json.dumps({'format': version}))
                plan = json.loads(subprocess.check_output(
                    [launcher, '--dry-run', '--support-directory', profile], timeout=10))
                assert [s for s in plan['arguments'] if s.startswith('--hd-')] == (
                    expected if version == 'road-hd-v1' else []), plan
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--classic-root', type=Path, default=Path('/Applications'))
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--launcher-source', type=Path,
                        help='Production Launcher.m path; useful when running staged tests')
    args = parser.parse_args()
    root = Path(__file__).resolve().parent
    source = (args.launcher_source or root.parent / 'Launcher.m').resolve(strict=True)
    args.output.mkdir(parents=True, exist_ok=False)
    binary = args.output / 'check'
    compile_launcher(source, binary, root / 'SelectionRegression.m')
    launcher = args.output / 'production-launcher'
    compile_launcher(source, launcher)
    dispatch = check_dispatch(launcher, args.output)
    games = [('screamer', 'Screamer'), ('screamer2', 'Screamer 2'),
             ('screamerrally', 'Screamer Rally')]
    results = []
    for game, title in games:
        resources = args.output / game
        resources.mkdir()
        original = args.classic_root / (title + '.app/Contents/Resources/SelectionBackground.png')
        (resources / original.name).symlink_to(original.resolve(strict=True))
        (resources / 'SelectionConfig.json').write_text(json.dumps({'game': game, 'title': title}))
        subprocess.run([str(binary), str(resources), str(resources / 'chosen.json'),
                        str(resources / 'view.png')], check=True, timeout=15)
        results.append({'game': game, 'passed': True, 'artwork': str(original),
                        'previews': ['view-classic.png', 'view.png']})
        if game == 'screamerrally':
            pack = resources / 'RallyCarsHD'
            pack.mkdir()
            (pack / 'manifest.json').write_text(json.dumps({'format': 'rally-cars-rgba8-8x-v1'}))
            terrain = resources / 'RallyTracksHD'
            terrain.mkdir()
            (terrain / 'manifest.json').write_text(json.dumps({'format': 'rally-terrain-v1'}))
        else:
            road = resources / 'RoadHD'
            road.mkdir()
            (road / 'manifest.json').write_text(json.dumps({'format': 'road-hd-v1'}))
        subprocess.run([binary, resources, resources / 'pack-choices.json',
                        resources / 'pack.png', '--expect-pack'], check=True, timeout=15)
        results[-1]['previews'].append('pack.png')
    report = {'passed': True, 'games': results, 'dispatch': dispatch,
              'checks': ['Exactly two modes with no extra controls in standard builds',
                         'Car and track textures require separate compatible packs and explicit opt-ins',
                         'Mode descriptions change and wrapping copy fits',
                         'Legacy graphics preferences ignored; saved mode preserved',
                         'Standard builds persist only mode',
                         'Cancel and Quit leave pending choices unchanged',
                         'Upgraded always uses window pixels, widescreen, and full track',
                         'Classic always uses original aspect and draw distance',
                         'Controls inside view bounds'],
              'source_sha256': hashlib.sha256(source.read_bytes()).hexdigest(),
              'scope': 'Production AppKit selection view and dry-run dispatch only; no game process, game input, or desktop screen capture'}
    (args.output / 'summary.json').write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(report, indent=2))


if __name__ == '__main__':
    main()
