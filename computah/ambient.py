"""ambient: collects what the 4K ambient page shows and serves both on :7871 (ambient.html, /data.json).

Satellite (NOAA GOES-East), planes (adsb.fi, a point in the middle of the Hudson Valley, never the house) with the
usual route for the flight number (adsbdb, adsb.lol) and FAA airport delays, headlines word for word (BBC, NPR, NYT,
Guardian, countywatch), weather (NWS, plus home stations it checks; their rain from findu.com), tides and creeks (NOAA,
USGS), trains (Metro-North), outages (Central Hudson, Con Ed), air (Open-Meteo, NOAA, USGS), local meetings (countywatch),
the VPS and this PC as NET-RUNNER sees them, the house's internet (the router's own counters, ping), and our own devices. Filed flight plans come from FlightAware once flightaware.key is here.
Which town, stations, tide, streams and train stop:ambient-here.json next to this file, private, not in git (copy in ~/house/live).
Each source has its own clock and keeps its last good answer; the page shows how old that is.
Runs on computah as svc `ambient`. Page and code live in ~/.dotfiles/computah. Standard library only.
"""
import calendar
import datetime as dt
import html
import json
import math
import re
import socket
import subprocess
import threading
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor
from email.utils import parsedate_to_datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).parent
FARM = Path(r'C:\dev\computah\farm')
PORT = 7871
LAT, LON, MILES, NEAR = 41.45, -74.05, 150, 50  # nautical miles for the map; land miles from the town for the list
TOWN = {'name': 'Hudson Valley', 'lat': LAT, 'lon': LON, 'stations': [], 'streams': [], 'tide': '8518935', 'devices': []}
if (HERE / 'ambient-here.json').exists():
    TOWN.update(json.loads((HERE / 'ambient-here.json').read_text()))
AIRPORTS = ['JFK', 'LGA', 'EWR', 'HPN', 'SWF', 'TEB']  # close enough that the code says more than the city
GOES = 'https://cdn.star.nesdis.noaa.gov/GOES19/ABI/SECTOR/ne/GEOCOLOR/%s_GOES19-ABI-ne-GEOCOLOR-2400x2400.jpg'
FRAMES = 12
FILES = {'/kit.css': 'text/css', '/ambient-map.json': 'application/json', '/ambient-goes.json': 'application/json',
         '/ambient-goes.js': 'text/javascript', '/ambient-goes.png': 'image/png'}
WORLD = [('BBC', 'https://feeds.bbci.co.uk/news/world/rss.xml'), ('NPR', 'https://feeds.npr.org/1001/rss.xml'),
         ('NYT', 'https://rss.nytimes.com/services/xml/rss/nyt/HomePage.xml'), ('Guardian', 'https://www.theguardian.com/world/rss')]
TIDES = ('https://api.tidesandcurrents.noaa.gov/api/prod/datagetter?begin_date=%s&range=48&station=%s'
         '&product=predictions&datum=MLLW&time_zone=gmt&interval=hilo&units=english&format=json')
CREEKS = [('Rondout, Rosendale', 'ROSN6'), ('Wallkill, Gardiner', 'GRDN6')]
FLUFF = re.compile(r'horoscope|crossword|recipe|\bguide\b|\btips\b|^letter|^opinion|^editorial|obituar|things to do|'
                   r'this weekend|workshop|concert|festival|cartoon|best .* to|should we|\bJV\b|varsity|agenda|meeting of', re.I)

METRO_NORTH = 'https://api-endpoint.mta.info/Dataservice/mtagtfsfeeds/'
ENDS = {b'1': 'Grand Central', b'51': 'Poughkeepsie', b'46': 'Beacon', b'33': 'Croton-Harmon'}  # Hudson Line, by stop number
CENHUD = 'https://kubra.io/stormcenter/api/v1/stormcenters/d19170d4-3357-4f67-bc30-e88f85fc85c8/views/7e22d4b2-8c3d-4625-adc1-ffcdd2944de0/currentState?preview=false'
CONED = 'https://outagemap.coned.com/resources/data/external/interval_generation_data/'
# FlightAware: half a cent a lookup, $5 of it free each month. The count is on disk, so a restart can't forget what was spent.
FA_KEY, FA_SPENT, FA_MONTH = HERE / 'flightaware.key', HERE / 'flightaware-spent.json', 900

