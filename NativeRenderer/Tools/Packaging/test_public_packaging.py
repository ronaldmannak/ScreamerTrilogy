"""Public packaging must not accept old app payloads or captured scenes."""
import importlib.util
import json
import plistlib
import sys
from pathlib import Path
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parent


def load(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / (name + '.py'))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


with mock.patch.object(sys, 'path', [str(ROOT), *sys.path]):
    builder = load('build_public')
    verifier = load('verify_public')
    selection = load('bundle_selection')
    release = load('notarize_public')


class PublicPackagingTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.base = Path(self.temporary.name)
        self.app = self.base / 'Public.app'
        self.resources = self.app / 'Contents/Resources'
        self.resources.mkdir(parents=True)
        (self.resources / 'SelectionConfig.json').write_text(json.dumps({'requires_import': True, 'game': 'screamer'}))
        builder.bootstrap_scene(self.resources / 'Scene')

    def test_car_pack_is_private(self):
        (self.resources / 'RallyCarsHD').mkdir()
        with self.assertRaises(ValueError):
            verifier.verify_public(self.app)

    def test_reviewed_terrain_is_rally_only_and_immutable(self):
        sys.path.insert(0, str(ROOT.parent / 'RallyTextures'))
        from track_pack import stage_public_art
        pack = self.resources / 'RallyTracksHD'
        stage_public_art(pack)
        with self.assertRaises(ValueError):
            verifier.verify_public(self.app)
        (self.resources / 'SelectionConfig.json').write_text(json.dumps({
            'requires_import': True, 'game': 'screamerrally'}))
        self.assertTrue(verifier.verify_public(self.app)['requires_import'])
        (pack / 'gravel.png').write_bytes(b'unverified texture')
        with self.assertRaises(ValueError):
            verifier.verify_public(self.app)

    def test_road_materials_are_separate_and_immutable(self):
        sys.path.insert(0, str(ROOT.parent / 'RallyTextures'))
        from track_pack import stage_public_art
        folder = self.resources / 'RoadHD'
        stage_public_art(folder, road=True)
        for game in ('screamer', 'screamer2', 'screamerrally'):
            (self.resources / 'SelectionConfig.json').write_text(json.dumps({
                'requires_import': True, 'game': game}))
            if game == 'screamerrally':
                with self.assertRaises(ValueError):
                    verifier.verify_public(self.app)
            else:
                self.assertEqual(verifier.verify_public(self.app)['game'], game)
        (self.resources / 'SelectionConfig.json').write_text(json.dumps({
            'requires_import': True, 'game': 'screamer'}))
        (folder / 'interior.png').write_bytes(b'unverified')
        with self.assertRaisesRegex(ValueError, 'Unreviewed'):
            verifier.verify_public(self.app)

    def tearDown(self):
        self.temporary.cleanup()

    def test_public_verification_rejects_bundled_game_flag_even_if_import_is_enabled(self):
        (self.resources / 'SelectionConfig.json').write_text(json.dumps({
            'requires_import': True, 'bundled_content': True, 'game': 'screamer'}))
        with self.assertRaisesRegex(ValueError, 'import'):
            verifier.verify_public(self.app)

    def test_public_names_are_plain_and_support_folders_are_stable(self):
        for game, title in [('screamer', 'Screamer'), ('screamer2', 'Screamer 2'),
                            ('screamerrally', 'Screamer Rally')]:
            with self.subTest(game=game):
                product = builder.product_metadata(game)
                self.assertEqual(product['filename'], title + '.app')
                self.assertEqual(product['display_name'], title)
                self.assertEqual(product['support_name'], title + ' Metal')

    def test_private_selection_keeps_old_support_folder_after_rename(self):
        for game, title in [('screamer', 'Screamer'), ('screamer2', 'Screamer 2'),
                            ('screamerrally', 'Screamer Rally')]:
            with self.subTest(game=game):
                renamed = selection.selection_profile(title, game)
                previous = selection.selection_profile(title + ' Metal', game)
                self.assertEqual(renamed, previous)
                self.assertEqual(renamed['title'], title)
                self.assertEqual(renamed['support_name'], title + ' Metal')

    def test_owned_data_builder_titles_are_plain(self):
        import ast
        path = ROOT.parents[1] / 'Games/build_game.py'
        definitions = ast.parse(path.read_text()).body
        games = next(ast.literal_eval(node.value) for node in definitions
                     if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == 'GAMES' for t in node.targets))
        self.assertEqual(games['screamer'][0], 'Screamer')
        self.assertEqual(games['screamer2'][0], 'Screamer 2')
        rally = (ROOT.parents[1] / 'build_playable.py').read_text()
        strings = [node.value for node in ast.walk(ast.parse(rally)) if isinstance(node, ast.Constant) and isinstance(node.value, str)]
        self.assertIn('Screamer Rally.app', strings)
        self.assertNotIn('Screamer Rally Metal.app', strings)

    def test_importable_bundles_include_session_cache_next_to_engine_launcher(self):
        for game in builder.GAMES:
            resources = self.base / game
            resources.mkdir()
            builder.runtime_sources(resources, game)
            folder = 'Tools' if game == 'screamer' else 'Execution'
            self.assertEqual((resources / 'Live' / folder / 'session_cache.py').read_bytes(),
                             (builder.ROOT / 'Tools/Execution/session_cache.py').read_bytes())

    def test_authored_placeholder_is_allowed(self):
        report = verifier.verify_public(self.app)
        self.assertFalse(report['original_game_payloads_found'])
        self.assertEqual(report['file_count'], 4)

    def test_original_game_files_are_rejected(self):
        for name in ('STARTH.EXE', 'SCREAM.gog', 'GLIDE2X.OVL', 'SelectionBackground.png', 'GameIcon.icns'):
            with self.subTest(name=name):
                path = self.resources / name
                path.write_bytes(b'not a real game file')
                with self.assertRaises(ValueError):
                    verifier.verify_public(self.app)
                path.unlink()

    def test_credential_files_and_disguised_key_material_are_rejected(self):
        key = b'-----BEGIN ' + b'PRIVATE KEY-----\n' + b'Z' * 64
        for name in ('AuthKey_example.p8', 'cert.P12', 'profile.keychain-db', '.env.local', 'renamed.txt'):
            with self.subTest(name=name):
                path = self.resources / name
                path.write_bytes(key if name == 'renamed.txt' else b'test')
                with self.assertRaises(ValueError) as failure:
                    verifier.verify_public(self.app)
                self.assertNotIn(name, str(failure.exception))
                self.assertNotIn('ZZZ', str(failure.exception))
                path.unlink()

    def test_distribution_signatures_use_the_runtime_and_secure_timestamps(self):
        with mock.patch.object(builder, 'run') as run:
            builder.sign(self.app, 'identity')
            run.assert_called_once_with('/usr/bin/codesign', '--force', '--sign', 'identity',
                                        '--options', 'runtime', '--timestamp', self.app)

    def test_developer_identity_requires_unique_application_certificate(self):
        first, second = 'A' * 40, 'B' * 40
        listing = f'1) {first} "Developer ID Application: Example"\n2) {second} "Apple Development: Test"'
        with mock.patch.object(builder.subprocess, 'check_output', return_value=listing):
            self.assertEqual(builder.developer_identity('auto'), first)
            with self.assertRaises(ValueError):
                builder.developer_identity(second)
        with mock.patch.object(builder.subprocess, 'check_output',
                               return_value=listing.replace('Apple Development', 'Developer ID Application')):
            with self.assertRaises(ValueError):
                builder.developer_identity('auto')
            self.assertEqual(builder.developer_identity(second.lower()), second)

    def test_distribution_rejects_unsigned_or_mixed_team_nested_code(self):
        good = ('CodeDirectory v=20500 size=455 flags=0x10000(runtime)\n'
                'TeamIdentifier=ABCDEFGHIJ\nAuthority=Developer ID Application: Example\nTimestamp=Now')
        with mock.patch.object(release.subprocess, 'run') as inspect:
            inspect.return_value.stderr = good
            self.assertEqual(release.signature(self.app), 'ABCDEFGHIJ')
            with self.assertRaises(ValueError):
                release.signature(self.app, 'OTHERTEAM1')
            for missing in ('runtime', 'Timestamp=', 'Authority=Developer ID Application:', 'TeamIdentifier='):
                inspect.return_value.stderr = good.replace(missing, '')
                with self.assertRaises(ValueError):
                    release.signature(self.app)

    def test_notary_uses_only_keychain_and_suppresses_diagnostics(self):
        with mock.patch.object(release.subprocess, 'run') as invoke:
            invoke.return_value.returncode = 1
            invoke.return_value.stderr = b'private remark'
            with self.assertRaises(RuntimeError) as failure:
                release.notary('LocalProfile', True, 'history')
            self.assertNotIn('private remark', str(failure.exception))
            command = invoke.call_args.args[0]
            self.assertIn('--keychain', command)
            self.assertEqual(command[command.index('--keychain-profile') + 1], 'LocalProfile')
            self.assertTrue({'--key', '--key-id', '--issuer', '--password'}.isdisjoint(command))
            self.assertTrue(invoke.call_args.kwargs['capture_output'])

    def test_build_metadata_cannot_redirect_an_upload(self):
        entry = dict(game='screamer', app='Screamer.app', signing='developer-id', original_game_data=False)
        with mock.patch.object(release, 'notary') as apple:
            for changes in (dict(app='../private.app'), dict(original_game_data=True), dict(signing='ad-hoc')):
                (self.base / 'public-build.json').write_text(json.dumps(
                    dict(schema='screamer-public-build/v1', applications=[dict(entry, **changes)])))
                with self.assertRaises(ValueError):
                    release.publish(self.base, 'LocalProfile', False)
            apple.assert_not_called()

    def test_renamed_asset_directories_are_rejected(self):
        for name in ('game', 'Cars', 'S1Scenes', 'Replay', 'textures', 'Captures'):
            with self.subTest(name=name):
                path = self.resources / name
                path.mkdir()
                with self.assertRaises(ValueError):
                    verifier.verify_public(self.app)
                path.rmdir()

    def test_captured_mesh_cannot_replace_bootstrap(self):
        (self.resources / 'Scene/vertices.bin').write_bytes(b'captured mesh')
        with self.assertRaisesRegex(ValueError, 'differs from authored'):
            verifier.verify_public(self.app)

    def test_extra_bootstrap_assets_are_rejected(self):
        (self.resources / 'Scene/sky.png').write_bytes(b'texture')
        with self.assertRaisesRegex(ValueError, 'unexpected files'):
            verifier.verify_public(self.app)

    def test_external_symlink_is_rejected(self):
        outside = self.base / 'private'
        outside.write_text('private')
        (self.resources / 'outside').symlink_to(outside)
        with self.assertRaisesRegex(ValueError, 'escapes'):
            verifier.verify_public(self.app)

    def test_minimum_macos_matches_newest_private_binary(self):
        macos = self.app / 'Contents/MacOS'
        macos.mkdir()
        for name in ('GameLauncher', 'dosbox'):
            (macos / name).write_bytes(bytes.fromhex('cffaedfe') + b'authored-test')
        def otool(arguments, **unused):
            version = '27.10' if Path(arguments[-1]).name == 'dosbox' else '27.2'
            return mock.Mock(stdout='Load command 1\n cmd LC_BUILD_VERSION\n platform 1\n minos ' + version + '\n')
        with mock.patch.object(builder.subprocess, 'run', side_effect=otool):
            result = builder.minimum_macos(self.app)
        self.assertEqual(result['minimum_macos'], '27.10')
        self.assertEqual(len(result['binaries']), 2)

    def test_older_runtime_keeps_product_minimum_and_actual_binary_metadata(self):
        (self.resources / 'native').write_bytes(bytes.fromhex('cffaedfe'))
        with mock.patch.object(builder.subprocess, 'run', return_value=mock.Mock(stdout='    minos 27.0\n')):
            result = builder.minimum_macos(self.app)
        self.assertEqual(result['minimum_macos'], '27.2')
        self.assertEqual(result['binaries'][0]['minimum_macos'], '27.0')

    def test_private_selection_declares_product_minimum_before_outer_signing(self):
        info = self.app / 'Contents/Info.plist'
        info.write_bytes(plistlib.dumps({'CFBundleDisplayName': 'Screamer',
                                         'CFBundleIdentifier': 'local.test',
                                         'LSMinimumSystemVersion': '12.0'}))
        classic = self.base / 'Classic.app'
        resources = classic / 'Contents/Resources'
        resources.mkdir(parents=True)
        (classic / 'Contents/MacOS').mkdir()
        (classic / 'Contents/MacOS/GameLauncher').touch()
        (resources / 'SelectionBackground.png').touch()
        (resources / 'game-profile.json').write_text(
            json.dumps({'key': 'screamer', 'program': 'STARTH.EXE'}))
        macos = self.app / 'Contents/MacOS'
        macos.mkdir()
        (macos / 'GameLauncher').touch()
        (macos / 'dosbox').write_bytes(bytes.fromhex('cffaedfe'))
        with mock.patch.object(selection, 'run'), mock.patch.object(
                selection.subprocess, 'run', return_value=mock.Mock(stdout='    minos 26.4\n')):
            selection.bundle_selection(self.app, classic, 'screamer')
        self.assertEqual(plistlib.loads(info.read_bytes())['LSMinimumSystemVersion'], '27.2')

    def test_missing_deployment_information_fails_the_build(self):
        (self.resources / 'native').write_bytes(bytes.fromhex('cffaedfe'))
        with mock.patch.object(builder.subprocess, 'run', return_value=mock.Mock(stdout='')):
            with self.assertRaisesRegex(ValueError, 'No macOS deployment target'):
                builder.minimum_macos(self.app)

    def test_minimum_macos_updates_nested_app_declarations(self):
        info = self.app / 'Contents/Info.plist'
        info.write_bytes(plistlib.dumps({'LSMinimumSystemVersion': '12.0'}))
        nested = self.resources / 'Classic/Game.app/Contents/Info.plist'
        nested.parent.mkdir(parents=True)
        nested.write_bytes(plistlib.dumps({'LSMinimumSystemVersion': '12.0'}))
        builder.declare_minimum_macos(self.app, '27.2')
        self.assertEqual(plistlib.loads(info.read_bytes())['LSMinimumSystemVersion'], '27.2')
        self.assertEqual(plistlib.loads(nested.read_bytes())['LSMinimumSystemVersion'], '27.2')

    def test_engine_resources_are_allowlisted(self):
        source = self.base / 'input-resources'
        (source / 'shaders/interpolation').mkdir(parents=True)
        (source / 'shaders/interpolation/sharp.glsl').write_text('// runtime shader')
        for name in ('game', 'Scene', 'Cars', 'Classic', 'Python', 'S1Scenes'):
            (source / name).mkdir()
            (source / name / 'private.data').write_text('must not copy')
        (source / 'SelectionBackground.png').write_text('must not copy')
        output = self.base / 'resources-out'
        builder.filtered_engine_resources(source, output)
        self.assertEqual(sorted(p.name for p in output.iterdir()), ['shaders'])
        self.assertTrue((output / 'shaders/interpolation/sharp.glsl').is_file())


if __name__ == '__main__':
    unittest.main()
