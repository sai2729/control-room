// Added by the app to noVNC's page: trackpad gestures, zoom, and keys sent by the app's own keyboard.
// The app fills in the address of ui.js and whether the other computer is a Mac (see WebSession).
import UI from "__UI__";

const MAC = __MAC__;
const cfg = { mode: "trackpad", pointer: 1, scroll: 1 };
const post = m => { try { webkit.messageHandlers.remote.postMessage(m); } catch (e) { /* not in the app */ } };
const clamp = (v, a, b) => Math.min(b, Math.max(a, v));

const css = document.createElement("style");
css.textContent = "#noVNC_control_bar_anchor{display:none!important} html,body,#noVNC_container{touch-action:none}"
  + "#cr_cursor{position:fixed;left:0;top:0;pointer-events:none;z-index:65536;display:none;transform-origin:0 0}"
  + "#cr_cursor.down{filter:drop-shadow(0 0 5px #0a84ff) drop-shadow(0 0 5px #0a84ff)}";
document.head.append(css);
const cur = document.createElement("canvas");
cur.id = "cr_cursor";
document.body.append(cur);

let rfb = null, live = false;
let fx = 0, fy = 0, buttons = 0, dirty = false;      // the pointer, in the remote screen's own pixels
let zoom = 1, tx = 0, ty = 0;                        // our zoom, on top of noVNC's fit to window
let shownX = 0, shownY = 0;                          // the offset now on screen, while tx and ty are being changed
const held = new Set();                              // modifiers that are down
let shape = null, hot = [0, 0], shapeScale = 1, touchUsed = false;

// ---------------------------------------------------------------- connection
function check() {
  let r;
  try { r = UI.rfb; } catch (e) { return; }          // WebKit can run this before ui.js has finished loading
  const on = !!r && r._rfbConnectionState === "connected";
  if (r && r !== rfb) adopt(r);
  if (on === live) return;
  live = on;
  if (on) {
    fx = r._canvas.width / 2; fy = r._canvas.height / 2;
    buttons = 0; zoom = 1; tx = ty = 0; held.clear();
    layout();
  } else { cur.style.display = "none"; stopGlide(); endGesture(); }
  post({ connected: on });
}
function adopt(r) {
  rfb = r; shape = null; shownX = shownY = 0;
  r._screen.style.overflow = "hidden";
  new ResizeObserver(() => { if (rfb === r) layout(); }).observe(r._screen);
  new ResizeObserver(() => { if (rfb === r) layout(); }).observe(r._canvas);
  if (MAC) {
    // noVNC sends Option from a real keyboard under names that macOS ignores
    const send = r.sendKey.bind(r);
    r.sendKey = (sym, code, down) => send(sym === 0xff7e ? 0xffe7 : sym === 0xfe03 ? 0xffe8 : sym, code, down);
  }
}
setInterval(check, 250);