data, lock, trails, scans, routes, usual, filed = {}, threading.Lock(), {}, [], {}, {}, {}
watched = [0]  # when the page last asked for data
gone, types = {}, {}  # planes seen in the last day, by name; aircraft types seen near the house, by day
# Worth looking up for: aircraft types (ICAO codes) and transponder categories. Shown in blue with these words.
ODD = {'A124': 'giant freighter', 'A225': 'giant freighter', 'A3ST': 'Beluga', 'A337': 'Beluga', 'BLCF': 'Dreamlifter', 'SGUP': 'Super Guppy',
       'U2': 'spy plane', 'WB57': 'NASA research', 'DC3': 'old airliner', 'DC4': 'old airliner', 'DC6': 'old airliner', 'C46': 'old airliner',
       'CONI': 'old airliner', 'B703': 'old airliner', 'B721': 'old airliner', 'B722': 'old airliner', 'DC10': 'old airliner', 'MD11': 'MD-11',
       'B17': 'WWII bomber', 'B24': 'WWII bomber', 'B25': 'WWII bomber', 'B29': 'WWII bomber', 'P51': 'WWII fighter', 'SPIT': 'WWII fighter',
       'CORS': 'WWII fighter', 'B1': 'B-1 bomber', 'B2': 'stealth bomber', 'B52': 'B-52 bomber',
       'is B1': 'glider', 'is B2': 'balloon or blimp', 'is B6': 'drone', 'is B7': 'spacecraft'}
gateway, meter, ticks, since = {}, [], [], [0, None]  # the router's addresses, its last count, the last hour, online since


def get(url, method='GET', wait=20, headers=None):
    ask = urllib.request.Request(url, method=method, headers={'User-Agent': 'ambient-display/1.0', **(headers or {})})
    with urllib.request.urlopen(ask, timeout=wait) as r:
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


def miles(a, b):
    (y1, x1), (y2, x2) = [[math.radians(v) for v in p] for p in (a, b)]
    h = math.sin((y2 - y1) / 2) ** 2 + math.cos(y1) * math.cos(y2) * math.sin((x2 - x1) / 2) ** 2
    return 7918 * math.asin(math.sqrt(h))


def bearing(a, b):
    (y1, x1), (y2, x2) = [[math.radians(v) for v in p] for p in (a, b)]
    return math.degrees(math.atan2(math.sin(x2 - x1) * math.cos(y2),
                                   math.cos(y1) * math.sin(y2) - math.sin(y1) * math.cos(y2) * math.cos(x2 - x1))) % 360


def legs(call):
    """Every leg two free databases list for this flight number. They are often old, so fits() decides what to believe."""
    out = []
    for url in (f'https://api.adsbdb.com/v0/callsign/{call}', f'https://vrs-standing-data.adsb.lol/routes/{call[:2]}/{call}.json'):
        try:
            got = json.loads(get(url))
        except urllib.error.HTTPError as e:
            if e.code != 404:
                raise
            continue
        if 'response' in got:
            f = got['response']['flightroute']
            stops = [{'code': a['iata_code'], 'city': a['municipality'], 'at': (a['latitude'], a['longitude'])}
                     for a in (f['origin'], f['destination'])]
        else:
            stops = [{'code': a['iata'], 'city': a['location'], 'at': (a['lat'], a['lon'])} for a in got['_airports']]
        out += [(a, b) for a, b in zip(stops, stops[1:]) if a['code'] != b['code']]
    return out


def fits(leg, a):
    """How far out of the way this plane is for that leg, in miles; None if its place, heading or climb rules the leg out."""
    here, (start, end) = (a['lat'], a['lon']), leg
    gone, left, climb = miles(start['at'], here), miles(here, end['at']), a.get('baro_rate') or 0
    # the altitude the autopilot is set for gives a departure away; below 9,000 it can be a missed-approach setting
    dial = a.get('nav_altitude_mcp') or a['alt_baro']
    up, down = climb > 700 or dial > max(9000, a['alt_baro'] + 2000), climb < -700 or dial < a['alt_baro'] - 2000
    extra = gone + left - miles(start['at'], end['at'])
    off = abs((bearing(here, end['at']) - (a.get('track') or 0) + 180) % 360 - 180)
    if extra > 40 + .06 * (gone + left) or (off > 50 and gone > 45 and left > 70):
        return None
    if (up and a['alt_baro'] < 25000 and gone > 200) or (down and left > 250):
        return None
    return extra


