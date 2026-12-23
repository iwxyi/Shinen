"""Validate both Flutter screenshot runs and build a portable offline gallery."""
from collections import defaultdict
import hashlib
import json
from pathlib import Path
import struct
from zipfile import ZipFile

root = Path(__file__).resolve().parents[1]
out = root / 'build/theme-report'
out.mkdir(parents=True, exist_ok=True)
shots = []
groups = defaultdict(dict)
for folder, scale, sizes, modes in [
    ('theme-gallery', '1', ['320x700', '840x780', '1440x900'], ['light', 'dark']),
    ('theme-large', '1.5', ['320x720', '840x760'], ['dark']),
]:
    src = root / 'build' / folder
    items = json.loads((src / 'shots.json').read_text(encoding='utf8'))
    themes = {s['theme'] for s in items}
    if len(themes) not in (15,18) or len(items) != 4 * len(themes) * len(modes) * len(sizes):
        raise ValueError(f'Incomplete screenshot matrix in {folder}')
    for s in items:
        name = s['file']
        if (Path(name).name != name or not name.endswith('.png')
                or s['scale'] != scale or s['mode'] not in modes or s['size'] not in sizes):
            raise ValueError(s)
        data = (src / name).read_bytes()
        if (not data.startswith(b'\x89PNG\r\n\x1a\n')
                or struct.unpack('>II', data[16:24]) != tuple(map(int, s['size'].split('x')))):
            raise ValueError(f'Unexpected image dimensions in {name}')
        key = (s['theme'], s['size'], s['mode'], scale)
        pages = groups[key]
        digest = hashlib.sha256(data).hexdigest()
        if digest in pages.values() or s['page'] in pages:
            raise ValueError(f'Duplicate page in {key}: {name}')
        pages[s['page']] = digest
        (out / name).write_bytes(data)
        shots.append({**s, 'sha256': digest})
for key, pages in groups.items():
    if set(pages) != {'今日', '时光', '树洞', '我'}:
        raise ValueError(f'Incomplete pages for {key}')
raw = json.dumps(shots, ensure_ascii=False).replace('<', r'\u003c')
(out / 'shots.json').write_text(raw, encoding='utf8')
html = (root / 'tool/theme_gallery.html').read_text(encoding='utf8')
(out / 'index.html').write_text(html.replace('/*SHOTS*/', raw), encoding='utf8')
with ZipFile(out.with_suffix('.zip'), 'w') as archive:
    for name in ['index.html', 'shots.json', *(s['file'] for s in shots)]:
        archive.write(out / name, name)
print(f'{len(shots)} images, {len(groups)} four-page comparisons passed: {out}')
