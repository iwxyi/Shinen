"""Build a restricted Shinen ZIP32 package from a JSON recipe and assets/."""
from pathlib import Path
from hashlib import sha256
import json
import sys
import zipfile
from io import BytesIO


def package(config, assets):
    if len(assets) > 11 or any('/' in name or '\\' in name for name in assets):
        raise ValueError('Invalid asset names')
    header = {'engine': 1, 'theme': config,
              'assets': {k: sha256(v).hexdigest() for k, v in assets.items()}}
    raw = json.dumps(header, ensure_ascii=False, separators=(',', ':')).encode()
    if len(raw) > 16384:
        raise ValueError('Manifest too large')
    result = BytesIO()
    with zipfile.ZipFile(result, 'w', allowZip64=False) as z:
        for name, data in [('manifest.json', raw), *(('assets/' + k, v) for k, v in assets.items())]:
            info = zipfile.ZipInfo(name)
            info.create_system = 0
            z.writestr(info, data)
            info.external_attr = 0
    if result.tell() > 4 * 1024 * 1024:
        raise ValueError('Bundle too large')
    return result.getvalue()


if __name__ == '__main__':
    recipe = Path(sys.argv[1])
    config = json.loads(recipe.read_text(encoding='utf-8-sig'))
    folder = recipe.parent / 'assets'
    files = {p.name: p.read_bytes() for p in sorted(folder.glob('*'))
             if p.is_file() and not p.is_symlink()}
    destination = recipe.with_suffix('.shinentheme')
    destination.write_bytes(package(config, files))
    print(destination)