def route(a):
    good = [(fits(leg, a), i) for i, leg in enumerate(routes.get((a.get('flight') or '').strip()) or [])]
    good = [g for g in good if g[0] is not None]
    if not good:
        return None
    return [{'code': s['code'], 'city': s['city']} for s in routes[a['flight'].strip()][min(good)[1]]]


def learn(calls):
    def one(call):
        try:
            routes[call] = legs(call)
        except (OSError, ValueError, KeyError, TypeError) as e:  # not an answer: ask again next time round
            print('route', call, repr(e)[:100], flush=True)
    with ThreadPoolExecutor(4) as pool:
        list(pool.map(one, calls))
    while len(routes) > 3000:
        del routes[next(iter(routes))]


def may_spend():
    """Count one FlightAware lookup before making it. Spread over the month: unused days carry forward, never past FA_MONTH."""
    now = dt.datetime.now(dt.timezone.utc)
    month, spent = now.strftime('%Y-%m'), {}
    if FA_SPENT.exists():
        spent = json.loads(FA_SPENT.read_text())  # an unreadable count stops lookups instead of starting again from zero
    n = 0
    if spent.get('month') == month:
        n = spent['n']
    if n >= FA_MONTH * now.day // calendar.monthrange(now.year, now.month)[1]:
        return False
    FA_SPENT.write_text(json.dumps({'month': month, 'n': n + 1}))
    return True


def when(text):
    if not text:
        return None
    return dt.datetime.fromisoformat(text.replace('Z', '+00:00')).timestamp()


def plans():
    """The filed flight plan of the nearest plane we haven't asked about, one at a time, and only while somebody has the page up."""
    with lock:
        near = sorted((data.get('planes') or {}).get('is') or [], key=lambda p: p['miles'])
    for call in [c for c, f in filed.items() if time.time() - f['asked'] > 43200]:
        del filed[call]
    # airline and charter flights, and private planes high enough that they must be on a plan
    want = [p['name'] for p in near if p['name'] not in filed and p['squawk'] != '1200' and p['miles'] <= 40
            and (re.fullmatch(r'[A-Z]{3}\d\w*', p['name']) or (re.fullmatch(r'N\d\w*', p['name']) and p['feet'] >= 18000))]
    if FA_KEY.exists() and want and time.time() - watched[0] < 90 and may_spend():
        call, now = want[0], dt.datetime.now(dt.timezone.utc)
        kind = 'designator'
        if call[0] == 'N' and call[1].isdigit():
            kind = 'registration'
        span = [(now + dt.timedelta(hours=h)).strftime('%Y-%m-%dT%H:%M:%SZ') for h in (-20, 1)]
        filed[call] = {'asked': time.time()}  # before asking, so an error can't spend the same money again
        found = json.loads(get(f'https://aeroapi.flightaware.com/aeroapi/flights/{call}?ident_type={kind}&max_pages=1&start={span[0]}&end={span[1]}',
                               headers={'x-apikey': FA_KEY.read_text().strip()}))['flights']
        for f in found:
            if (f.get('actual_off') or f.get('actual_out')) and not f.get('actual_on') and not f.get('cancelled'):
                a, b = [{'code': s.get('code_iata') or s.get('code') or '', 'city': s.get('city') or ''}
                        for s in (f.get('origin') or {}, f.get('destination') or {})]
                filed[call].update(route=f.get('route'), level=f.get('filed_altitude'), knots=f.get('filed_airspeed'), stops=[a, b],
                                   lands=when(f.get('estimated_on') or f.get('scheduled_on')), late=f.get('arrival_delay'))
                break
    return {call: f for call, f in filed.items() if 'stops' in f}


def message(b):
    """The fields of one protobuf message, as (number, value). The train feed comes in no other form."""
    i, out = 0, []

    def whole():
        nonlocal i
        n = shift = 0
        while True:
            c = b[i]
            i += 1
            n |= (c & 127) << shift
            shift += 7
            if c < 128:
                return n
    while i < len(b):
        key = whole()
        size = {1: 8, 5: 4}.get(key & 7)
        if key & 7 == 0:
            out.append((key >> 3, whole()))
            continue
        if size is None:
            size = whole()
        out.append((key >> 3, b[i:i + size]))
        i += size
    return out


