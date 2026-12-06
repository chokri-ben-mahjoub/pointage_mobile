"""Incrémente la version (X.Y.Z+N -> X.Y.(Z+1)+(N+1)) dans pubspec.yaml et
reporte version/build/apk dans update.json (lu par l'application pour
proposer la mise à jour). Les notes (ar/fr/en) restent à rédiger à la main,
ou à passer en arguments : bump_version.py "note fr" "note en" "note ar"
"""
import json, re, pathlib, sys

root = pathlib.Path(__file__).resolve().parent.parent
pub = root / 'pubspec.yaml'
text = pub.read_text(encoding='utf-8')
m = re.search(r'^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)[ \t]*$', text, re.M)
assert m, 'version: introuvable dans pubspec.yaml'
major, minor, patch, build = map(int, m.groups())
version = f'{major}.{minor}.{patch + 1}'
build += 1
text = text[:m.start()] + f'version: {version}+{build}' + text[m.end():]
pub.write_text(text, encoding='utf-8', newline='')

upd = root / 'update.json'
data = json.loads(upd.read_text(encoding='utf-8'))
data['build'] = build
data['version'] = version
data['apk'] = ('https://github.com/chokri-ben-mahjoub/pointage_mobile/'
               f'releases/download/v{version}/pointage.apk')
if len(sys.argv) > 1:
    fr = sys.argv[1]; en = sys.argv[2] if len(sys.argv) > 2 else fr
    ar = sys.argv[3] if len(sys.argv) > 3 else fr
    data['notes'] = {'ar': ar, 'fr': fr, 'en': en}
upd.write_text(json.dumps(data, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
print(f'{version}+{build}')
