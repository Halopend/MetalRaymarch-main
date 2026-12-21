#!/usr/bin/env python3
"""Rebuild the GitHub Pages gallery from site.json.

    python3 build_site.py              # export every scene (three.js), rewrite the list in out/index.html
    python3 build_site.py --thumbs     # also capture out/media/scenes/<slug>.jpg (needs Node and Playwright)

The pages share the viewer in out/viewer/ (panel, music engine, controls,
drawing). Editing that never needs a re-export: reload any scene page.
"""
import argparse, html, json, os, re, subprocess, sys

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


def card(s):
    e = html.escape
    tags = ''.join('<li>%s</li>' % e(t) for t in s['tags'])
    return f'''      <article class="scene" data-slug="{e(s['slug'])}">
        <button class="thumb" type="button" data-preview="{e(s['slug'])}" aria-label="Preview {e(s['title'])} above">
          <img src="media/scenes/{e(s['slug'])}.jpg" alt="{e(s['title'])}, rendered in the browser" loading="lazy" width="640" height="360">
          <span class="play">Preview live</span>
        </button>
        <h3>{e(s['title'])}</h3>
        <p>{e(s['blurb'])}</p>
        <ul class="tags">{tags}</ul>
        <div class="links"><a href="{e(s['slug'])}.html">Open full screen</a></div>
      </article>'''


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

    index = os.path.join(three.SITE, 'index.html')
    page = open(index).read()
    block = '<!-- scenes:begin (written by build_site.py) -->\n' + '\n'.join(card(s) for s in scenes) + '\n      <!-- scenes:end -->'
    page, n = re.subn(r'<!-- scenes:begin.*?<!-- scenes:end -->', lambda _: block, page, flags=re.S)
    if n != 1:
        sys.exit('out/index.html has no <!-- scenes:begin --> ... <!-- scenes:end --> block')
    open(index, 'w').write(page)
    print('updated out/index.html (%d scenes)' % len(scenes))

    if a.thumbs:
        subprocess.run(['node', os.path.join(HERE, 'tools', 'capture_thumbs.js')], check=True)


if __name__ == '__main__':
    main()