def trains():
    """The next trains at our station, with how late and which track, and what Metro-North says is wrong on the line now."""
    if not TOWN.get('train'):
        return {'name': '', 'next': [], 'alerts': []}
    out, now = [], time.time()
    for n, entity in message(get(METRO_NORTH + 'mnr%2Fgtfs-mnr')):
        for m, update in message(entity) if n == 2 else []:
            if m != 3:
                continue
            stops = [dict(message(v)) for k, v in message(update) if k == 2]
            for s in stops:
                if s.get(4) == TOWN['train']['stop'].encode() and s is not stops[-1]:
                    t = dict(message(s.get(3) or s[2]))
                    late = t.get(1, 0)
                    if late >= 2 ** 63:  # early
                        late -= 2 ** 64
                    out.append({'to': ENDS.get(stops[-1].get(4), 'Hudson Line'), 'at': t[2], 'late': round(late / 60),
                                'track': dict(message(s.get(1005, b''))).get(1, b'').decode()})
    alerts = []
    for e in json.loads(get(METRO_NORTH + 'camsys%2Fmnr-alerts.json')).get('entity', []):
        a = e.get('alert') or {}
        live = any(int(p.get('start') or 0) <= now <= int(p.get('end') or 2 ** 40) for p in a.get('active_period') or [{}])
        kind = (a.get('transit_realtime.mercury_alert') or {}).get('alert_type', '')
        if live and 'chedule' not in kind and any(i.get('route_id') == '1' for i in a.get('informed_entity', [])):
            alerts.append(a['header_text']['translation'][0]['text'])
    return {'name': TOWN['train']['name'], 'next': sorted((t for t in out if t['at'] > now), key=lambda t: t['at'])[:8], 'alerts': alerts}


def power():
    """Customers without power across the two utilities that publish a count. Neither one says anything about our own town."""
    out = []
    for name in ('Central Hudson', 'Con Ed'):
        try:
            if name == 'Con Ed':
                folder = json.loads(get(CONED + 'metadata.json'))['directory']
                t = json.loads(get(CONED + folder + '/data.json'))['summaryFileData']
            else:
                folder = json.loads(get(CENHUD))['data']['interval_generation_data']
                t = json.loads(get(f'https://kubra.io/{folder}/public/summary-1/data.json'))['summaryFileData']['totals'][0]
            out.append({'name': name, 'out': t['total_cust_a']['val'], 'of': t['total_cust_s']})
        except (OSError, ValueError, KeyError, IndexError) as e:
            print('power', name, repr(e)[:100], flush=True)
    if not out:
        raise RuntimeError('no outage counts')
    return out


def air():
    """Air quality (a model, not a sensor), pressure now and three hours ago, and the two rare things: aurora and earthquakes."""
    aqi = json.loads(get(f'https://air-quality-api.open-meteo.com/v1/air-quality?latitude={TOWN["lat"]}&longitude={TOWN["lon"]}&current=us_aqi'))
    press = json.loads(get('https://aviationweather.gov/api/data/metar?ids=KHPN&hours=4&format=json'))
    press = sorted((dt.datetime.fromisoformat(m['reportTime'].replace('Z', '+00:00')).timestamp(), m['altim']) for m in press if m.get('altim'))
    before = [p for t, p in press if t <= press[-1][0] - 9000]
    kp = max(k['kp'] for k in json.loads(get('https://services.swpc.noaa.gov/products/noaa-planetary-k-index-forecast.json'))
             if 0 <= dt.datetime.fromisoformat(k['time_tag']).replace(tzinfo=dt.timezone.utc).timestamp() - time.time() + 10800 < 97200)
    since = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(days=2)).strftime('%Y-%m-%dT%H:%M:%S')
    quakes = json.loads(get(f'https://earthquake.usgs.gov/fdsnws/event/1/query?format=geojson&latitude={TOWN["lat"]}&longitude={TOWN["lon"]}'
                            f'&maxradiuskm=250&minmagnitude=2&starttime={since}'))['features']
    return {'aqi': aqi['current']['us_aqi'], 'hpa': press[-1][1], 'before': before[-1:], 'kp': kp,
            'quakes': [{'size': q['properties']['mag'], 'place': q['properties']['place'], 'at': q['properties']['time'] / 1000} for q in quakes]}


