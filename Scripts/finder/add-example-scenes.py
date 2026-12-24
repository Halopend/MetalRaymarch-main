#!/usr/bin/env python3
"""Copy Finder-selected scenes into the examples used by future builds."""
from contextlib import contextmanager
from pathlib import Path
import gzip
import shutil
import subprocess
import sys
import tempfile

DESTINATION = Path(__file__).resolve().parents[2] / 'Threshold' / 'Examples' / 'Scenes'
ACCESS_HELPER = Path(__file__).with_name('authorize-scene.swift')


@contextmanager
def open_scene(source):
    try:
        stream = source.open('rb')
    except PermissionError:
        # The process presenting NSOpenPanel must also read the selected file:
        # passing its path back to Python does not transfer the access grant.
        with tempfile.TemporaryDirectory(prefix='threshold-scene-access-') as directory:
            staged = Path(directory) / source.name
            result = subprocess.run(
                ['/usr/bin/swift', str(ACCESS_HELPER), str(source.absolute()), str(staged)],
                capture_output=True, text=True, check=False)
            if result.returncode == 2:
                raise OSError('File selection cancelled; scene was not added.')
            if result.returncode:
                detail = result.stderr.strip() or 'The file access helper failed.'
                raise OSError(f'Could not authorize scene access: {detail}')
            with staged.open('rb') as stream:
                yield stream
    else:
        with stream:
            yield stream


def carries_metal(data):
    """Whether a scene file holds Metal source of its own.

    A scene is gzip around JSON, or plain JSON. One in the earlier private
    envelope cannot be read here and counts as carrying source, so it is
    never taken for a managed scene.
    """
    if data.startswith(b'THRSCN'):
        return True
    if data.startswith(b'\x1f\x8b'):
        try:
            data = gzip.decompress(data)
        except (OSError, EOFError):
            return True
    return b'"metalSource"' in data


def dialog(message, error=False):
    subprocess.run(['/usr/bin/osascript', '-e',
                    'on run argv\n display dialog (item 1 of argv) buttons {"OK"} default button "OK"' +
                    (' with icon caution' if error else '') + '\nend run', message], check=False)


def main(paths):
    copied, skipped, carrying = [], [], []
    if not DESTINATION.is_dir():
        dialog(f'Example scenes folder not found: {DESTINATION}', True)
        return 1
    for name in paths:
        source = Path(name)
        if source.suffix.lower() not in ('.thresh', '.threshx', '.threshscene', '.threshmp'):
            skipped.append(f'{source.name}: not a Threshold scene file')
            continue
        # Examples ship with the canonical extension; legacy aliases are renamed.
        # The extension says what the file holds: `.thresh` is a managed scene
        # with references only, `.threshx` carries its Metal source. A file
        # that carries source is therefore added as `.threshx`, whatever it
        # was called; Scripts/manage_bundled_scenes.sh turns it into a managed
        # scene and writes its formula out as a formula file.
        managed = DESTINATION / (source.stem + '.thresh')
        embedded = DESTINATION / (source.stem + '.threshx')
        try:
            # Avoid requesting source access when this example is already present.
            if managed.exists() or embedded.exists():
                skipped.append(f'{source.name}: already exists')
                continue
            with open_scene(source) as src:
                data = src.read()
            target = embedded if carries_metal(data) else managed
            # Exclusive creation protects existing examples, including concurrent copies.
            with target.open('xb') as dst:
                try:
                    dst.write(data)
                except Exception:
                    dst.close()
                    target.unlink(missing_ok=True)
                    raise
            copied.append(source.name)
            if target == embedded:
                carrying.append(target.name)
        except FileExistsError:
            skipped.append(f'{source.name}: already exists')
        except OSError as exc:
            skipped.append(f'{source.name}: {exc}')
    summary = f'Added {len(copied)} scene(s) to {DESTINATION}.'
    if copied:
        summary += '\nRebuild Threshold to include them.'
    if carrying:
        summary += ('\n\nThese carry their own Metal source and were added as .threshx:\n'
                    + '\n'.join(carrying)
                    + '\nRun Scripts/manage_bundled_scenes.sh to make them managed scenes.')
    if skipped:
        summary += '\n\nSkipped:\n' + '\n'.join(skipped)
    dialog(summary, bool(skipped))
    return 0 if copied else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
