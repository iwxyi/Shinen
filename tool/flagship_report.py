"""Collect actual Flutter captures. Fail on missing frames or identical states."""
from pathlib import Path
from zipfile import ZipFile
import hashlib
import json
import struct
import sys

full = "--collection" in sys.argv

root = Path(__file__).resolve().parents[1]
out = root / ('build/collection-report' if full else 'build/flagship-report')
out.mkdir(exist_ok=True)
stems = ['study', 'ink', 'glass', 'daily', 'book', 'retro98', 'galaxy', 'courtyard']
if full:
    stems = 'journal,daily,book,study,ink,glass,desk,retro98,galaxy,rings,courtyard,board,cabinet,reel,shelf,tear,metrics,month,soft,neon,issue,quest,mini,sketch,loft'.split(',')
rows = []
blind = []
suites = [('flagship', 192), ('flagship-large', 64),
                      ('flagship-details', 65), ('flagship-blind', 8)]
if full:
    suites = [('flagship',600),('flagship-large',200),('flagship-details',155),
              ('flagship-blind',25),('flagship-short',50)]
for folder,total in suites:
    src = root / 'build' / (folder.replace('flagship','collection') if full else folder)
    shots = json.loads((src / 'shots.json').read_text(encoding='utf8'))
    if len(shots) != total or len({s['file'] for s in shots}) != total:
        raise ValueError('Missing screenshots: ' + folder)
    if folder != 'flagship-details':
        sizes, modes, scale = {
            'flagship': (['320x700','840x780','1440x900'], ['light','dark'], '1'),
            'flagship-large': (['320x720','840x760'], ['dark'], '1.5'),
            'flagship-short': (['568x320','320x568'],['light'],'1'),
            'flagship-blind': (['390x844'], ['light'], '1')
        }[folder]
        tabs = ['today'] if folder in ('flagship-blind','flagship-short') else ['today','review','chat','profile']
        expected = {f'{stem}-{tab}-{mode}-{size}x{scale}.png'
                    for stem in stems for tab in tabs for mode in modes for size in sizes}
        if expected != {s['file'] for s in shots} or any(
                not s['file'].endswith(f"-{s['mode']}-{s['size']}x{s['scale']}.png") for s in shots):
            raise ValueError('Unexpected capture matrix: ' + folder)
    checks = {}
    for shot in shots:
        name = shot['file']
        if Path(name).name != name or not name.endswith('.png'):
            raise ValueError(name)
        data = (src / name).read_bytes()
        if not data.startswith(b'\x89PNG') or struct.unpack('>II', data[16:24]) != tuple(map(int, shot['size'].split('x'))):
            raise ValueError('Incorrect viewport: ' + name)
        digest = hashlib.sha256(data).hexdigest()
        if folder == 'flagship-blind':
            blind.append([shot['theme'], name])
        elif folder not in ('flagship-details','flagship-short'):
            group = (shot['theme'], shot['size'], shot['mode'])
            pages = checks.setdefault(group, {})
            if digest in pages.values():
                raise ValueError('Duplicate tab: ' + name)
            pages[shot['page']] = digest
        if folder != 'flagship-blind':
            rows.append({**shot, 'sha256': digest})
        target = out / name
        if full and not target.exists():
            try:
                target.hardlink_to(src / name)
            except OSError:
                target.write_bytes(data)
        elif not target.exists() or target.read_bytes() != data:
            target.write_bytes(data)
    for group, pages in checks.items():
        if set(pages) != {'今日', '时光', '树洞', '我'}:
            raise ValueError(group)
for stem in stems:
    for action in ['read', 'edit']:
        if not any(s['file'] == f'{stem}-{action}.png' for s in rows):
            raise ValueError(stem + action)
    if stem == 'journal':
        continue
    if len({s['sha256'] for s in rows if s['file'].startswith(stem+'-tone-')}) != 3:
        raise ValueError('Missing colorway: '+stem)
    if stem not in ['daily', 'retro98','desk','rings']:
        if (out / f'{stem}-moving.png').read_bytes() == (out / f'{stem}-tone-base.png').read_bytes():
            raise ValueError('Missing animation: '+stem)
raw = json.dumps(rows, ensure_ascii=False).replace('<', r'\u003c')
(out / 'shots.json').write_text(raw, encoding='utf8')
template = (root / 'tool/theme_gallery.html').read_text(encoding='utf8')
(out / 'index.html').write_text(template.replace('/*SHOTS*/', raw).replace('<small>', '<a href="blind.html">遮名对照</a><a href="colors.html">配色对照</a><small>'), encoding='utf8')
template = (root / 'tool/theme_blind.html').read_text(encoding='utf8')
(out / 'blind.html').write_text(template.replace('八套旗舰','全部 25 套' if full else '八套旗舰').replace('/*DATA*/', json.dumps(blind,ensure_ascii=False)),encoding='utf8')
colors = [r for r in rows if r['page'].startswith('配色 ·')]
if len({hashlib.sha256((out/name).read_bytes()).digest() for _,name in blind}) != len(stems) or len({name for name,_ in blind})!=len(stems):
    raise ValueError('Duplicate blind view')
classic = {'journal','dawn','film','rain','blueprint','garden','letter','frost'}
families = {}
for shot in colors:
    stem = shot['file'].split('-tone-')[0]
    families.setdefault('classic' if stem in classic else stem,set()).add(shot['sha256'])
if len(colors)!=(80 if full else 38) or {k:len(v) for k,v in families.items()} != dict.fromkeys((set(stems)|{'desk','rings'})-{'journal'},3) | {'classic':8}:
    raise ValueError('Incomplete palette collection')
markup = (root/'tool/theme_gallery.html').read_text(encoding='utf8')
markup=markup.replace('/*SHOTS*/',json.dumps(colors,ensure_ascii=False)).replace('拾年 · 主题验收','拾年 · 配色对照')
(out/'colors.html').write_text(markup,encoding='utf8')
with ZipFile(out.with_suffix('.zip'), 'w') as z:
    for name in ['index.html', 'blind.html', 'colors.html', 'shots.json', *(s['file'] for s in rows), *(s[1] for s in blind)]:
        z.write(out / name, name)
with ZipFile(out.with_suffix('.zip')) as z:
    if z.testzip():
        raise ValueError('Damaged ZIP')
print(f'{len(rows)} gallery frames, {len(blind)} blind frames checked.')
