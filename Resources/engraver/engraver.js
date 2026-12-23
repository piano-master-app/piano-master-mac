'use strict';
/* 桌面端的曲谱显示：每行谱表一张 SVG。点音符、点小节通知桌面端；选中、可疑、正在播放用着色表示。 */
const pm = (() => {
  const host = document.getElementById('score');
  const send = m => window.webkit?.messageHandlers.pm.postMessage(m);
  let tk = null, queued = null, xml = '', scale = 42, width = 0, bars = [];
  let selected = null, doubts = [], wrong = [], playing = [], current = -1;

  const boot = () => { if (tk) return; tk = new verovio.toolkit(); send({ type: 'ready' }); if (queued) { const q = queued; queued = null; load(q); } };
  if (verovio.module.calledRun) boot(); else verovio.module.onRuntimeInitialized = boot;

  function load(text) {
    if (!tk) { queued = text; return; }
    xml = text; layout();
  }

  function layout() {
    width = document.documentElement.clientWidth;
    if (!xml || !width) return;
    const y = window.scrollY;
    tk.setOptions({
      pageWidth: Math.max(700, Math.round(width * 100 / scale)), pageHeight: 100, scale, adjustPageHeight: true, breaks: 'auto',
      header: 'none', footer: 'none', pageMarginTop: 45, pageMarginBottom: 45, pageMarginLeft: 40, pageMarginRight: 40,
      spacingStaff: 9, svgViewBox: true, smuflTextFont: 'none',
    });
    if (!tk.loadData(xml)) { host.textContent = ''; bars = []; send({ type: 'error', text: '曲谱排版失败' }); return; }
    const parts = [];
    for (let i = 1; i <= tk.getPageCount(); i++) parts.push('<div class="sys">' + tk.renderToSVG(i) + '</div>');
    host.innerHTML = parts.join('');
    bars = [...host.querySelectorAll('g.measure')];
    paint();
    window.scrollTo(0, y);
  }

  const cls = (ids, name) => {
    host.querySelectorAll('.' + name).forEach(e => e.classList.remove(name));
    ids.forEach(id => document.getElementById(id)?.classList.add(name));
  };
  function band(i, name) {
    const g = bars[i]; if (!g) return;
    const sys = g.closest('.sys'), base = sys.getBoundingClientRect();
    let l = Infinity, r = -Infinity, t = Infinity, b = -Infinity;
    g.querySelectorAll('g.staff').forEach(s => {
      const lines = (s.querySelector(':scope > path') || s).getBoundingClientRect(), all = s.getBoundingClientRect();
      l = Math.min(l, lines.left); r = Math.max(r, lines.right); t = Math.min(t, all.top); b = Math.max(b, all.bottom);
    });
    const d = document.createElement('div');
    d.className = 'band ' + name;
    Object.assign(d.style, { left: l - base.left + 'px', top: t - base.top - 6 + 'px', width: r - l + 'px', height: b - t + 12 + 'px' });
    sys.appendChild(d);
  }
  function paint() {
    host.querySelectorAll('.band').forEach(e => e.remove());
    wrong.forEach(i => band(i, 'wrong'));
    if (current >= 0) band(current, 'now');
    cls(doubts, 'doubt'); cls(playing, 'playing'); cls(selected ? [selected] : [], 'sel');
  }
  function reveal(e) {
    const r = e?.closest('.sys')?.getBoundingClientRect();
    if (r && (r.top < 0 || r.bottom > window.innerHeight)) window.scrollTo({ top: Math.max(0, window.scrollY + r.top - 40), behavior: 'smooth' });
  }

  host.addEventListener('mousedown', e => {
    // 符头很小，点在附近也算：取 14 像素内最近的
    let best = null, near = 14;
    host.querySelectorAll('g.note, g.rest').forEach(g => {
      const h = (g.querySelector('.notehead') || g).getBoundingClientRect();
      const d = Math.hypot(Math.max(h.left - e.clientX, 0, e.clientX - h.right), Math.max(h.top - e.clientY, 0, e.clientY - h.bottom));
      if (d < near) { near = d; best = g; }
    });
    if (best) { send({ type: 'note', id: best.id }); return; }
    const i = bars.findIndex(g => { const r = g.getBoundingClientRect(); return e.clientX >= r.left && e.clientX < r.right && e.clientY >= r.top && e.clientY < r.bottom; });
    send({ type: 'measure', index: i });
  });

  let timer = 0;
  window.addEventListener('resize', () => { if (document.documentElement.clientWidth !== width) { clearTimeout(timer); timer = setTimeout(layout, 100); } });

  return {
    load,
    state(s) { selected = s.selected; doubts = s.doubts; wrong = s.wrong; current = s.measure; paint(); if (s.reveal) reveal(document.getElementById(selected) || bars[current]); },
    play(ids) { playing = ids; cls(ids, 'playing'); if (ids.length) reveal(document.getElementById(ids[0])); },
    zoom(v) { scale = v; layout(); },
  };
})();