// ---------------------------------------------------------------- zoom and cursor
function box() {
  const s = rfb._screen.getBoundingClientRect(), c = rfb._canvas, r = c.getBoundingClientRect();
  return { s, w: c.offsetWidth * zoom, h: c.offsetHeight * zoom, baseX: r.left - shownX - s.left, baseY: r.top - shownY - s.top,
           unit: c.offsetWidth * zoom / (c.width || 1) };
}
/** Keep the pointer in view while zoomed, and never show space beyond the remote screen's edge. */
function layout(follow = true) {
  if (!live) return;
  const c = rfb._canvas, b = box();
  if (!b.unit) return;
  fx = clamp(fx, 0, c.width - 1); fy = clamp(fy, 0, c.height - 1);
  const place = (base, t, size, view, at) => {
    if (size <= view + 0.5) return (view - size) / 2 - base;
    let left = base + t;
    if (follow) {
      const m = Math.min(90, view * 0.2), p = left + at;
      if (p < m) left += m - p; else if (p > view - m) left -= p - (view - m);
    }
    return clamp(left, view - size, 0) - base;
  };
  if (zoom === 1) tx = ty = 0;
  else {
    tx = place(b.baseX, tx, b.w, b.s.width, fx * b.unit);
    ty = place(b.baseY, ty, b.h, b.s.height, fy * b.unit);
  }
  shownX = tx; shownY = ty;
  c.style.transformOrigin = "0 0";
  c.style.transform = zoom === 1 ? "" : `translate(${tx}px,${ty}px) scale(${zoom})`;
  drawCursor();
}
function setZoom(z, cx, cy) {
  if (!live) return;
  const b = box(), old = zoom;
  zoom = clamp(z, 1, 6);
  if (zoom < 1.03) zoom = 1;
  if (cx !== undefined) {                            // keep what is between the fingers in place
    const ox = cx - b.s.left - b.baseX, oy = cy - b.s.top - b.baseY;
    tx = ox - (ox - tx) * zoom / old; ty = oy - (oy - ty) * zoom / old;
  }
  layout(cx === undefined);
  if (cx !== undefined && cfg.mode === "trackpad" && zoom !== 1) {      // bring the pointer to what was zoomed
    const s = rfb._screen.getBoundingClientRect(), r = rfb._canvas.getBoundingClientRect(), u = r.width / rfb._canvas.width;
    const into = (v, lo, hi, a, b) => { const m = Math.min(90, (b - a) * 0.2) + 1;
      return clamp(v, lo >= a - 1 ? 0 : (a + m - lo) / u, hi <= b + 1 ? (hi - lo) / u - 1 : (b - m - lo) / u); };
    fx = into(fx, r.left, r.right, s.left, s.right); fy = into(fy, r.top, r.bottom, s.top, s.bottom);
    drawCursor(); sendMove();
  }
  if ((old === 1) !== (zoom === 1)) post({ zoomed: zoom !== 1 });
}
function drawCursor() {
  if (!live || !touchUsed) { cur.style.display = "none"; return; }
  const img = rfb._cursorImage;
  if (img !== shape) {
    shape = img;
    const px = img && img.rgbaPixels, w = img && img.w, h = img && img.h;
    let seen = false;
    if (px && w && h) for (let i = 3; i < px.length && !seen; i += 4) seen = px[i] > 0;
    const g = cur.getContext("2d");
    if (seen) {
      cur.width = w; cur.height = h; hot = [img.hotx, img.hoty];
      g.putImageData(new ImageData(new Uint8ClampedArray(px), w, h), 0, 0);
      shapeScale = 0;                                // same size as on the remote screen
    } else {                                         // no picture from the server: a small ring marks the spot
      cur.width = cur.height = 36; hot = [18, 18]; shapeScale = 1 / 3;
      g.beginPath(); g.arc(18, 18, 12, 0, 7); g.fillStyle = "rgba(255,255,255,.55)"; g.fill();
      g.lineWidth = 4; g.strokeStyle = "rgba(0,0,0,.8)"; g.stroke();
    }
  }
  const r = rfb._canvas.getBoundingClientRect(), u = r.width / rfb._canvas.width;
  const k = shapeScale || clamp(u, 16 / cur.height, 48 / cur.height);
  cur.style.display = "block";
  cur.style.transform = `translate(${r.left + fx * u - hot[0] * k}px,${r.top + fy * u - hot[1] * k}px) scale(${k})`;
  cur.classList.toggle("down", buttons === 1);
}

// ---------------------------------------------------------------- pointer
function put(mask, times = 1) {
  if (!live) return;
  const q = rfb._sock, x = Math.round(fx), y = Math.round(fy);
  for (let i = 0; i < times; i++) { q.sQpush8(5); q.sQpush8(mask); q.sQpush16(x); q.sQpush16(y); }
  q.flush();
}
function moved() {
  layout(cfg.mode === "trackpad");                   // under a finger, a moving picture would run away from it
  sendMove();
}
function sendMove() {
  if (dirty) return;
  dirty = true;
  requestAnimationFrame(() => { if (dirty) { dirty = false; put(buttons); } });
}
function press(mask) { dirty = false; put(buttons); buttons = mask; put(mask); drawCursor(); }
function release() { if (!buttons) return; dirty = false; put(buttons); buttons = 0; put(0); drawCursor(); if (held.size) post({ clicked: true }); }
function click(mask) { press(mask); release(); }
function moveTo(cx, cy) {
  const r = rfb._canvas.getBoundingClientRect(), u = r.width / rfb._canvas.width;
  if (!u) return;
  fx = clamp((cx - r.left) / u, 0, rfb._canvas.width - 1); fy = clamp((cy - r.top) / u, 0, rfb._canvas.height - 1);
}

