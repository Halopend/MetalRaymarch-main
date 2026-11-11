#!/usr/bin/env python3
"""Copy Finder-selected scenes into the examples used by future builds."""
import os
from pathlib import Path
import shutil
import subprocess
import sys

DESTINATION = Path(__file__).resolve().parents[2] / 'Threshold' / 'Examples' / 'Scenes'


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
        if not source.is_file() or source.suffix.lower() not in ('.threshscene', '.thresh'):
            skipped.append(f'{source.name}: not a Threshold scene file')
            continue
        target = DESTINATION / source.name
        try:
            # Exclusive creation protects existing examples, including concurrent copies.
            with source.open('rb') as src, target.open('xb') as dst:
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
    summary = f'Added {len(copied)} scene(s) to {DESTINATION}.\nRebuild Threshold to include them.'
    if skipped:
        summary += '\n\nSkipped:\n' + '\n'.join(skipped)
    dialog(summary, bool(skipped))
    return 0 if copied else 1


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
