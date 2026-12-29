# SPDX-License-Identifier: GPL-3.0-only
"""Stage public artwork or private ground detail maps before signing."""
import hashlib
import json
import sys
from pathlib import Path
import shutil
import struct
import tempfile


ART = Path(__file__).resolve().parents[2] / 'RallyArtwork'
sys.path.insert(0, str(ART))
from rally_art import PUBLIC_ART, ROAD_ART


def stage_public_art(output, *, road=False):
    output.mkdir()
    for name, digest in (ROAD_ART if road else PUBLIC_ART).items():
        source = ART / 'Art' / name
        data = source.read_bytes()
        if source.is_symlink() or hashlib.sha256(data).hexdigest() != digest:
            raise ValueError('Unreviewed artwork ' + name)
        (output / name).write_bytes(data)
    (output / 'manifest.json').write_text(json.dumps({'format': 'road-hd-v1' if road else 'rally-terrain-v1'}))


def compile_tracks(kit, output):
    kit = Path(kit).resolve(strict=True)
    output = Path(output).absolute()
    if output.exists() or output.is_symlink():
        raise ValueError('Use a fresh track pack destination')
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as work:
        stage = Path(work) / 'RallyTracksHD'
        stage.mkdir()
        for name in ('gravel.png', 'verge.png'):
            source = kit / 'Art' / name
            if (not source.is_file() or not source.resolve().is_relative_to(kit)
                    or source.stat().st_size > 16 * 1024**2):
                raise ValueError('Invalid track tile ' + name)
            with source.open('rb') as file:
                header = file.read(24)
            if len(header) != 24 or header[:8] != b'\x89PNG\r\n\x1a\n' or header[12:16] != b'IHDR':
                raise ValueError('Expected PNG tile ' + name)
            w, h = struct.unpack('>II', header[16:])
            if w != h or not 512 <= w <= 2048:
                raise ValueError('Expected a square tile of 512 to 2048 pixels')
            shutil.copyfile(source, stage / name)
        (stage / 'manifest.json').write_text(json.dumps({'format': 'rally-terrain-v1'}))
        stage.rename(output)