def week():
    """The next seven days, and when the sun is up."""
    spot = json.loads(get(f'https://api.weather.gov/points/{TOWN["lat"]},{TOWN["lon"]}'))['properties']
    sun = spot.get('astronomicalData') or {}
    return {'days': [{'at': when(p['startTime']), 'f': p['temperature'], 'day': p['isDaytime'], 'sky': p['shortForecast'],
                      'wet': p['probabilityOfPrecipitation']['value'] or 0} for p in json.loads(get(spot['forecast']))['properties']['periods']],
            'rise': when(sun.get('sunrise')), 'set': when(sun.get('sunset'))}


def delays():
    """FAA ground stops and delays at the airports these planes are using."""
    out = []
    for kind in ET.fromstring(get('https://nasstatus.faa.gov/api/airport-status-information')).iter('Delay_type'):
        name = kind.findtext('Name') or ''
        for d in kind.iter():
            if 'Closure' in name or d.findtext('ARPT') not in AIRPORTS:
                continue
            word = 'delays'
            if 'Stop' in name:
                word = 'ground stop'
            time_ = d.findtext('Avg') or d.findtext('.//Max') or d.findtext('End_Time') or ''
            out.append({'airport': d.findtext('ARPT'), 'what': word, 'time': time_, 'why': (d.findtext('Reason') or '').split(':')[0]})
    return out


