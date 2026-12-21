import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent
ORDER = [
    'log', 'guard', 'ui/text', 'async', 'stream',
    'image/source', 'image/chars', 'image/checksum', 'image', 'image/bmp', 'image/bmp_write',
    'image/jpeg/meta', 'image/jpeg/bits', 'image/jpeg/scan', 'image/jpeg', 'image/png',
    'image/gif/lzw', 'image/gif/blocks', 'image/gif/rows', 'image/gif/walk', 'image/gif', 'image/webp',
    'image/vp8/bool', 'image/vp8/data', 'image/vp8/plane', 'image/vp8/submodes',
    'image/vp8/predict', 'image/vp8/transform', 'image/vp8/recon', 'image/vp8/header',
    'image/vp8/modes', 'image/vp8/tokens', 'image/vp8/decoder', 'image/codec',
    'i18n_data/ar', 'i18n_data/bo', 'i18n_data/cs', 'i18n_data/de', 'i18n_data/el', 'i18n_data/en',
    'i18n_data/es', 'i18n_data/fr', 'i18n_data/hu', 'i18n_data/id', 'i18n_data/it', 'i18n_data/ja',
    'i18n_data/ko', 'i18n_data/ms', 'i18n_data/nl', 'i18n_data/pl', 'i18n_data/pt', 'i18n_data/ru',
    'i18n_data/sv', 'i18n_data/th', 'i18n_data/tr', 'i18n_data/vi', 'i18n_data/zh', 'i18n_data/zh_TW',
    'i18n', 'theme',
    'url', 'adblock/pattern', 'adblock/lists', 'adblock/rules', 'adblock/parse', 'adblock', 'settings', 'zoom', 'net', 'download_name', 'html/entities', 'html/tokenizer', 'css', 'layout', 'html/parser',
    'js/opcodes', 'js/lexer', 'js/compiler', 'js/values', 'js/builtins', 'js/vm', 'js/dom',
    'qr/tables', 'qr/reedsolomon', 'qr/encode', 'qr/pattern', 'qr/data', 'qr/penalty', 'qr/matrix', 'qr',
    'state', 'downloads', 'images', 'adblock/store', 'browser', 'ui/widgets', 'ui/placeholder', 'ui/icons', 'ui/alert', 'ui/share', 'ui/link_menu', 'ui/settings', 'ui/diag', 'ui/engines', 'view', 'ui/canvas', 'main',
]
IMPORT = re.compile(r"^local (\w+) = dofile\('src/([\w/]+)\.lua'\)\n?", re.M)
IMPORT_EXPR = re.compile(r"dofile\('src/([\w/]+)\.lua'\)")


def read(name):
    return (ROOT / 'src' / f'{name}.lua').read_text()


def module_name(name):
    return name.upper().replace('/', '_')


def import_alias(m):
    alias, name = m.group(1), module_name(m.group(2))
    return '' if alias == name else f'local {alias} = {name}\n'


def rewrite(body):
    body = IMPORT.sub(import_alias, body)
    return IMPORT_EXPR.sub(lambda m: module_name(m.group(1)), body)


def bundle():
    parts = []
    for name in ORDER:
        body = rewrite(read(name))
        parts.append(f'local {module_name(name)} = (function()\n{body}\nend)()')
    return '\n\n'.join(parts) + '\n'


if __name__ == '__main__':
    out = ROOT / 'build' / 'index.lua'
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(bundle())
    print('wrote', out.relative_to(ROOT))