// macOS scrolls one point for each step it gets; Linux scrolls about three lines
const STEP = MAC ? 0.6 : 32;
let ax = 0, ay = 0;
function scroll(dx, dy) {
  ax += dx * cfg.scroll; ay += dy * cfg.scroll;
  const nx = Math.trunc(ax / STEP), ny = Math.trunc(ay / STEP);
  ax -= nx * STEP; ay -= ny * STEP;
  for (const [n, plus, minus] of [[ny, 8, 16], [nx, 32, 64]]) {
    const mask = n > 0 ? plus : minus, count = Math.min(MAC ? 300 : 12, Math.abs(n));
    if (MAC) { if (count) { put(mask, count); put(0); } }
    else for (let i = 0; i < count; i++) { put(mask); put(0); }        // Linux counts presses, not messages
  }
}
let glide = 0;
function stopGlide() { cancelAnimationFrame(glide); glide = 0; }
function startGlide(vx, vy) {
  let last = performance.now();
  const step = now => {
    const dt = Math.min(50, now - last); last = now;
    const f = Math.pow(0.95, dt / 16.7); vx *= f; vy *= f;
    if (!live || Math.hypot(vx, vy) < 0.04) { glide = 0; return; }
    scroll(vx * dt, vy * dt);
    glide = requestAnimationFrame(step);
  };
  glide = requestAnimationFrame(step);
}

// ---------------------------------------------------------------- gestures
let g = null, lastTap = null;
function ref(e) {
  const t = [...e.touches], n = t.length || 1;
  const x = t.reduce((s, p) => s + p.clientX, 0) / n, y = t.reduce((s, p) => s + p.clientY, 0) / n;
  return { n: t.length, x, y, spread: t.length > 1 ? Math.hypot(t[0].clientX - t[1].clientX, t[0].clientY - t[1].clientY) : 0, t: e.timeStamp };
}
function endGesture() { if (g) clearTimeout(g.hold); g = null; release(); }

function start(e) {
  if (!g && !(live && rfb._screen.contains(e.target))) return;
  take(e);
  const p = ref(e);
  if (!g) {
    stopGlide(); ax = ay = 0;
    touchUsed = true;
    try { rfb._cursor._hideCursor(); } catch (x) { /* only its own pointer picture */ }
    rfb.focus({ preventScroll: true });
    g = { t0: e.timeStamp, max: 0, kind: null, vx: 0, vy: 0 };
    drawCursor();
    g.hold = setTimeout(() => {                      // press and hold: drag, or right click in touch mode
      if (!g || g.kind || g.max !== 1) return;
      if (cfg.mode === "trackpad") { g.kind = "drag"; press(1); }
      else { g.kind = "done"; moveTo(g.first.x, g.first.y); layout(false); click(4); }
    }, 450);
  }
  g.max = Math.max(g.max, p.n);
  if (g.kind === "move" && p.n > 1) g.kind = null;   // another finger landed: decide again
  g.first = g.last = p;
}
function move(e) {
  if (!g) return;
  take(e);
  const p = ref(e), l = g.last, dx = p.x - l.x, dy = p.y - l.y, dt = Math.max(1, p.t - l.t);
  if (p.n !== l.n) { g.first = g.last = p; return; }
  const X = p.x - g.first.x, Y = p.y - g.first.y, far = Math.hypot(X, Y);
  if (!g.kind) {
    if (p.n === 1 && g.max === 1) {
      if (far < 6) return;
      if (cfg.mode === "trackpad") g.kind = "move";
      else { moveTo(g.first.x, g.first.y); g.kind = "drag"; press(1); }
    } else if (p.n === 2) {
      const grow = Math.abs(p.spread - g.first.spread);
      if (grow > 24 && grow > far) { g.kind = "pinch"; g.z0 = zoom; g.s0 = p.spread; }
      else if (far > 8) { g.kind = "scroll"; g.lock = Math.abs(X) > 2 * Math.abs(Y) ? "x" : Math.abs(Y) > 1.2 * Math.abs(X) ? "y" : "";
        if (cfg.mode === "touch") { moveTo(g.first.x, g.first.y); layout(false); put(0); } }
      else return;
    } else if (p.n >= 3) {
      if (far < 45) return;
      g.kind = "done";
      swipe(Math.abs(X) > Math.abs(Y) ? (X < 0 ? "left" : "right") : (Y < 0 ? "up" : "down"));
    } else return;
  }
  g.last = p;
  if (g.kind === "move" || g.kind === "drag") {
    if (cfg.mode === "trackpad") {
      const gain = cfg.pointer * (1 + Math.min(2.2, Math.hypot(dx, dy) / dt)) / box().unit;
      fx += dx * gain; fy += dy * gain;
    } else moveTo(p.x, p.y);
    moved();
  } else if (g.kind === "scroll" && p.n === 2) {
    const sx = g.lock === "y" ? 0 : dx, sy = g.lock === "x" ? 0 : dy;
    g.vx = 0.6 * g.vx + 0.4 * sx / dt; g.vy = 0.6 * g.vy + 0.4 * sy / dt; g.vt = p.t;
    scroll(sx, sy);
  } else if (g.kind === "pinch" && p.n === 2) {
    tx += dx; ty += dy;
    setZoom(g.z0 * p.spread / g.s0, p.x, p.y);
  }
}
function end(e) {
  if (!g) return;
  take(e);
  if (e.touches.length) { g.first = g.last = ref(e); return; }
  const d = g, quick = e.timeStamp - d.t0 < 400;
  clearTimeout(d.hold); g = null;
  if (e.type === "touchcancel") return release();
  if (d.kind === "drag") return release();
  if (d.kind === "scroll" && e.timeStamp - d.vt < 60 && Math.hypot(d.vx, d.vy) > 0.25) return startGlide(d.vx, d.vy);
  if (d.kind || !quick || d.max > 2) return;
  if (cfg.mode === "touch") {
    // the second tap of a double click counts as the same spot
    const p = lastTap && e.timeStamp - lastTap.t < 450 && Math.hypot(d.last.x - lastTap.x, d.last.y - lastTap.y) < 40 ? lastTap : d.last;
    lastTap = { x: p.x, y: p.y, t: e.timeStamp };
    moveTo(p.x, p.y); layout(false);
  }
  click(d.max === 2 ? 4 : 1);
}
function take(e) { if (e.cancelable) e.preventDefault(); e.stopImmediatePropagation(); }
for (const [n, f] of [["touchstart", start], ["touchmove", move], ["touchend", end], ["touchcancel", end]])
  addEventListener(n, f, { capture: true, passive: false });
