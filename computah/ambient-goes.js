// The satellite half of ambient.html: GOES-East zoomed to the Hudson Valley and its neighbors, taken apart and redrawn for a black OLED.
// ambient.html draws the planes over it, placed with GOES.xy.
//   dots      cloud, from NOAA's color picture: denser = thicker. Two screen pixels each, blue-noise dither (fixed, so still ground doesn't shimmer)
//   white     town lights, night only
//   lines     cloud-top temperature from the infrared band, at -20, -40 and -60 °F. Colder = taller, and more likely to be raining or snowing
//   arrows    where the cloud will be in an hour if it keeps moving as it did over the last half hour. Against NOAA's own cloud winds:
//             low cloud agrees within a few mph; high, fast cloud has the right direction but reads 10-30% fast
// Plays the last hour, then holds the newest scan for half a minute.
// ambient-goes.json: outlines (Natural Earth) and place in the picture's pixels, and the infrared color scale, measured 2026-12-30
// against NOAA's own temperature file for two scans (about 1 °C off on average). It has never seen tops colder than -56 °C.
// ambient-goes.png: green = the lines NOAA paints on, so they can be left out; blue = the 64x64 noise tile.
const GOES = (() => {
const SRC = 2355, OFF = 45, CELL = 2          // the picture without NOAA's caption bar; screen pixels per dot
const W = 785, MID = [41.45, -74.05]          // how much of the picture shows (half a km each), and what's in the middle
const LIT = .17, CLOUD = 135, LAMP = 185      // most dots that may be on; brightness of cloud and of lights
const G = 589, KM = 0.5 * SRC / G             // the temperature grid, about 2 km a cell
const LEVELS = [[-20, 205, 1.4], [-40, 230, 2], [-60, 255, 2.8]]   // °F, grey, line width
const PLACES = [['Albany', 42.65, -73.76], ['New York', 40.71, -74.01, 1], ['Hartford', 41.76, -72.68], ['New Haven', 41.31, -72.92], ['Scranton', 41.41, -75.66],
  ['Binghamton', 42.1, -75.91], ['Allentown', 40.6, -75.47], ['Kingston', 41.93, -74], ['Poughkeepsie', 41.7, -73.92], ['Pittsfield', 42.45, -73.25], ['Trenton', 40.22, -74.76]]
const sat = document.getElementById('sat'), cv = document.getElementById('cv'), ctx = cv.getContext('2d')
const N = Math.floor(sat.clientHeight * devicePixelRatio / CELL), P = N * CELL, Z = P / W, VH = P / 100
cv.width = cv.height = P; cv.style.width = cv.style.height = P / devicePixelRatio + 'px'
let resized; addEventListener('resize', () => { clearTimeout(resized); resized = setTimeout(() => location.reload(), 600) })
const frames = new Map()
let X0 = 0, Y0 = 0
let order = [], at = 0, geo = null, painted, noise, tempOf, base, drift = [], busy = false

const C = f => (f - 32) * 5 / 9
const grey = g => `rgb(${g},${g},${Math.min(255, g + 6)})`

// ---- where a latitude and longitude lands in the picture (GOES fixed grid, 14 microradians a pixel)
function place(lat, lon) {
  const H = 42164160, a = 6378137, b = 6356752.31414, k = Math.PI / 180, r2 = (b / a) ** 2, l = (lon + 75) * k
  const p = Math.atan(r2 * Math.tan(lat * k)), r = b / Math.sqrt(1 - (1 - r2) * Math.cos(p) ** 2)
  const x = H - r * Math.cos(p) * Math.cos(l), y = -r * Math.cos(p) * Math.sin(l), z = r * Math.sin(p)
  return [Math.asin(-y / Math.hypot(x, y, z)) / 13.9996e-6 + geo.at[1] - OFF, -Math.atan(z / x) / 13.9996e-6 + geo.at[2]]
}

const xy = (lat, lon) => { const p = place(lat, lon); return [(p[0] - X0) * Z, (p[1] - Y0) * Z] }
const zoomed = (c, k = Z) => c.setTransform(k, 0, 0, k, -X0 * Z, -Y0 * Z)

async function pixels(url) {
  const r = await fetch(url); if (!r.ok) throw Error(r.status)
  const im = await createImageBitmap(await r.blob()), c = new OffscreenCanvas(im.width, im.height), x = c.getContext('2d', { willReadFrequently: true })
  x.drawImage(im, 0, 0); im.close(); return x.getImageData(0, 0, c.width, c.height).data
}

// average the picture into size x size cells, skipping NOAA's lines; a cell that is all line takes its neighbors' color
function cells(p, size, x0 = 0, y0 = 0, w = SRC) {
  const sum = new Float32Array(size * size * 3), n = new Uint16Array(size * size)
  for (let y = 0; y < w; y++) {
    const row = (y * size / w | 0) * size
    for (let x = 0; x < w; x++) {
      const s = (y + y0) * 2400 + x + x0 + OFF; if (painted[s]) continue
      const k = row + (x * size / w | 0), i = s * 4
      sum[k * 3] += p[i]; sum[k * 3 + 1] += p[i + 1]; sum[k * 3 + 2] += p[i + 2]; n[k]++
    }
  }
  let empty = []
  for (let k = 0; k < n.length; k++) { if (n[k]) for (let c = 0; c < 3; c++) sum[k * 3 + c] /= n[k]; else empty.push(k) }
  for (let pass = 0; empty.length && pass < 12; pass++) {
    const found = []
    for (const k of empty) {
      let m = 0, a = 0, b = 0, c = 0
      for (const j of [k - 1, k + 1, k - size, k + size, k - size - 1, k - size + 1, k + size - 1, k + size + 1]) if (n[j]) { m++; a += sum[j * 3]; b += sum[j * 3 + 1]; c += sum[j * 3 + 2] }
      if (m) found.push([k, a / m, b / m, c / m])
    }
    for (const [k, a, b, c] of found) { sum[k * 3] = a; sum[k * 3 + 1] = b; sum[k * 3 + 2] = c; n[k] = 1 }
    empty = empty.filter(k => !n[k])
  }
  return sum
}

// the part that shows, smoothly enlarged to one value per dot
function enlarge(p) {
  const c = cells(p, W, X0, Y0, W), o = new Float32Array(N * N * 3)
  for (let y = 0; y < N; y++) for (let x = 0; x < N; x++) {
    const u = Math.max(0, Math.min(W - 1.001, (x + .5) * W / N - .5)), v = Math.max(0, Math.min(W - 1.001, (y + .5) * W / N - .5)), i = u | 0, j = v | 0, a = u - i, b = v - j
    for (let q = 0; q < 3; q++) { const at = (m, n) => c[(n * W + m) * 3 + q]; o[(y * N + x) * 3 + q] = (at(i, j) * (1 - a) + at(i + 1, j) * a) * (1 - b) + (at(i, j + 1) * (1 - a) + at(i + 1, j + 1) * a) * b }
  }
  return o
}

function blur(v, n, r) {   // two box passes each way, edges held
  let a = v
  for (let pass = 0; pass < 4; pass++) {
    const o = new Float32Array(n * n), step = pass % 2 ? n : 1, lane = pass % 2 ? 1 : n
    for (let l = 0; l < n; l++) {
      const q = i => a[l * lane + Math.max(0, Math.min(n - 1, i)) * step]; let s = 0
      for (let i = -r; i <= r; i++) s += q(i)
      for (let i = 0; i < n; i++) { o[l * lane + i * step] = s / (2 * r + 1); s += q(i + r + 1) - q(i - r) }
    }
    a = o
  }
  return a
}

function scale(lut) {   // infrared color -> °C, as a 32x32x32 table
  const e = []
  for (let i = 0; i < lut.length - 1; i++) for (let f = 0; f < 1; f += .25) e.push(lut[i].map((a, j) => a + (lut[i + 1][j] - a) * f))
  const t = new Float32Array(32768)
  for (let i = 0; i < 32768; i++) {
    const r = (i >> 10) * 8 + 4, g = (i >> 5 & 31) * 8 + 4, b = (i & 31) * 8 + 4; let best = 1e9
    for (const q of e) { const w = (q[1] - r) ** 2 + (q[2] - g) ** 2 + (q[3] - b) ** 2; if (w < best) { best = w; t[i] = q[0] } }
  }
  return t
}

// ---- contours: marching squares on the smoothed temperatures, leaving out specks
function contour(t, c) {
  const inside = new Uint8Array(G * G), seen = new Uint8Array(G * G); for (let i = 0; i < t.length; i++) inside[i] = t[i] < c ? 1 : 0
  for (let i = 0; i < t.length; i++) if (inside[i] && !seen[i]) {
    const blob = [i]; seen[i] = 1
    for (let h = 0; h < blob.length; h++) { const k = blob[h], x = k % G
      for (const j of [x && k - 1, x < G - 1 && k + 1, k - G, k + G]) if (j > 0 && j < G * G && inside[j] && !seen[j]) { seen[j] = 1; blob.push(j) } }
    if (blob.length < 90) for (const k of blob) inside[k] = 0
  }
  const path = new Path2D(), spots = [], v = i => inside[i] ? Math.min(t[i], c - .01) : Math.max(t[i], c + .01), s = SRC / G
  for (let y = 0; y < G - 1; y++) for (let x = 0; x < G - 1; x++) {
    const i = y * G + x, q = [i, i + 1, i + G + 1, i + G], m = inside[q[0]] + inside[q[1]] + inside[q[2]] + inside[q[3]]
    if (!m || m === 4) continue
    const cut = (a, b, ax, ay, bx, by) => { if (inside[a] === inside[b]) return null; const f = (c - v(a)) / (v(b) - v(a)); return [(x + .5 + ax + (bx - ax) * f) * s, (y + .5 + ay + (by - ay) * f) * s] }
    const e = [cut(q[0], q[1], 0, 0, 1, 0), cut(q[1], q[2], 1, 0, 1, 1), cut(q[2], q[3], 1, 1, 0, 1), cut(q[3], q[0], 0, 1, 0, 0)].filter(Boolean)
    for (let k = 0; k + 1 < e.length; k += 2) { path.moveTo(...e[k]); path.lineTo(...e[k + 1]) }
    spots.push(e[0])
  }
  return { path, spots }
}

async function read(f) {
  const p = await pixels(f.url), c = enlarge(p), v = new Float32Array(N * N), lamp = new Uint8Array(N * N)
  for (let k = 0; k < N * N; k++) {
    const r = c[k * 3], g = c[k * 3 + 1], b = c[k * 3 + 2], l = .3 * r + .59 * g + .11 * b, x = k % N, y = k / N | 0
    const warm = Math.min(1, Math.max(0, (r - b - 14) / 40))
    v[k] = Math.max(0, Math.min(1, (l - 52) / 185)) * (1 - warm)
    if (warm > .6 && r > 95 && (r - 95) / 170 > noise[(y & 63) * 64 + (x & 63)]) lamp[k] = 1
  }
  // bring up the texture inside a cloud deck: each dot is judged a little against its surroundings
  const wide = blur(v, N, Math.round(N / 20)); for (let k = 0; k < v.length; k++) v[k] = Math.max(0, Math.min(1, v[k] + .9 * (v[k] - wide[k])))
  const out = { ok: true, v, lamp }
  try {
    const q = cells(await pixels(f.url.replaceAll('GEOCOLOR', '13')), G), t = new Float32Array(G * G)
    for (let k = 0; k < G * G; k++) t[k] = tempOf[(q[k * 3] >> 3) << 10 | (q[k * 3 + 1] >> 3) << 5 | q[k * 3 + 2] >> 3]
    for (let y = G * .925 | 0; y < G; y++) for (let x = 0; x < G * .075; x++) t[y * G + x] = 0   // the logo
    out.temp = t; const soft = blur(t, G, 2); out.lines = LEVELS.map(l => contour(soft, C(l[0])))
  } catch (e) { }   // no infrared for this scan: the cloud still plays, without lines
  return out
}

// one brightness curve for the whole hour, set so the newest scan lights at most LIT of its dots
function bendFor({ v }) {
  let lo = 1, hi = 9
  for (let k = 0; k < 12; k++) { const g = (lo + hi) / 2; let s = 0, n = 0; for (let i = 0; i < v.length; i += 7) { s += v[i] ** g; n++ } if (s / n > LIT) lo = g; else hi = g }
  return Math.max(1.4, hi)
}
function dots(s, bend) {
  const c = new OffscreenCanvas(N, N), x = c.getContext('2d'), im = x.createImageData(N, N), o = im.data
  for (let y = 0, k = 0; y < N; y++) for (let i = 0; i < N; i++, k++) {
    let g = 0; if (s.lamp[k]) g = LAMP; else if (.72 * s.v[k] ** bend > noise[(y & 63) * 64 + (i & 63)]) g = CLOUD
    const j = k * 4; o[j] = o[j + 1] = g; o[j + 2] = g ? Math.min(255, g + 6) : 0; o[j + 3] = 255
  }
  x.putImageData(im, 0, 0); s.bend = bend; s.dots = c
}

// ---- drift: match patches of the infrared picture against the one half an hour before
function movement(now, then, hours) {
  const out = [], R = 20, reach = Math.ceil(110 * hours * 1.609 / KM)   // up to 110 mph
  const score = (x, y, dx, dy) => {
    let a = 0, b = 0, aa = 0, bb = 0, ab = 0, n = 0
    for (let j = -R; j <= R; j += 2) for (let i = -R; i <= R; i += 2) { const p = now[(y + j) * G + x + i], q = then[(y + j - dy) * G + x + i - dx]; a += p; b += q; aa += p * p; bb += q * q; ab += p * q; n++ }
    const va = aa / n - (a / n) ** 2, vb = bb / n - (b / n) ** 2; if (va < 2 || vb < 1) return -1   // nothing there to follow
    return (ab / n - a * b / n / n) / Math.sqrt(va * vb)
  }
  const edge = R + reach + 2
  for (let y = edge; y < G - edge; y += 34) for (let x = edge; x < G - edge; x += 34) {
    if (x * SRC / G < X0 - 60 || x * SRC / G > X0 + W + 60 || y * SRC / G < Y0 - 60 || y * SRC / G > Y0 + W + 60) continue   // out of view
    let best = [-1, 0, 0]
    for (let dy = -reach; dy <= reach; dy += 3) for (let dx = -reach; dx <= reach; dx += 3) { const s = score(x, y, dx, dy); if (s > best[0]) best = [s, dx, dy] }
    for (let dy = best[2] - 2, y1 = dy + 4, x0 = best[1] - 2; dy <= y1; dy++) for (let dx = x0; dx <= x0 + 4; dx++) { const s = score(x, y, dx, dy); if (s > best[0]) best = [s, dx, dy] }
    if (best[0] < .7 || best[0] - score(x, y, 0, 0) < .08) continue   // unsure, or it's the ground
    if (Math.max(Math.abs(best[1]), Math.abs(best[2])) >= reach) continue
    out.push({ x, y, dx: best[1] / hours, dy: best[2] / hours })
  }
  // under about 12 mph it may be the ground; otherwise keep an arrow only if a neighbor and it agree
  const len = a => Math.hypot(a.dx, a.dy), moving = out.filter(a => len(a) * KM > 19)
  return moving.filter(a => moving.some(b => b !== a && Math.hypot(a.x - b.x, a.y - b.y) < 70 && Math.hypot(a.dx - b.dx, a.dy - b.dy) < .4 * Math.min(len(a), len(b))))
}
function mph(a) {   // the picture is squeezed toward the horizon, so measure on the ground
  const s = SRC / G, u = [(a.x + .5) * s, (a.y + .5) * s]; let lat = 40, lon = -75
  for (let i = 0; i < 8; i++) { const p = place(lat, lon), q = place(lat + .1, lon), r = place(lat, lon + .1), A = (r[0] - p[0]) * 10, B = (q[0] - p[0]) * 10, D = (r[1] - p[1]) * 10, E = (q[1] - p[1]) * 10, det = A * E - B * D
    a.jac = [A, B, D, E, det]; const ex = u[0] - p[0], ey = u[1] - p[1]; lon += (E * ex - B * ey) / det; lat += (A * ey - D * ex) / det }
  const [A, B, D, E, det] = a.jac, X = a.dx * s, Y = a.dy * s, east = (E * X - B * Y) / det * 69.17 * Math.cos(lat * Math.PI / 180), north = (A * Y - D * X) / det * 69.05
  return { lat, lon, mph: Math.hypot(east, north), from: (Math.atan2(-east, -north) * 180 / Math.PI + 360) % 360 }
}

// ---- drawing
function outlines() {
  base = new OffscreenCanvas(P, P); const x = base.getContext('2d'); zoomed(x); x.lineJoin = 'round'
  for (const [set, g, w] of [['border', 88, 1.1], ['coast', 150, 1.3]]) { x.strokeStyle = grey(g); x.lineWidth = w / Z; x.beginPath(); for (const l of geo[set]) l.forEach((p, i) => i ? x.lineTo(...p) : x.moveTo(...p)); x.stroke() }
}
function label(text, x, y, g, align = 'left', size = 1.1) {
  ctx.font = `${size * VH}px ${getComputedStyle(document.body).fontFamily}`; ctx.textAlign = align; ctx.textBaseline = 'middle'; ctx.lineJoin = 'round'
  ctx.strokeStyle = '#000'; ctx.lineWidth = .5 * size * VH; ctx.strokeText(text, x, y); ctx.fillStyle = grey(g); ctx.fillText(text, x, y)
}
function draw(i) {
  const f = order[i], s = f && frames.get(f.url); if (!s?.ok || !base) return
  const newest = frames.get(order.at(-1).url), bend = newest?.bend || s.bend || bendFor(s)
  if (s.bend !== bend) dots(s, bend)
  ctx.imageSmoothingEnabled = false; ctx.drawImage(s.dots, 0, 0, P, P); ctx.drawImage(base, 0, 0)
  const taken = []
  const free = (x, y, r) => { if (x < 6 * VH || y < 3 * VH || x > P - 6 * VH || y > P - 9 * VH || taken.some(t => Math.hypot(t[0] - x, t[1] - y) < r)) return false; taken.push([x, y]); return true }
  const towns = PLACES.map(([name, lat, lon, big]) => [name, ...xy(lat, lon), big]); for (const [, x, y] of towns) taken.push([x, y], [x + 5 * VH, y])
  if (s.lines) LEVELS.forEach(([deg, g, w], k) => { zoomed(ctx); ctx.lineCap = 'round'; ctx.strokeStyle = '#000'; ctx.lineWidth = (w + 6) / Z; ctx.stroke(s.lines[k].path); ctx.strokeStyle = grey(g); ctx.lineWidth = w / Z; ctx.stroke(s.lines[k].path); ctx.resetTransform() })
  for (const [name, x, y, big] of towns) { ctx.fillStyle = '#000'; ctx.fillRect(x - 3, y - 3, 7, 7); ctx.fillStyle = '#fff'; ctx.fillRect(x - 1, y - 1, 3, 3); label(name, x + .6 * VH, y, big ? 210 : 165, 'left', .8) }
  if (s.lines && i === order.length - 1) LEVELS.forEach(([deg, g], k) => { let n = 0; for (const q of s.lines[k].spots) { const p = [(q[0] - X0) * Z, (q[1] - Y0) * Z]; if (n < 4 && free(p[0], p[1], 11 * VH)) { n++; label(deg + '°', p[0], p[1], Math.max(150, g), 'center', .75) } } })
  if (i === order.length - 1) for (const a of drift) {
    const k = SRC / G * Z, x = (a.x + .5) * k - X0 * Z, y = (a.y + .5) * k - Y0 * Z, X = x + a.dx * k, Y = y + a.dy * k, t = Math.atan2(Y - y, X - x), h = .6 * VH
    for (const [c, w] of [['#000', 5], ['#8a8a92', 1.6]]) { ctx.strokeStyle = c; ctx.lineWidth = w; ctx.beginPath(); ctx.moveTo(x, y); ctx.lineTo(X, Y); ctx.moveTo(X - h * Math.cos(t - .45), Y - h * Math.sin(t - .45)); ctx.lineTo(X, Y); ctx.lineTo(X - h * Math.cos(t + .45), Y - h * Math.sin(t + .45)); ctx.stroke() }
    if (a.mph) label(Math.round(a.mph), x - .8 * VH * Math.cos(t), y - .8 * VH * Math.sin(t), 165, 'center', .75)
  }
  caption(i, f, s)
}
function caption(i, f, s) {
  // on the page's 64 lines, level with the last three on the right
  const u = P / 64, y = P - 4 * u, one = 2 * VH, two = P / 3; ctx.fillStyle = '#000'; ctx.fillRect(0, y, P, 4 * u)
  order.forEach((_, k) => { ctx.fillStyle = grey(k <= i ? 200 : 60); ctx.fillRect(one + k * 1.7 * VH, y + 2.5 * u, 1.4 * VH, 2) })
  label(`NOAA GOES-East ${new Date(f.at * 1000).toLocaleTimeString('en-US', { hour: 'numeric', minute: '2-digit' })}`, one, y + 1.5 * u, 235)
  label('White: planes · Pink: look now · Blue: rare · Dots: cloud, brighter for town lights', two, y + 1.5 * u, 150)
  label('Lines: cloud tops in °F, colder is taller · Grey arrows: cloud in the next hour, mph', two, y + 2.5 * u, 150)
}

// ---- loading: one scan at a time, newest first
const ready = Promise.all([fetch('ambient-goes.json').then(r => r.json()), pixels('ambient-goes.png'), document.fonts.ready]).then(([j, p]) => {
  geo = j; [X0, Y0] = place(...MID).map(a => Math.round(a - W / 2)); painted = new Uint8Array(2400 * 2400); for (let i = 0; i < painted.length; i++) painted[i] = p[i * 4 + 1] > 127 ? 1 : 0
  noise = new Float32Array(4096); for (let i = 0; i < 4096; i++) noise[i] = (p[((i >> 6) * 2400 + (i & 63)) * 4 + 2] + .5) / 256
  tempOf = scale(j.temp); outlines()
})
async function loadScans(list) {
  order = list; for (const u of frames.keys()) if (!list.some(f => f.url === u)) frames.delete(u)
  if (busy) return
  busy = true; await ready
  for (const f of [...list].reverse()) {
    const had = frames.get(f.url); if (had && (had.temp || had.tries > 5)) continue   // the infrared can land after the color; ask again
    try { const s = await read(f); s.tries = (had?.tries || 0) + 1; frames.set(f.url, s); if (f.url === order.at(-1).url) { dots(s, bendFor(s)); drift = []; at = order.length - 1; draw(at) } } catch (e) { console.log('scan', f.url, String(e)) }
    await new Promise(r => setTimeout(r, 30))
  }
  const now = order.at(-1), was = [...order].reverse().find(f => now.at - f.at >= 1500), a = frames.get(now.url), b = was && frames.get(was.url)
  if (a?.temp && b?.temp && a.drift !== was.url) { a.drift = was.url; drift = movement(a.temp, b.temp, (now.at - was.at) / 3600); for (const v of drift) Object.assign(v, mph(v)); if (at >= order.length) draw(order.length - 1) }
  busy = false
}
function play() {
  if (!d || d.game || !order.length) { setTimeout(play, 2000); return }
  if (at >= order.length) at = 0
  draw(at); const last = at === order.length - 1; at++; setTimeout(play, last ? 30000 : 260)
}
return { loadScans, play, ready, towns: () => PLACES, xy: (lat, lon) => geo ? xy(lat, lon).map(a => a / VH) : [NaN, NaN], state: () => ({ done: !!order.length && !busy, scans: frames.size, infrared: [...frames.values()].filter(s => s.temp).length, arrows: drift.map(a => [Math.round(a.mph), Math.round(a.from), +a.lat.toFixed(1), +a.lon.toFixed(1)]) }) }
})()