def unusual_types(here):
    """Which of these aircraft types haven't been near the house in the 30 days before today. Says nothing until it has
    watched for two weeks. Kept on disk as {type: [the day before last it was seen, the last day]}, in days since 1970."""
    log, today = HERE / 'types-seen.json', int((time.time() + time.localtime().tm_gmtoff) // 86400)
    if not types:
        types.update(json.loads(log.read_text()) if log.exists() else {'since': today, 'seen': {}})
    changed = False
    for t in here:
        before, last = types['seen'].get(t, [0, 0])
        if last != today:
            types['seen'][t] = [last, today]
            changed = True
    if changed or not log.exists():
        log.write_text(json.dumps(types))
    if today - types['since'] < 14:
        return set()
    return {t for t in here if today - types['seen'][t][0] > 30}


def planes():
    found = json.loads(get(f'https://opendata.adsb.fi/api/v2/lat/{LAT}/lon/{LON}/dist/{MILES}'))
    out, now = [], time.time()
    seen = found.get('aircraft') or found.get('ac') or []
    seen = [a for a in seen if 'lat' in a]
    far = {a['hex']: miles((TOWN['lat'], TOWN['lon']), (a['lat'], a['lon'])) for a in seen}
    calls = {(a.get('flight') or '').strip() for a in seen if far[a['hex']] < NEAR + 15}
    learn([c for c in calls if re.fullmatch(r'[A-Z]{3}\d\w*', c) and c not in routes][:12])
    for a in seen:
        if not isinstance(a.get('alt_baro'), (int, float)):
            continue
        trail = trails.setdefault(a['hex'], [])
        trail.append((now, round(a['lon'], 4), round(a['lat'], 4)))
        trail[:] = [p for p in trail if now - p[0] < 600]
        out.append({'name': (a.get('flight') or '').strip() or a.get('r') or a['hex'], 'what': a.get('desc') or a.get('t') or '',
                    'owner': a.get('ownOp') or '', 'feet': a['alt_baro'], 'knots': round(a.get('gs') or 0),
                    'climb': a.get('baro_rate') or 0, 'track': a.get('track') or 0, 'mil': bool((a.get('dbFlags') or 0) & 1),
                    'miles': round(far[a['hex']]), 'route': route(a),
                    'set': a.get('nav_altitude_mcp'), 'squawk': a.get('squawk') or '', 'trail': [p[1:] for p in trail[-(30 if far[a['hex']] < NEAR + 15 else 1):]]})
    for h in [h for h, t in trails.items() if now - t[-1][0] > 600]:
        del trails[h]
    kinds = {a['hex']: a.get('t') for a in seen if far[a['hex']] <= NEAR and a.get('t')}
    new = unusual_types(set(kinds.values()))
    for p, a in zip(out, (a for a in seen if isinstance(a.get('alt_baro'), (int, float)))):
        p['rare'] = (ODD.get(a.get('t')) or ODD.get(f"is {a.get('category')}") or ('noted by spotters' if (a.get('dbFlags') or 0) & 2 else '')
                     or ('low overhead' if p['miles'] <= 3 and p['feet'] <= 3000 else '')
                     or ('first in a month' if kinds.get(a['hex']) in new else ''))
    for p in (p for p in out if p['miles'] <= NEAR or p['rare']):  # remember each one at its closest to the house
        old = gone.get(p['name'])
        if not old or now - old['at'] > 3600 or p['miles'] < old['miles']:
            old = {k: p[k] for k in ('name', 'what', 'owner', 'miles', 'feet', 'route', 'squawk')}
        gone[p['name']] = {**old, 'route': p['route'] or old['route'], 'rare': p['rare'] or old.get('rare', ''), 'at': now}
    return out


def passed():
    """The last planes to leave the map, newest first. On disk, so a restart doesn't empty the list."""
    kept = HERE / 'planes-passed.json'
    if not gone and kept.exists():
        gone.update(json.loads(kept.read_text()))
    now = time.time()
    recent = sorted((p for p in list(gone.values()) if now - p['at'] < 86400), key=lambda p: -p['at'])[:80]
    for name in set(gone) - {p['name'] for p in recent}:
        del gone[name]
    kept.write_text(json.dumps({p['name']: p for p in recent}))
    return [p for p in recent if now - p['at'] > 60][:20]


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
    spot = json.loads(get(f'https://api.weather.gov/points/{TOWN["lat"]},{TOWN["lon"]}'))['properties']['forecastHourly']
    return [{'at': dt.datetime.fromisoformat(p['startTime']).timestamp(), 'f': p['temperature'], 'day': p['isDaytime'],
             'wet': p['probabilityOfPrecipitation']['value'] or 0, 'sky': p['shortForecast'], 'wind': p['windSpeed']}
            for p in json.loads(get(spot))['properties']['periods'][:37]]


def tides():
    today = dt.datetime.now(dt.timezone.utc)
    return [{'at': dt.datetime.fromisoformat(p['t']).replace(tzinfo=dt.timezone.utc).timestamp(), 'ft': float(p['v']), 'high': p['type'] == 'H'}
             for p in json.loads(get(TIDES % (today.strftime('%Y%m%d'), TOWN['tide'])))['predictions']]


def water():
    """Two creeks against the height where flooding starts."""
    creeks = []
    for name, gauge in CREEKS:
        g = json.loads(get(f'https://api.water.noaa.gov/nwps/v1/gauges/{gauge}'))
        now = g['status']['observed']
        creeks.append({'name': name, 'ft': now['primary'], 'flood': g['flood']['categories']['minor']['stage'],
                       'at': dt.datetime.fromisoformat(now['validTime'].replace('Z', '+00:00')).timestamp()})
    return creeks


def streams():
    """Flow now, and the middle value for this day of the year over the gauge's whole record (USGS)."""
    ids, day = ','.join(s['id'] for s in TOWN['streams']), dt.date.today()
    if not ids:
        return []
    if usual.get('day') != day:
        usual.clear()  # yesterday's values are wrong today; without them the page still shows the flow
        try:
            table = get(f'https://waterservices.usgs.gov/nwis/stat/?format=rdb&sites={ids}&statReportType=daily&statTypeCd=median&parameterCd=00060', wait=60)
            rows = [l.split('\t') for l in table.decode().splitlines() if l and l[0] != '#']
            head = {k: i for i, k in enumerate(rows[0])}
            usual.update({r[head['site_no']]: float(r[head['p50_va']]) for r in rows[2:]
                          if (r[head['month_nu']], r[head['day_nu']]) == (str(day.month), str(day.day))}, day=day)
        except (OSError, ValueError, KeyError, IndexError) as e:
            print('usual flow', repr(e)[:100], flush=True)
    now = {t['sourceInfo']['siteCode'][0]['value']: t['values'][0]['value'][-1] for t in json.loads(get(
        f'https://waterservices.usgs.gov/nwis/iv/?format=json&sites={ids}&parameterCd=00060'))['value']['timeSeries'] if t['values'][0]['value']}
    return [{'name': s['name'], 'flow': float(now[s['id']]['value']), 'usual': usual.get(s['id'])} for s in TOWN['streams'] if s['id'] in now]


def stations():
    """Nearby stations as NWS passes them on; it blanks a reading it doesn't trust. Rain since midnight is the station's own."""
    rain = {}
    try:
        page = get(f'http://www.findu.com/cgi-bin/wxnear.cgi?lat={TOWN["lat"]}&lon={TOWN["lon"]}&noold=1&limits=1').decode('latin-1')
        for r in re.split(r'<tr>', page)[2:]:
            cells = [re.sub('<.*?>', '', c).strip() for c in re.split(r'<td[^>]*>', r)[1:]]
            if len(cells) > 10 and re.fullmatch(r'\d*\.?\d+', cells[10]):
                rain[cells[0]] = float(cells[10])
    except OSError as e:
        print('rain', repr(e)[:100], flush=True)

    def one(s):
        try:
            seen = json.loads(get(f'https://api.weather.gov/stations/{s["id"]}/observations?limit=3'))['features']
        except OSError as e:
            print('station', s['id'], repr(e)[:100], flush=True)
            return None
        if not seen:
            return None
        p = seen[0]['properties']
        lon, lat = seen[0]['geometry']['coordinates']
        return {'name': s['name'], 'miles': round(miles((TOWN['lat'], TOWN['lon']), (lat, lon))), 'c': p['temperature']['value'],
                'kmh': p['windSpeed']['value'], 'gust': p['windGust']['value'], 'rain': rain.get(s.get('call')),
                'at': dt.datetime.fromisoformat(p['timestamp']).timestamp()}
    with ThreadPoolExecutor(4) as pool:
        out = [s for s in pool.map(one, TOWN['stations']) if s and time.time() - s['at'] < 5400]
    if TOWN['stations'] and not out:
        raise RuntimeError('no stations')
    return sorted(out, key=lambda s: s['miles'])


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
        title = re.sub(r'^News 12 \| [^|]+ \| ', '', html.unescape(n['title'] or '').strip())
        key = title.lower()[:40]
        if not title or key in seen or FLUFF.search(title):
            continue
        seen.add(key)
        at = dt.datetime.fromisoformat(n['first_seen']).replace(tzinfo=dt.timezone.utc).timestamp()
        out.append({'from': n['source'].replace('GDELT · ', ''), 'title': title, 'at': at})
    return out[:40]


def weather():
    p = json.loads(get('https://api.weather.gov/stations/KSWF/observations/latest'))['properties']
    alerts = json.loads(get(f'https://api.weather.gov/alerts/active?point={TOWN["lat"]},{TOWN["lon"]}'))['features']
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


def ping(host, times=1):
    """The fastest of a few replies in ms, or None. No console window: this runs behind a fullscreen page."""
    out = subprocess.run(['ping', '-n', str(times), '-w', '1000', host], capture_output=True, text=True, timeout=15,
                         creationflags=getattr(subprocess, 'CREATE_NO_WINDOW', 0)).stdout
    return min((int(ms) for ms in re.findall(r'time[=<](\d+)ms', out)), default=None)


def router(do):
    """Ask the router's own UPnP counters. Read-only calls; its address is found again whenever it stops answering."""
    kind = 'urn:schemas-upnp-org:service:%s:1' % ('WANIPConnection' if do == 'GetStatusInfo' else 'WANCommonInterfaceConfig')
    if not gateway:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(('1.1.1.1', 53))  # sends nothing; says which network card faces the router
            card = s.getsockname()[0]
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(card))
            s.settimeout(3)
            s.sendto(b'M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: "ssdp:discover"\r\nMX: 1\r\n'
                     b'ST: urn:schemas-upnp-org:device:InternetGatewayDevice:1\r\n\r\n', ('239.255.255.250', 1900))
            reply, (host, _) = s.recvfrom(4096)
        where = re.search(rb'(?i)location: *(http://([\d.]+):\d+)(\S*)', reply)
        if where[2].decode() != host:
            raise ValueError('gateway answer points somewhere else')
        base = where[1].decode()
        page = get(base + where[3].decode(), wait=5).decode()
        gateway.update({t: base + u for t, u in re.findall(r'<serviceType>(.*?)</serviceType>.*?<controlURL>(.*?)</controlURL>', page, re.S)})
    body = (f'<?xml version="1.0"?><s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
            f's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body><u:{do} xmlns:u="{kind}"/></s:Body></s:Envelope>')
    ask = urllib.request.Request(gateway[kind], body.encode(), {'Content-Type': 'text/xml', 'SOAPAction': f'"{kind}#{do}"'})
    try:
        with urllib.request.urlopen(ask, timeout=5) as r:
            return int(re.search(r'<New(?:Total\w+|Uptime)>(\d+)<', r.read().decode())[1])
    except Exception:
        gateway.clear()
        raise