// when the page is busy, WebKit can turn a tap into mouse events at the finger: those would move the pointer there
let finger = false;
for (const n of ["pointerdown", "pointermove"]) addEventListener(n, e => { finger = e.pointerType === "touch"; }, true);
for (const n of ["mousemove", "mousedown", "mouseup"])
  addEventListener(n, e => { if (finger && live && rfb._screen.contains(e.target)) take(e); }, { capture: true, passive: false });
// a real mouse or trackpad goes straight to noVNC, which draws its own pointer
addEventListener("mousemove", e => {
  if (!live || g) return;
  touchUsed = false; moveTo(e.clientX, e.clientY); drawCursor();
}, true);

// noVNC sends one step for every 50 points, which a Mac hardly notices
addEventListener("wheel", e => {
  if (!live || e.buttons || !rfb._screen.contains(e.target)) return;
  take(e); stopGlide();
  touchUsed = false; moveTo(e.clientX, e.clientY);
  const k = e.deltaMode ? 19 : 1;
  scroll(-e.deltaX * k, -e.deltaY * k);
}, { capture: true, passive: false });

function swipe(way) {
  if (!MAC) return;                                  // Mission Control, app windows, next and previous space
  const k = { left: 0xff53, right: 0xff51, up: 0xff52, down: 0xff54 }[way];
  key(0xffe3, true); key(k, true); key(k, false); key(0xffe3, false);
}

// ---------------------------------------------------------------- keys
function key(sym, down) {
  if (!live) return;
  if (sym >= 0xffe1 && sym <= 0xffee) down ? held.add(sym) : held.delete(sym);
  rfb.sendKey(sym, null, down);
}
const SHIFTED = /[A-Z~!@#$%^&*()_+{}|:"<>?]/;
let typing = Promise.resolve();
function type(text) {
  typing = typing.then(async () => {
    for (const ch of text.replace(/\r\n?/g, "\n")) {
      if (!live) return;
      const c = ch.codePointAt(0), sym = c === 10 ? 0xff0d : c === 9 ? 0xff09 : c < 0x100 ? c : 0x01000000 + c;
      const up = SHIFTED.test(ch);
      if (up) key(0xffe1, true);
      key(sym, true); key(sym, false);
      if (up) key(0xffe1, false);
      await new Promise(r => setTimeout(r, 8));
    }
  });
}

window.__cr = {
  key, type,
  set(mode, pointer, scrollSpeed) { cfg.mode = mode; cfg.pointer = pointer; cfg.scroll = scrollSpeed; },
  toggleZoom() { setZoom(zoom === 1 ? 2 : 1); },
  hello() { post({ connected: live, zoomed: zoom !== 1 }); },
};
check();
