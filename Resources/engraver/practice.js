'use strict';
/* 曲谱显示。每行谱表单独一张 SVG，按需排版；光标、着色都用曲谱数据里的音符编号定位。 */
const pm = (() => {
  const host = document.getElementById('score');
  const cursorEl = document.getElementById('cursor');
  const app = window.PianoHost || { ready() {}, loaded() {}, tapMeasure() {}, error() {}, log() {} };
  let tk = null, booted = false, pending = null;
  let xml = '', steps = [], scale = 45, systems = [];
  let suggested = new Set(), names = {};
  let noteSys = new Map(), measureSys = [], loop = null, picks = null, weak = [], dimmed = null;
  let cur = -1, follow = true, userScrollAt = 0, anim = null, marks = new Map(), now = [];
  let token = 0;

  const boot = () => {
    if (booted) return;
    booted = true;
    tk = new verovio.toolkit();
    app.ready();
    if (pending) { const p = pending; pending = null; load(p.scale); }
  };
  if (verovio.module.calledRun) boot(); else verovio.module.onRuntimeInitialized = boot;

  async function load(newScale) {
    if (newScale) scale = newScale;
    if (!booted) { pending = { scale }; return; }
    const mine = ++token;
    try {
      const [x, s] = await Promise.all([
        fetch('/score/current.xml?' + mine).then(r => r.text()),
        fetch('/score/steps.json?' + mine).then(r => r.json()),
      ]);
      if (mine !== token) return;
      xml = x; steps = s.steps; suggested = new Set(s.suggested); names = s.names || {}; cur = -1; marks.clear(); now = []; loop = null; picks = null; weak = []; dimmed = null;
      layout();
    } catch (e) { app.error(String(e)); }
  }

  let lastW = 0;
  function layout() {
    const t0 = performance.now();
    const width = document.documentElement.clientWidth;
    // 视图刚创建时可能还没有尺寸，等 resize 事件带来真实宽度再排
    lastW = width;
    if (!width) return;
    tk.setOptions({
      pageWidth: Math.max(600, Math.round(width * 100 / scale)), pageHeight: 100, scale,
      adjustPageHeight: true, breaks: 'auto', header: 'none', footer: 'none',
      pageMarginTop: 45, pageMarginBottom: 45, pageMarginLeft: 40, pageMarginRight: 40,
      spacingStaff: Object.keys(names).length ? 13 : 9, svgViewBox: true, smuflTextFont: 'none', lyricSize: 4.2,
      svgAdditionalAttribute: ['fing@startid'],
    });
    if (!tk.loadData(xml)) { app.error('曲谱排版失败'); return; }
    host.textContent = ''; systems = []; noteSys = new Map(); measureSys = [];
    cursorEl.hidden = true;
    const n = tk.getPageCount();
    for (let i = 0; i < n; i++) {
      const el = document.createElement('div');
      el.className = 'sys';
      host.appendChild(el);
      systems.push({ el, done: false });
    }
    // 首屏立即排，其余分批排，避免打开长曲谱时卡住
    let i = 0;
    const mine = token;
    const chunk = () => {
      if (mine !== token) return;
      const end = performance.now() + (i === 0 ? 60 : 12);
      do { if (i < n) render(i++); } while (i < n && (i < 3 || performance.now() < end));
      if (i < n) { setTimeout(chunk, 0); return; }
      paintBands();
      if (cur >= 0) place(cur, 0);
      // 等内容真正画出来再通知，否则加载动画撤得太早，会露出空白
      requestAnimationFrame(() => requestAnimationFrame(() => {
        if (mine === token) app.loaded(n, Math.round(performance.now() - t0));
      }));
    };
    chunk();
  }

  function render(i) {
    const s = systems[i];
    if (!s || s.done) return;
    s.el.innerHTML = tk.renderToSVG(i + 1);
    s.done = true;
    s.el.querySelectorAll('g.note').forEach(g => noteSys.set(g.id, i));
    s.el.querySelectorAll('g.measure').forEach(g => measureSys.push({ sys: i, g }));
    s.el.querySelectorAll('g.fing').forEach(g => { if (suggested.has((g.dataset.startid || '').replace('#', ''))) g.classList.add('sug'); });
    if (Object.keys(names).length) label(s.el);
    marks.forEach((cls, id) => { const g = document.getElementById(id); if (g && noteSys.get(id) === i) g.classList.add(cls); });
    if (dimmed !== null) dimStaff(s.el);
  }

  /** 在符头右侧下方标出音名。用 SVG 文字，缩放时跟着走。 */
  function label(root) {
    root.querySelectorAll('g.note').forEach(g => {
      const name = names[g.id], head = g.querySelector('.notehead');
      if (!name || !head) return;
      const b = head.getBBox();
      const t = document.createElementNS('http://www.w3.org/2000/svg', 'text');
      const size = b.height * 1.5;
      t.setAttribute('x', b.x + b.width / 2); t.setAttribute('y', b.y + b.height + size * 0.95);
      t.setAttribute('font-size', size); t.setAttribute('text-anchor', 'middle'); t.setAttribute('class', 'name');
      t.textContent = name;
      g.appendChild(t);
    });
  }

  const rel = (el, base) => {
    const a = el.getBoundingClientRect(), b = base.getBoundingClientRect();
    return { x: a.left - b.left, y: a.top - b.top, w: a.width, h: a.height };
  };

  /** 某一步在页面上的位置；同一步可能有多个音，取最左边的符头。 */
  function locate(step) {
    const ids = steps[step];
    if (!ids) return null;
    let best = null;
    for (const id of ids) {
      const g = document.getElementById(id);
      if (!g) continue;
      const head = g.querySelector('.notehead') || g;
      const r = rel(head, host);
      if (!best || r.x < best.x) best = { x: r.x, w: r.w, sys: noteSys.get(id) };
    }
    if (!best) return null;
    if (systems[best.sys].top === undefined) {
      const staves = systems[best.sys].el.querySelectorAll('g.measure g.staff');
      let top = Infinity, bottom = -Infinity, right = 0;
      staves.forEach(st => {
        const r = rel(st, host), lines = rel(st.querySelector(':scope > path') || st, host);
        top = Math.min(top, r.y); bottom = Math.max(bottom, r.y + r.h); right = Math.max(right, lines.x + lines.w);
      });
      systems[best.sys].top = top - 10; systems[best.sys].bottom = bottom + 10;
      systems[best.sys].right = right;
    }
    return best;
  }

  /** 光标移到第 step 步；ms > 0 时在这段时间里匀速滑向下一步。 */
  function place(step, ms) {
    const a = locate(step);
    if (!a) return;
    cur = step;
    const s = systems[a.sys];
    const w = cursorEl.offsetWidth || 26;
    const x0 = a.x + a.w / 2 - w / 2;
    cursorEl.hidden = false;
    cursorEl.style.top = (s.top + host.offsetTop) + 'px';
    cursorEl.style.height = (s.bottom - s.top) + 'px';
    if (anim) { anim.cancel(); anim = null; }
    cursorEl.style.transform = `translateX(${x0}px)`;
    if (ms > 0) {
      const b = locate(step + 1);
      let x1 = b && b.sys === a.sys && b.x >= a.x ? b.x + b.w / 2 - w / 2 : s.right - w;
      anim = cursorEl.animate([{ transform: `translateX(${x0}px)` }, { transform: `translateX(${x1}px)` }], { duration: ms, easing: 'linear', fill: 'forwards' });
    }
    if (follow && performance.now() - userScrollAt > 2500) scrollTo(a.sys);
  }

  let scrolled = -1;
  function scrollTo(i, force) {
    if (i === scrolled && !force) return;
    scrolled = i;
    const el = systems[i].el;
    const view = window.innerHeight, top = el.offsetTop, h = el.offsetHeight;
    // 当前行靠上放，始终能看到下一行；窗口很矮时居中
    const y = h * 1.6 > view ? top - Math.max(0, (view - h) / 2) : top - 8;
    window.scrollTo({ top: Math.max(0, y), behavior: force === 'jump' ? 'auto' : 'smooth' });
  }

  function mark(ids, cls) {
    for (const id of ids) {
      const g = document.getElementById(id);
      if (cls === 'ok' || cls === 'bad') { marks.set(id, cls); if (g) { g.classList.remove('ok', 'bad'); } }
      if (g) g.classList.add(cls);
    }
  }
  /** 当前等待按下的音。 */
  function expect(right, left) {
    now.forEach(([id, c]) => document.getElementById(id)?.classList.remove(c));
    now = [...right.map(i => [i, 'now-r']), ...left.map(i => [i, 'now-l'])];
    now.forEach(([id, c]) => document.getElementById(id)?.classList.add(c));
  }
  function clearMarks(ids) {
    const list = ids || [...marks.keys()];
    for (const id of list) { marks.delete(id); document.getElementById(id)?.classList.remove('ok', 'bad'); }
  }

  function bandsFor(from, to, cls) {
    let open = null;
    const flush = () => {
      if (!open) return;
      const d = document.createElement('div');
      d.className = 'band ' + cls;
      Object.assign(d.style, { left: open.x + 'px', top: open.y + 'px', width: (open.r - open.x) + 'px', height: (open.b - open.y) + 'px' });
      systems[open.sys].el.appendChild(d);
      open = null;
    };
    for (let i = from; i <= to && i < measureSys.length; i++) {
      const { sys, g } = measureSys[i];
      let x = Infinity, r = -Infinity, y = Infinity, b = -Infinity;
      g.querySelectorAll('g.staff').forEach(st => {
        const lines = st.querySelector(':scope > path') || st;
        const q = rel(lines, systems[sys].el), v = rel(st, systems[sys].el);
        x = Math.min(x, q.x); r = Math.max(r, q.x + q.w); y = Math.min(y, v.y); b = Math.max(b, v.y + v.h);
      });
      if (open && open.sys === sys) { open.r = r; open.y = Math.min(open.y, y - 6); open.b = Math.max(open.b, b + 6); }
      else { flush(); open = { sys, x, r, y: y - 6, b: b + 6 }; }
    }
    flush();
  }
  function paintBands() {
    document.querySelectorAll('.band').forEach(e => e.remove());
    weak.forEach(m => bandsFor(m, m, 'weak'));
    if (loop) bandsFor(loop[0], loop[1], 'loop');
    if (picks !== null) bandsFor(picks, picks, 'pick');
  }

  function dimStaff(root) {
    root.querySelectorAll('g.measure').forEach(m => {
      m.querySelectorAll(':scope > g.staff').forEach((st, i) => st.classList.toggle('dim', i === dimmed));
    });
  }

  host.addEventListener('click', e => {
    const at = document.elementsFromPoint(e.clientX, e.clientY).map(x => x.closest?.('g.measure')).find(Boolean);
    let i = at ? measureSys.findIndex(m => m.g === at) : -1;
    if (i < 0) {
      // 点在五线之间的空白处：按横向位置找同一行的小节
      const sys = systems.findIndex(s => { const r = s.el.getBoundingClientRect(); return e.clientY >= r.top && e.clientY < r.bottom; });
      i = measureSys.findIndex(m => { if (m.sys !== sys) return false; const r = m.g.getBoundingClientRect(); return e.clientX >= r.left && e.clientX < r.right; });
    }
    if (i >= 0) app.tapMeasure(i);
  });
  const touched = () => { userScrollAt = performance.now(); scrolled = -1; };
  window.addEventListener('touchmove', touched, { passive: true });
  window.addEventListener('wheel', touched, { passive: true });

  let resizeTimer = 0;
  window.addEventListener('resize', () => {
    const w = document.documentElement.clientWidth;
    if (!w || w === lastW || !xml) return;
    lastW = w;
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(() => { token++; layout(); }, 120);
  });
  window.addEventListener('error', e => app.error(String(e.message)));

  return {
    load, place, mark, expect, clearMarks,
    zoom(v) { if (v !== scale && xml) { scale = v; token++; layout(); } },
    setLoop(a, b) { loop = a === null ? null : [a, b]; paintBands(); },
    setPick(i) { picks = i; paintBands(); },
    setWeak(list) { weak = list; paintBands(); },
    setDim(i) { dimmed = i; systems.forEach(s => s.done && dimStaff(s.el)); },
    hideCursor() { cursorEl.hidden = true; if (anim) { anim.cancel(); anim = null; } },
    freeze() { if (anim) anim.pause(); },
    toMeasure(i) { const m = measureSys[i]; if (m) { userScrollAt = 0; scrollTo(m.sys, true); } },
    clear() { token++; xml = ''; host.textContent = ''; systems = []; cursorEl.hidden = true; },
  };
})();
