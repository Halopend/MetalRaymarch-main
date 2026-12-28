#!/usr/bin/env python3
"""Copy the engine's own Metal into out/vr/engine-metal.js, for the web viewer.

    python3 tools/copy_engine_metal.py [ENGINE_FOLDER]      # default: ../Engine, the submodule
    python3 tools/copy_engine_metal.py --check              # fails when the copy is out of date

The viewer translates this Metal to GLSL in the page, so its space transforms, marching step,
cleared room and effect inputs are the engine's own text. Run it after the engine changes one of them.
"""
import json, os, re, sys

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', 'out', 'vr', 'engine-metal.js')


def literal(source, name):
    found = re.search(r'static let %s = """\n(.*?)\n    """' % name, source, re.S)
    if not found:
        sys.exit('The engine has no text named "%s" any more. This script and out/vr/ need a look.' % name)
    text = '\n'.join(line[4:] for line in found[1].split('\n')).replace('\\\\', '\\')
    if '\\(' in text:
        text = re.sub(r'\\\(.*?\)', '', text)
    return text


def function(text, start):
    at = text.find(start)
    if at < 0:
        sys.exit('The engine has no "%s" any more. This script and out/vr/ need a look.' % start)
    depth, k = 0, text.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(text[k], 0)
        k += 1
        if depth == 0:
            return text[at:k]


def macro(text, name):
    lines, at = text.split('\n'), text[:text.index('#define ' + name)].count('\n')
    end = at
    while lines[end].endswith('\\'):
        end += 1
    return '\n'.join(lines[at:end + 1])


def main():
    given = [a for a in sys.argv[1:] if not a.startswith('--')]
    folder = os.path.join(given[0] if given else os.path.join(HERE, '..', '..', 'Engine'), 'Sources', 'VerifiedEngine')
    if not os.path.isdir(folder):
        sys.exit('No engine at %s. Run: git submodule update --init Engine' % folder)
    read = lambda name: open(os.path.join(folder, name), encoding='utf-8').read()
    library, formula, air = read('ShaderLibrary.swift'), read('FormulaFile.swift'), read('Atmosphere.swift')
    common, cubes = literal(library, 'common'), literal(library, 'cubeRepeat')
    parts = {
        'SHARED': '\n'.join([function(common, 'static float solidEdge('), function(cubes, 'static float3 placed('),
                             function(cubes, 'static float cleared('), macro(cubes, 'FORMULA(')]),
        'TRANSFORMS': literal(library, 'transforms'),
        'FORMULA_SUPPORT': literal(formula, 'support'),
        'EFFECT_INPUTS': literal(air, 'inputs'),
    }
    text = ('// The engine\'s own Metal. Generated: run WebExport/tools/copy_engine_metal.py after the engine changes.\n'
            + ''.join('\nexport const %s = String.raw`%s`;\n' % (k, v.replace('`', "'")) for k, v in parts.items()))
    if '${' in text:
        sys.exit('The Metal has "${" in it, which a JavaScript template would read.')
    if '--check' in sys.argv:
        if not os.path.exists(OUT) or open(OUT, encoding='utf-8').read() != text:
            sys.exit('out/vr/engine-metal.js is out of date. Run WebExport/tools/copy_engine_metal.py')
        return print('out/vr/engine-metal.js is up to date')
    open(OUT, 'w', encoding='utf-8').write(text)
    print('wrote %s' % os.path.relpath(OUT))


if __name__ == '__main__':
    main()
