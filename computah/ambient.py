"""ambient: collects what the 4K ambient page shows and serves both on :7871 (ambient.html, /data.json).

Satellite (NOAA GOES-East), planes (adsb.fi, a point in the middle of the Hudson Valley, never the house),
headlines word for word (BBC, NPR, NYT, Guardian, countywatch), weather (NWS, Stewart airport), tides and creeks (NOAA),
local meetings (countywatch), and the VPS and this PC as NET-RUNNER sees them.
Each source has its own clock and keeps its last good answer; the page shows how old that is.
Runs on computah as svc `ambient`. Page and code live in ~/.dotfiles/computah. Standard library only.
"""
import datetime as dt
import html
import json
import re
import threading
import time
import urllib.request
import xml.etree.ElementTree as ET
from email.utils import parsedate_to_datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).parent
FARM = Path(r'C:\dev\computah\farm')
PORT = 7871
LAT, LON, MILES = 41.55, -74.1, 45
GOES = 'https://cdn.star.nesdis.noaa.gov/GOES19/ABI/SECTOR/ne/GEOCOLOR/%s_GOES19-ABI-ne-GEOCOLOR-2400x2400.jpg'
FRAMES = 12
FILES = {'/kit.css': 'text/css', '/ambient-map.json': 'application/json', '/ambient-goes.json': 'application/json',
         '/ambient-goes.js': 'text/javascript', '/ambient-goes.png': 'image/png'}
WORLD = [('BBC', 'https://feeds.bbci.co.uk/news/world/rss.xml'), ('NPR', 'https://feeds.npr.org/1001/rss.xml'),
         ('NYT', 'https://rss.nytimes.com/services/xml/rss/nyt/HomePage.xml'), ('Guardian', 'https://www.theguardian.com/world/rss')]
TIDES = ('https://api.tidesandcurrents.noaa.gov/api/prod/datagetter?begin_date=%s&range=48&station=8518935'  # Newburgh
         '&product=predictions&datum=MLLW&time_zone=gmt&interval=hilo&units=english&format=json')
CREEKS = [('Rondout, Rosendale', 'ROSN6'), ('Wallkill, Gardiner', 'GRDN6')]
FLUFF = re.compile(r'horoscope|crossword|recipe|\bguide\b|\btips\b|^letter|^opinion|^editorial|obituar|things to do|'
                   r'this weekend|workshop|concert|festival|cartoon|best .* to|should we|\bJV\b|varsity|agenda|meeting of', re.I)

data, lock, trails, scans = {}, threading.Lock(), {}, []


def get(url, method='GET'):
    ask = urllib.request.Request(url, method=method, headers={'User-Agent': 'ambient-display/1.0'})
    with urllib.request.urlopen(ask, timeout=20) as r:
        return r.read()


def goes():
    """Scans land every 5 minutes, on minutes ending in 1 and 6. Ask for the ones we don't have, newest first."""
    now = dt.datetime.now(dt.timezone.utc)
    slot = now.replace(second=0, microsecond=0) - dt.timedelta(minutes=(now.minute - 1) % 5)
    want = [slot - dt.timedelta(minutes=5 * i) for i in range(FRAMES + 6)]
    for t in want:
        if t not in scans:
            try:
                get(GOES % t.strftime('%Y%j%H%M'), 'HEAD')
                scans.append(t)
            except OSError:
                pass
    scans[:] = sorted(scans)[-FRAMES:]
    if not scans:
        raise RuntimeError('no scans')
    return [{'url': GOES % t.strftime('%Y%j%H%M'), 'at': t.timestamp()} for t in scans]


def planes():
    found = json.loads(get(f'https://opendata.adsb.fi/api/v2/lat/{LAT}/lon/{LON}/dist/{MILES}'))
    out, now = [], time.time()
    for a in found.get('aircraft') or found.get('ac') or []:
        if 'lat' not in a or not isinstance(a.get('alt_baro'), (int, float)):
            continue
        trail = trails.setdefault(a['hex'], [])
        trail.append((now, round(a['lon'], 4), round(a['lat'], 4)))
        trail[:] = [p for p in trail if now - p[0] < 600]
        out.append({'name': (a.get('flight') or '').strip() or a.get('r') or a['hex'], 'what': a.get('desc') or a.get('t') or '',
                    'owner': a.get('ownOp') or '', 'feet': a['alt_baro'], 'knots': round(a.get('gs') or 0),
                    'climb': a.get('baro_rate') or 0, 'track': a.get('track') or 0, 'mil': bool((a.get('dbFlags') or 0) & 1),
                    'miles': round(a.get('dst') or 0), 'trail': [p[1:] for p in trail]})
    for h in [h for h, t in trails.items() if now - t[-1][0] > 600]:
        del trails[h]
    return out


def world():
    out = []
    for name, url in WORLD:
        try:
            items = ET.fromstring(get(url)).findall('.//item')[:14]
        except (OSError, ET.ParseError) as e:  # one paper being down shouldn't blank the others
            print('world', name, repr(e)[:120], flush=True)
            continue
        for item in items:
            if not item.findtext('title') or not item.findtext('pubDate'):
                continue
            out.append({'from': name, 'title': item.findtext('title').strip(),
                        'at': parsedate_to_datetime(item.findtext('pubDate')).timestamp()})
    if not out:
        raise RuntimeError('no headlines')
    return sorted(out, key=lambda x: -x['at'])