def net():
    """The whole house's internet: Mbps each way and ping, every 10 seconds, kept for an hour.
    The byte counters start over every 4.3 GB (40 seconds flat out), so this can't run much slower."""
    ms = ping('1.1.1.1') or ping('8.8.8.8')
    now, down, up = time.time(), None, None
    try:
        count = router('GetTotalBytesReceived'), router('GetTotalBytesSent')
        if meter and now - meter[0] < 35:
            down, up = ((b - a) % 2**32 for a, b in zip(meter[1], count))
            if max(down, up) * 8 / (now - meter[0]) > 2.5e9:  # faster than the line: the router restarted
                down = up = None
        gap = now - meter[0] if meter else 0
        meter[:] = [now, count]
    except Exception as e:  # ping is still worth showing
        print(dt.datetime.now().isoformat(timespec='seconds'), 'router', repr(e)[:160], flush=True)
        gap = 0
    ticks.append({'at': now, 'ms': ms, 'down': down, 'up': up, 'gap': gap})
    ticks[:] = [t for t in ticks if now - t['at'] < 3600]
    if now - since[0] > 600:
        try:
            since[:] = [now, now - router('GetStatusInfo')]
        except Exception:
            pass

    def rate(way):  # Mbps, the last half hour
        return [None if t[way] is None else round(t[way] * 8 / t['gap'] / 1e6, 2) for t in ticks[-180:]]
    return {'down': rate('down'), 'up': rate('up'), 'ms': [t['ms'] for t in ticks[-180:]], 'online': since[1],
            'mb': [round(sum(t[w] or 0 for t in ticks) / 1e6) for w in ('down', 'up')], 'mins': round((now - ticks[0]['at']) / 60),
            'tries': len(ticks), 'lost': sum(t['ms'] is None for t in ticks), 'dark': all(t['ms'] is None for t in ticks[-3:])}


