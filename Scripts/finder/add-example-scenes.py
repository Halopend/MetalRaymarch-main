#!/usr/bin/env python3
"""Copy Finder-selected scenes into the examples used by future builds."""
from contextlib import contextmanager
from pathlib import Path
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


def dialog(message, error=False):
    subprocess.run(['/usr/bin/osascript', '-e',
                    'on run argv\n display dialog (item 1 of argv) buttons {"OK"} default button "OK"' +
                    (' with icon caution' if error else '') + '\nend run', message], check=False)


def main(paths):
    copied, skipped = [], []
    if not DESTINATION.is_dir():
        dialog(f'Example scenes folder not found: {DESTINATION}', True)
        return 1
    for name in paths:
        source = Path(name)
        if source.suffix.lower() not in ('.thresh', '.threshscene', '.threshmp'):
            skipped.append(f'{source.name}: not a Threshold scene file')
            continue
        # Examples ship with the canonical extension; legacy aliases are renamed.
        target = DESTINATION / (source.stem + '.thresh')
        try:
            # Avoid requesting source access when this example is already present.
            if target.exists():
                skipped.append(f'{source.name}: already exists')
                continue
            # Exclusive creation protects existing examples, including concurrent copies.
            with open_scene(source) as src, target.open('xb') as dst:
                try:
                    shutil.copyfileobj(src, dst)
                except Exception:
                    dst.close()
                    target.unlink(missing_ok=True)
                    raise
            copied.append(source.name)
        except FileExistsError:
            skipped.append(f'{source.name}: already exists')
        except OSError as exc:
            skipped.append(f'{source.name}: {exc}')
    summary = f'Added {len(copied)} scene(s) to {DESTINATION}.'
    if copied:
        summary += '\nRebuild Threshold to include them.'
    if skipped:
        summary += '\n\nSkipped:\n' + '\n'.join(skipped)
    dialog(summary, bool(skipped))
    return 0 if copied else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
