#!/usr/bin/env python3
"""A tiny fake Icecast + radio-browser.info server for testing Glir's internet radio, all on localhost.
Usage: scripts/fake-icecast.py <file.mp3> [port]
  /stream        endless ICY stream (icy-metaint 8192, StreamTitle changes every ~12 s), looping the mp3
  /stream.pls    PLS playlist pointing at /stream
  /json/stations/topclick/N, /json/stations/search   radio-browser-style JSON (stations point at the stream / playlist)
"""
import json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

src = open(sys.argv[1], 'rb').read()
port = int(sys.argv[2]) if len(sys.argv) > 2 else 8765
if src[:3] == b'ID3':   # drop the ID3v2 tag so the loop is plain frames
    n = ((src[6] & 0x7f) << 21) | ((src[7] & 0x7f) << 14) | ((src[8] & 0x7f) << 7) | (src[9] & 0x7f)
    src = src[10 + n:]
METAINT = 8192
TITLES = ["Ezra Cole - Blue Room", "Marisol Vega - Slow Burn", "The Paper Lanterns - Paper Moon", "Juniper & Ash - It's a Kettle"]

def block(title):
    s = ("StreamTitle='%s';" % title).encode()
    n = (len(s) + 15) // 16
    return bytes([n]) + s + b'\0' * (n * 16 - len(s))

class H(BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.0'
    def log_message(self, *a): pass
    def base(self): return 'http://127.0.0.1:%d' % port
    def send_json(self, obj):
        d = json.dumps(obj).encode()
        self.send_response(200); self.send_header('Content-Type', 'application/json'); self.send_header('Content-Length', str(len(d))); self.end_headers(); self.wfile.write(d)
    def stations(self):
        return [
            {"stationuuid": "fake-1", "name": "Glir Test Radio (fake)", "url": self.base() + "/stream.pls", "url_resolved": self.base() + "/stream",
             "tags": "jazz,test", "country": "Nowhere", "codec": "MP3", "bitrate": 64, "clickcount": 99, "homepage": "", "favicon": ""},
            {"stationuuid": "fake-2", "name": "Second Fake FM", "url": self.base() + "/stream.pls", "url_resolved": "",
             "tags": "ambient", "country": "Elsewhere", "codec": "MP3", "bitrate": 64, "clickcount": 42, "homepage": "", "favicon": ""},
        ]
    def do_GET(self):
        p = self.path.split('?')[0]
        if p.startswith('/json/stations'): return self.send_json(self.stations())
        if p == '/stream.pls':
            d = ("[playlist]\nNumberOfEntries=1\nFile1=%s/stream\nTitle1=Glir Test Radio\nLength1=-1\nVersion=2\n" % self.base()).encode()
            self.send_response(200); self.send_header('Content-Type', 'audio/x-scpls'); self.send_header('Content-Length', str(len(d))); self.end_headers(); self.wfile.write(d); return
        if p != '/stream': self.send_response(404); self.end_headers(); return
        want = self.headers.get('Icy-MetaData') == '1'
        self.send_response(200)
        self.send_header('Content-Type', 'audio/mpeg'); self.send_header('icy-name', 'Glir Test Radio'); self.send_header('icy-br', '64')
        if want: self.send_header('icy-metaint', str(METAINT))
        self.end_headers()
        pos, sent, n = 0, 0, 0
        try:
            while True:
                chunk = b''
                while len(chunk) < METAINT:
                    take = min(METAINT - len(chunk), len(src) - pos)
                    chunk += src[pos:pos + take]; pos = (pos + take) % len(src)
                self.wfile.write(chunk)
                if want:
                    # a title every 12th block, otherwise "no change"
                    self.wfile.write(block(TITLES[(n // 12) % len(TITLES)]) if n % 12 == 0 else b'\0')
                n += 1; sent += METAINT
                if n > 6: time.sleep(METAINT / 8000.0)   # after a quick burst, ~64 kbit/s
        except (BrokenPipeError, ConnectionResetError): pass

ThreadingHTTPServer(('127.0.0.1', port), H).serve_forever()
