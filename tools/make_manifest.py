#!/usr/bin/env python3
"""Buduje server/manifest.json dla agenta aktualizacji (update.php).

Użycie:
  python3 tools/make_manifest.py --version 1.3.2 --change "Opis zmiany" --change "Kolejna zmiana"
  python3 tools/make_manifest.py --verify     # sprawdza, czy manifest zgadza się z plikami (używa tego GitHub Actions)
"""
import argparse, datetime, hashlib, json, pathlib, re, sys

SERVER = pathlib.Path(__file__).resolve().parent.parent / 'server'
EXCLUDE = {'config.php', 'update.php', 'manifest.json'}   # tych plików agent nigdy nie podmienia
MIN_PHP = '7.0'


def managed_files():
    out = []
    for p in sorted(SERVER.iterdir()):
        if p.is_file() and p.name not in EXCLUDE and not p.name.endswith('.sz-new'):
            if p.name != '.htaccess' and not re.match(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,80}$', p.name):
                sys.exit(f'Niedozwolona nazwa pliku: {p.name}')
            out.append(p)
    return out


def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--version')
    ap.add_argument('--change', action='append', default=[])
    ap.add_argument('--verify', action='store_true')
    a = ap.parse_args()
    mpath = SERVER / 'manifest.json'
    if a.verify:
        m = json.loads(mpath.read_text())
        files = {p.name: sha(p) for p in managed_files()}
        if m.get('files') != files:
            diff = sorted(set(files.items()) ^ set(m.get('files', {}).items()))
            sys.exit('manifest.json nie zgadza się z plikami w server/. Uruchom tools/make_manifest.py --version X.\n' + '\n'.join(f'  {k}' for k, _ in diff))
        print(f"manifest.json OK (wersja {m['version']}, {len(files)} plików)")
        return
    if not a.version or not re.match(r'^\d+\.\d+(\.\d+)?$', a.version):
        sys.exit('Podaj --version w formacie 1.2.3')
    old = json.loads(mpath.read_text()) if mpath.exists() else {}
    if old.get('version') and a.version != old['version']:
        from itertools import zip_longest
        def key(v): return [int(x) for x in v.split('.')]
        if key(a.version) <= key(old['version']):
            sys.exit(f"Nowa wersja musi być wyższa niż {old['version']}")
    m = {
        'version': a.version,
        'date': datetime.date.today().isoformat(),
        'minPhp': MIN_PHP,
        'changes': a.change or old.get('changes', []) if a.version == old.get('version') else a.change,
        'files': {p.name: sha(p) for p in managed_files()},
    }
    mpath.write_text(json.dumps(m, ensure_ascii=False, indent=2) + '\n')
    print(f"Zapisano manifest.json: wersja {m['version']}, {len(m['files'])} plików")


if __name__ == '__main__':
    main()
