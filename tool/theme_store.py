"""Loopback origin for an approved .shinenstore. Put behind a managed HTTPS proxy."""
import argparse
import base64
from contextlib import closing
from hashlib import sha256
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from io import BytesIO
import json
from pathlib import Path
import re
import sqlite3
from zipfile import ZipFile


def load_release(path):
    if path.stat().st_size > 6 * 1024 * 1024:
        raise ValueError('Catalog too large')
    raw = path.read_bytes()
    if path.name != 'catalog-' + sha256(raw).hexdigest()[:12] + '.shinenstore':
        raise ValueError('Use the file staged by review_themes.ps1')
    entries = json.loads(raw)
    if not isinstance(entries, list) or not 1 <= len(entries) <= 32:
        raise ValueError('Invalid catalog')
    collection = {}
    for encoded in entries:
        data = base64.b64decode(encoded, validate=True)
        with ZipFile(BytesIO(data)) as reader:
            head = reader.getinfo('manifest.json')
            if head.compress_type or head.file_size > 16384:
                raise ValueError('Invalid manifest')
            config = json.loads(reader.read(head))['theme']
        key = config['id']
        if not re.fullmatch('user-[a-z0-9][a-z0-9-]{0,54}', key) or key in collection:
            raise ValueError('Non-unique id')
        if config['license'] not in {'CC0-1.0', 'CC-BY-4.0', 'CC-BY-SA-4.0'}:
            raise ValueError('No public grant')
        collection[key] = ({k: config[k] for k in
                            ('id', 'name', 'author', 'description', 'version', 'license')}, data)
    return raw, collection


def serve(path, db, port=0):
    raw, entries = load_release(path)
    html = Path(__file__).with_name('theme_store.html').read_bytes()
    with closing(sqlite3.connect(db)) as conn:
        conn.execute('CREATE TABLE IF NOT EXISTS votes (theme TEXT, voter TEXT, stars INTEGER, PRIMARY KEY(theme,voter))')
        conn.commit()

    class Store(BaseHTTPRequestHandler):
        def setup(self):
            super().setup()
            self.connection.settimeout(10)

        def reply(self, payload, kind='application/json', status=200):
            self.send_response(status)
            self.send_header('Content-Type', kind)
            self.send_header('Content-Length', str(len(payload)))
            self.send_header('X-Content-Type-Options', 'nosniff')
            self.send_header('Content-Security-Policy', "default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'")
            self.send_header('Cache-Control', 'no-store')
            if self.command == 'GET':
                self.send_header('Access-Control-Allow-Origin', '*')
            self.end_headers()
            self.wfile.write(payload)

        def do_GET(self):
            if self.path == '/':
                return self.reply(html, 'text/html;charset=utf-8')
            if self.path == '/catalog.shinenstore':
                return self.reply(raw, 'application/octet-stream')
            if self.path == '/themes':
                result = []
                with closing(sqlite3.connect(db)) as conn:
                    for key, (info, _) in entries.items():
                        score, total = conn.execute('SELECT avg(stars),count(*) FROM votes WHERE theme=?', (key,)).fetchone()
                        result.append(dict(info, score=score, votes=total))
                return self.reply(json.dumps(result).encode())
            if self.path.startswith('/') and self.path.endswith('.shinentheme'):
                key = self.path[1:-len('.shinentheme')]
                if key in entries:
                    return self.reply(entries[key][1], 'application/octet-stream')
            self.send_error(404)

        def do_POST(self):
            if self.path != '/rating':
                return self.send_error(404)
            if self.headers.get_content_type() != 'application/json':
                return self.send_error(415)
            try:
                size = int(self.headers.get('Content-Length', '0'))
                if not 1 <= size <= 256:
                    return self.send_error(413)
                record = json.loads(self.rfile.read(size))
                key, voter, stars = record['theme'], record['voter'], record['stars']
                if (key not in entries or type(stars) is not int or not 1 <= stars <= 5
                        or not re.fullmatch('[a-f0-9]{32}', voter)):
                    return self.send_error(400)
            except (TypeError, ValueError, KeyError):
                return self.send_error(400)
            with closing(sqlite3.connect(db)) as conn:
                conn.execute('INSERT OR REPLACE INTO votes VALUES (?,?,?)', (key, voter, stars))
                conn.commit()
            self.reply(b'{"ok":true}')

    return ThreadingHTTPServer(('127.0.0.1', port), Store)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('catalog', type=Path)
    parser.add_argument('--port', type=int, default=8765)
    parser.add_argument('--db', default='build/theme-review/ratings.sqlite')
    args = parser.parse_args()
    with serve(args.catalog, args.db, args.port) as server:
        print('Local preview http://127.0.0.1:' + str(server.server_port), flush=True)
        server.serve_forever()