def forecast():
    spot = json.loads(get(f'https://api.weather.gov/points/{LAT},{LON}'))['properties']['forecastHourly']
    return [{'at': dt.datetime.fromisoformat(p['startTime']).timestamp(), 'f': p['temperature'], 'day': p['isDaytime'],
             'wet': p['probabilityOfPrecipitation']['value'] or 0, 'sky': p['shortForecast'], 'wind': p['windSpeed']}
            for p in json.loads(get(spot))['properties']['periods'][:37]]


def water():
    """High and low tide at Newburgh, and the two creeks that flood, against the height where flooding starts."""
    today = dt.datetime.now(dt.timezone.utc)
    tides = [{'at': dt.datetime.fromisoformat(p['t']).replace(tzinfo=dt.timezone.utc).timestamp(), 'ft': float(p['v']), 'high': p['type'] == 'H'}
             for p in json.loads(get(TIDES % today.strftime('%Y%m%d')))['predictions']]
    creeks = []
    for name, gauge in CREEKS:
        g = json.loads(get(f'https://api.water.noaa.gov/nwps/v1/gauges/{gauge}'))
        now = g['status']['observed']
        creeks.append({'name': name, 'ft': now['primary'], 'flood': g['flood']['categories']['minor']['stage'],
                       'at': dt.datetime.fromisoformat(now['validTime'].replace('Z', '+00:00')).timestamp()})
    return {'tides': tides, 'creeks': creeks}


def meetings():
    out, seen = [], set()
    for day, items in sorted(json.loads(get('https://countywatch.tools.ejfox.com/api/calendar'))['calendar'].items()):
        for m in items:
            title = html.unescape(html.unescape(m.get('title') or m.get('board') or '')).strip()
            if title and (day, title) not in seen:
                seen.add((day, title))
                out.append({'day': day, 'title': title})
    return out[:30]


def local():
    out, seen = [], set()
    for n in json.loads(get('https://countywatch.tools.ejfox.com/api/news'))['news']:
        title = html.unescape(n['title'] or '').strip()
        key = title.lower()[:40]
        if not title or key in seen or FLUFF.search(title):
            continue
        seen.add(key)
        at = dt.datetime.fromisoformat(n['first_seen']).replace(tzinfo=dt.timezone.utc).timestamp()
        out.append({'from': n['source'].replace('GDELT · ', ''), 'title': title, 'at': at})
    return out[:40]


def weather():
    p = json.loads(get('https://api.weather.gov/stations/KSWF/observations/latest'))['properties']
    alerts = json.loads(get(f'https://api.weather.gov/alerts/active?point={LAT},{LON}'))['features']
    return {'sky': p['textDescription'], 'c': p['temperature']['value'], 'kmh': p['windSpeed']['value'],
            'deg': p['windDirection']['value'], 'at': dt.datetime.fromisoformat(p['timestamp']).timestamp(),
            'alerts': [a['properties']['event'] for a in alerts]}


def vps():
    f = json.loads(get('http://localhost:8842/feed.json'))
    s = f['stats']
    uptime = f['insight']['uptime'].get('data') or {}
    pc, week = f['computah'], f['computah']['jobs']
    return {'pc': {**{k: pc['sys'].get(k) for k in ('cpu', 'ram', 'ram_t', 'c_free', 'c_pct', 'up')}, 'vram': pc['gpu'].get('used'),
                   'vram_t': pc['gpu'].get('total'), 'hist': pc['hist'], 'on': sum(bool(s['up']) for s in pc['svcs']), 'of': len(pc['svcs']),
                   'jobs': [week.get('today'), week.get('week')]},
            'stats': {k: s.get(k) for k in ('load1', 'load5', 'load15', 'unhealthy', 'mem_u', 'mem_t', 'disk', 'up', 'ctotal', 'uptime', 'today_views', 'online', 'errs', 'banned')},
            'sites': [{'name': t['name'], 'views': t['views'], 'on': t['active']} for t in f['traffic']],
            'todo': [t['text'] for t in f['triage'] if t['cat'] in ('disk', 'job', 'uptime', 'site')],
            'uptime': [h['text'] for h in uptime.get('headlines', []) if h.get('warn')]}


JOBS = [(goes, 60), (planes, 20), (world, 300), (local, 300), (weather, 600), (forecast, 1200), (water, 900),
        (meetings, 3600), (vps, 30)]


def run(job, every):
    while True:
        try:
            got = job()
            with lock:
                data[job.__name__] = {'at': time.time(), 'is': got}
        except Exception as e:  # keep the last good answer; the page shows its age
            print(dt.datetime.now().isoformat(timespec='seconds'), job.__name__, repr(e)[:160], flush=True)
        time.sleep(every)


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split('?')[0]
        if path == '/data.json':
            with lock:
                body = json.dumps({'now': time.time(), 'game': (FARM / 'GAME_ON').exists(),
                                   'rev': (HERE / 'ambient.html').stat().st_mtime, **data}).encode()
            kind = 'application/json'
        elif path in ('/', '/ambient.html'):
            body, kind = (HERE / 'ambient.html').read_bytes(), 'text/html; charset=utf-8'
        elif path in FILES:
            body, kind = (HERE / path[1:]).read_bytes(), FILES[path]
        else:
            self.send_error(404)
            return
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


if __name__ == '__main__':
    for j in JOBS:
        threading.Thread(target=run, args=j, daemon=True).start()
    ThreadingHTTPServer(('127.0.0.1', PORT), Page).serve_forever()