def devices():
    """Our own named devices, by address. Nobody else's, and no scan."""
    every = [ip for d in TOWN['devices'] for ip in d['ips']]
    with ThreadPoolExecutor(8) as pool:
        ms = dict(zip(every, pool.map(lambda ip: ping(ip, 3), every)))
    return [{'name': d['name'], 'ms': [ms[ip] for ip in d['ips']]} for d in TOWN['devices']]


def house():
    """Hue readings, sent by the iMac (~/house/live/hue-readings), and when the iMac's last backup landed on this PC."""
    got = json.loads((HERE / 'house.json').read_text())
    saved = [f.stat().st_mtime for f in Path(TOWN['backup']).iterdir()]
    return {**got, 'backup': max(saved, default=None)}


JOBS = [(passed, 30), (net, 10), (devices, 60), (house, 60), (goes, 60), (planes, 20), (world, 300), (local, 300), (weather, 600), (forecast, 1200), (water, 900), (tides, 3600), (streams, 900), (stations, 600),
        (delays, 300), (meetings, 3600), (vps, 30), (plans, 120), (trains, 60), (power, 900), (air, 1800), (week, 3600)]


def run(job, every):
    while True:
        rest = every
        try:
            got = job()
            with lock:
                data[job.__name__] = {'at': time.time(), 'is': got}
        except Exception as e:  # keep the last good answer; the page shows its age
            print(dt.datetime.now().isoformat(timespec='seconds'), job.__name__, repr(e)[:160], flush=True)
            rest = min(every, 60)
        time.sleep(rest)


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split('?')[0]
        if path == '/data.json':
            if self.headers.get('Referer'):  # the page, not somebody's curl
                watched[0] = time.time()
            with lock:
                body = json.dumps({'now': time.time(), 'game': (FARM / 'GAME_ON').exists(),
                                   'town': {k: TOWN[k] for k in ('name', 'lat', 'lon')},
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
