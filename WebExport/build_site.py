#!/usr/bin/env python3
"""Export the three.js pages in site.json. The front page does not use them.

    python3 build_site.py              # export every scene (three.js)
    python3 build_site.py --thumbs     # also capture out/media/scenes/<slug>.jpg (needs Node and Playwright)

The pages share the viewer in out/viewer/ (panel, music engine, controls,
drawing). Editing that never needs a re-export: reload any scene page.
"""
import argparse, json, os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import thresh_to_three as three   # noqa: E402

WARP_LABELS = {5: 'Sphere Inversion', 10: 'Scale Repeat', 11: 'Coxeter', 14: 'Tiling', 16: 'Offset Fold'}


def export(entry):
    scene = three.load_scene(os.path.join(HERE, entry['scene']))
    if entry.get('title'):
        scene['name'] = entry['title']
    spin, music = entry.get('spin', 0.0), entry.get('music', 0.4)
    page, config = three.build(scene, music, spin)
    three.write_page(page, os.path.join(three.SITE, entry['slug'] + '.html'))
    three.write_page(three.xr_variant(page), os.path.join(three.SITE, 'xr', entry['slug'] + '.html'))
    ops = three.prepare(scene, music, spin)['ops']
    tags = [config['family'].capitalize()] + [WARP_LABELS[o['type']] for _, o in ops]
    if config['audio']['mappings']:
        tags.append('music-reactive')
    if spin:
        tags.append('auto-rotate')
    if config.get('zoom'):
        tags.append('infinite zoom')
    return dict(slug=entry['slug'], title=config['name'], blurb=entry.get('blurb', ''), tags=tags, spin=spin)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--thumbs', action='store_true', help='capture thumbnails with tools/capture_thumbs.js')
    a = ap.parse_args()
    entries = json.load(open(os.path.join(HERE, 'site.json')))['scenes']
    scenes = []
    for entry in entries:
        scenes.append(export(entry))
        print('exported %s' % entry['slug'])
    json.dump(scenes, open(os.path.join(three.SITE, 'scenes.json'), 'w'), indent=1)

    if a.thumbs:
        subprocess.run(['node', os.path.join(HERE, 'tools', 'capture_thumbs.js')], check=True)


if __name__ == '__main__':
    main()
