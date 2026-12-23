import json
from pathlib import Path
import tempfile
from threading import Thread
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen
import theme_store


class StoreTest(unittest.TestCase):
    def test_staged_catalog_download_and_votes(self):
        root = Path(__file__).resolve().parents[1]
        source = root/'samples/themes/release/night-voyage.shinentheme'
        import base64
        import hashlib
        with tempfile.TemporaryDirectory() as folder:
            raw = json.dumps([base64.b64encode(source.read_bytes()).decode()]).encode()
            path = Path(folder)/('catalog-'+hashlib.sha256(raw).hexdigest()[:12]+'.shinenstore')
            path.write_bytes(raw)
            with theme_store.serve(path, Path(folder)/'ratings.sqlite') as srv:
                thread = Thread(target=srv.serve_forever, daemon=True)
                thread.start()
                try:
                    origin = 'http://127.0.0.1:' + str(srv.server_port)
                    def request(route, body=None):
                        req = Request(origin + route, json.dumps(body).encode() if body else None,
                                      headers={'Content-Type': 'application/json'})
                        with urlopen(req, timeout=5) as response:
                            return response.read()
                    self.assertIn('主题商店', request('/').decode())
                    self.assertEqual(request('/catalog.shinenstore'), raw)
                    self.assertEqual(request('/user-night-voyage.shinentheme'), source.read_bytes())
                    item = json.loads(request('/themes'))[0]
                    self.assertEqual(item['votes'], 0)
                    for who, score in [('a', 1), ('a', 5), ('b', 3)]:
                        request('/rating', dict(theme=item['id'], voter=who*32, stars=score))
                    stats = json.loads(request('/themes'))[0]
                    self.assertEqual((stats['score'],stats['votes']), (4, 2))
                    with self.assertRaises(HTTPError) as ctx:
                        request('/rating',dict(theme=item['id'],voter='a'*32,stars=6))
                    with ctx.exception as error:
                        self.assertEqual(error.code, 400)
                finally:
                    srv.shutdown()
                    thread.join()


if __name__ == '__main__':
    unittest.main()
