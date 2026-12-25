/* AI 포스트잇 단독 보드 — 기존 포스트잇 작동 방식 그대로 (DOM API만 사용, innerHTML 없음) */
(function () {
  'use strict';
  const $ = (id) => document.getElementById(id);
  let NOTES = [];
  let SIG = '';
  let FILTER = 'all';
  let EDITING = null;
  let ADD_GRADE = 'A';

  function prio(n) { return n.priority === 'B' ? 'B' : 'A'; }
  function fmtTime(iso) {
    if (!iso) return '';
    const d = new Date(iso);
    if (isNaN(d.getTime())) return String(iso).slice(5, 16).replace('-', '/');
    const p = (x) => String(x).padStart(2, '0');
    return p(d.getMonth() + 1) + '/' + p(d.getDate()) + ' ' + p(d.getHours()) + ':' + p(d.getMinutes());
  }

  /* ==형광펜== / __밑줄__ 표시를 안전하게 DOM으로 그린다 */
  function appendInline(parent, text) {
    const re = /(==([^=\n]+?)==|__([^_\n]+?)__)/g;
    let last = 0, m;
    while ((m = re.exec(text)) !== null) {
      if (m.index > last) parent.appendChild(document.createTextNode(text.slice(last, m.index)));
      const el = document.createElement(m[2] != null ? 'mark' : 'span');
      el.className = m[2] != null ? 'hl' : 'ul';
      el.textContent = m[2] != null ? m[2] : m[3];
      parent.appendChild(el);
      last = m.index + m[0].length;
    }
    if (last < text.length) parent.appendChild(document.createTextNode(text.slice(last)));
  }
  function renderMemo(container, text) {
    container.replaceChildren();
    const lines = String(text || '').split(/\r?\n/).map((x) => x.trim()).filter(Boolean);
    if (!lines.length) return;
    const t = document.createElement('div'); t.className = 'ptitle';
    appendInline(t, lines[0]);
    container.appendChild(t);
    if (lines.length > 1) {
      const s = document.createElement('div'); s.className = 'psub';
      lines.slice(1).forEach((ln, i) => { if (i) s.appendChild(document.createElement('br')); appendInline(s, ln); });
      container.appendChild(s);
    }
  }
  function wrapSel(ta, mark) {
    const a = ta.selectionStart, b = ta.selectionEnd, v = ta.value;
    const sel = v.slice(a, b) || '강조할 말';
    ta.value = v.slice(0, a) + mark + sel + mark + v.slice(b);
    ta.focus(); ta.selectionStart = a + mark.length; ta.selectionEnd = a + mark.length + sel.length;
  }

  async function api(method, path, body) {
    const opt = { method, cache: 'no-store', headers: {} };
    if (body !== undefined) { opt.headers['Content-Type'] = 'application/json'; opt.body = JSON.stringify(body); }
    const r = await fetch(path, opt);
    if (!r.ok) throw new Error('HTTP ' + r.status);
    return r.json();
  }
  let ACTION_ERR = '';
  function setConn(ok) {
    const el = $('connState');
    el.textContent = ok ? ACTION_ERR : '연결 끊김 · 다시 연결 중';
    el.classList.toggle('bad', !ok || !!ACTION_ERR);
  }
  function actionFailed(msg) { ACTION_ERR = msg; setConn(true); setTimeout(() => { ACTION_ERR = ''; }, 6000); }
  function todayKey() { const d = new Date(); const p = (x) => String(x).padStart(2, '0'); return d.getFullYear() + '-' + p(d.getMonth() + 1) + '-' + p(d.getDate()); }
  function dueState(n) {
    if (!n.dueAt || n.done) return '';
    const day = String(n.dueAt).slice(0, 10);
    const t = todayKey();
    if (day < t) return 'overdue';
    if (day === t) return 'today';
    return '';
  }

  function startEdit(n, card, tx) {
    if (EDITING) return;
    EDITING = n.id;
    tx.style.display = 'none';
    const ft = card.querySelector('.pfoot'); if (ft) ft.style.display = 'none';
    const ta = document.createElement('textarea'); ta.className = 'pedit'; ta.value = n.text || ''; ta.maxLength = 2000;
    const tools = document.createElement('div'); tools.className = 'petools';
    const mk = (label, fn, cls) => { const b = document.createElement('button'); b.type = 'button'; b.className = 'pdone' + (cls ? ' ' + cls : ''); b.textContent = label; b.onmousedown = (e) => e.preventDefault(); b.onclick = fn; return b; };
    let closed = false; let grade = prio(n);
    const gp = document.createElement('span'); gp.className = 'gradePick';
    ['A', 'B'].forEach((g) => { const b = document.createElement('button'); b.type = 'button'; b.dataset.g = g; b.textContent = g + '급'; b.classList.toggle('on', g === grade); b.onmousedown = (e) => e.preventDefault(); b.onclick = () => { grade = g; gp.querySelectorAll('button').forEach((x) => x.classList.toggle('on', x.dataset.g === g)); }; gp.appendChild(b); });
    const dueIn = document.createElement('input'); dueIn.className = 'dueIn'; dueIn.maxLength = 40; dueIn.placeholder = '기한 (예: 오늘 마감)'; dueIn.value = n.due || ''; dueIn.title = '마감·기한';
    const cancel = () => { if (closed) return; closed = true; EDITING = null; SIG = ''; poll(true); };
    const save = async () => {
      if (closed) return;
      const v = ta.value.trim(); const dv = dueIn.value.trim();
      if ((!v || v === (n.text || '').trim()) && grade === prio(n) && dv === (n.due || '')) { cancel(); return; }
      closed = true;
      const body = { priority: grade, due: dv }; if (v) body.text = v;
      try { await api('PATCH', '/api/notes/' + encodeURIComponent(n.id), body); ACTION_ERR = ''; } catch (e) { actionFailed('저장하지 못했어요 · 다시 시도해 주세요'); }
      EDITING = null; SIG = ''; await poll(true);
    };
    tools.appendChild(dueIn); tools.appendChild(gp);
    tools.appendChild(mk('형광펜', () => wrapSel(ta, '==')));
    tools.appendChild(mk('밑줄', () => wrapSel(ta, '__')));
    tools.appendChild(mk('취소', cancel));
    tools.appendChild(mk('저장', save, 'save'));
    card.appendChild(ta); card.appendChild(tools);
    ta.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); save(); }
      else if (e.key === 'Escape') { e.preventDefault(); cancel(); }
    });
    const blurSave = () => { setTimeout(() => { if (!closed && !card.contains(document.activeElement)) save(); }, 120); };
    ta.addEventListener('blur', blurSave); dueIn.addEventListener('blur', blurSave);
    dueIn.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); save(); } else if (e.key === 'Escape') { e.preventDefault(); cancel(); } });
    ta.focus(); ta.setSelectionRange(ta.value.length, ta.value.length);
  }

  async function patch(n, body, btn) {
    if (btn) btn.disabled = true;
    try { await api('PATCH', '/api/notes/' + encodeURIComponent(n.id), body); ACTION_ERR = ''; } catch (e) { actionFailed('바꾸지 못했어요 · 다시 시도해 주세요'); }
    SIG = ''; await poll(true);
  }

  function mkCard(n) {
    const g = prio(n);
    const c = document.createElement('div');
    c.className = 'postit ' + (n.color || 'yellow') + ' grade' + g + (n.done ? ' isDone' : '');
    c.dataset.id = n.id;
    const h = document.createElement('div'); h.className = 'phead';
    const nm = document.createElement('span'); nm.className = 'pname'; nm.textContent = n.source === 'ai' ? 'AI' : '나'; h.appendChild(nm);
    const gb = document.createElement('span'); gb.className = 'gbadge'; gb.textContent = g; gb.title = g === 'A' ? 'A급 · 꼭 해야 할 일' : 'B급 · 기억해 둘 일'; h.appendChild(gb);
    if (n.due) {
      const st = dueState(n);
      const du = document.createElement('span'); du.className = 'duebadge' + (st ? ' ' + st : '');
      du.textContent = (st === 'overdue' ? '지남 · ' : '') + n.due;
      du.title = st === 'overdue' ? '기한이 지났습니다' : (st === 'today' ? '오늘까지입니다' : '마감·기한');
      h.appendChild(du);
    }
    const t = document.createElement('span'); t.className = 'ptime'; t.textContent = fmtTime(n.createdAt); h.appendChild(t);
    c.appendChild(h);
    const tx = document.createElement('div'); tx.className = 'ptext'; renderMemo(tx, n.text); tx.title = '눌러서 수정';
    tx.onclick = () => startEdit(n, c, tx);
    c.appendChild(tx);
    const ft = document.createElement('div'); ft.className = 'pfoot';
    if (n.source === 'ai') { const a = document.createElement('span'); a.className = 'ptag'; a.textContent = n.sourceBot ? 'AI가 붙임 · ' + n.sourceBot : 'AI가 붙임'; ft.appendChild(a); }
    const btn = (label, title, fn) => { const b = document.createElement('button'); b.type = 'button'; b.className = 'pdone'; b.textContent = label; b.title = title; b.onclick = () => fn(b); return b; };
    ft.appendChild(btn('수정', '포스트잇 내용 고치기', () => startEdit(n, c, tx)));
    if (n.done) ft.appendChild(btn('다시 붙이기', '완료한 포스트잇을 다시 보드에 붙이기', (b) => patch(n, { done: false }, b)));
    else ft.appendChild(btn('완료(떼기)', '끝낸 일은 떼어서 완료 보관함으로', (b) => patch(n, { done: true }, b)));
    ft.appendChild(btn('삭제', '포스트잇에서 완전히 지우기', async (b) => {
      if (!confirm('이 포스트잇을 지울까요?')) return;
      b.disabled = true;
      try { await api('DELETE', '/api/notes/' + encodeURIComponent(n.id)); ACTION_ERR = ''; } catch (e) { actionFailed('지우지 못했어요 · 다시 시도해 주세요'); }
      SIG = ''; await poll(true);
    }));
    c.appendChild(ft);
    return c;
  }

  function render() {
    const box = $('postits');
    box.replaceChildren();
    const active = NOTES.filter((n) => !n.done);
    const doneList = NOTES.filter((n) => n.done);
    $('boardCount').textContent = active.length ? active.length + '장' : '';
    const group = (cls, label, items) => {
      const g = document.createElement('div'); g.className = cls;
      if (label) { const lb = document.createElement('div'); lb.className = 'pgroupLabel'; lb.textContent = label; g.appendChild(lb); }
      items.forEach((n) => g.appendChild(mkCard(n)));
      box.appendChild(g);
    };
    const empty = (msg) => { const e = document.createElement('div'); e.className = 'boardEmpty'; e.textContent = msg; box.appendChild(e); };
    if (FILTER === 'done') {
      if (!doneList.length) return empty('완료해서 떼어 둔 포스트잇이 없어요.');
      return group('pgroupDone', '완료', doneList.slice().reverse());
    }
    // v2.1: 기한 지남 → 오늘 → 가까운 기한 → 기한 없음(붙인 순서) 순으로
    const byDue = (a, b) => {
      const x = a.dueAt ? String(a.dueAt) : '9999', y = b.dueAt ? String(b.dueAt) : '9999';
      if (x !== y) return x < y ? -1 : 1;
      return String(a.createdAt || '') < String(b.createdAt || '') ? -1 : 1;
    };
    const A = active.filter((n) => prio(n) === 'A').sort(byDue);
    const B = active.filter((n) => prio(n) === 'B').sort(byDue);
    if (FILTER === 'A') { if (!A.length) return empty('붙은 A급 포스트잇이 없어요.'); return group('pgroupA', '', A); }
    if (FILTER === 'B') { if (!B.length) return empty('붙은 B급 포스트잇이 없어요.'); return group('pgroupB', 'B급', B); }
    if (!active.length) return empty('아직 붙은 포스트잇이 없어요. 위에 메모를 적어 붙이거나, 내 AI 봇에게 잊지 말아야 할 일을 붙여 달라고 하세요.');
    if (A.length) group('pgroupA', '', A);
    if (B.length) group('pgroupB', 'B급', B);
  }

  async function poll(force) {
    try {
      const j = await api('GET', '/api/notes');
      const list = Array.isArray(j) ? j : (j && Array.isArray(j.notes) ? j.notes : []);
      NOTES = list.filter((n) => n && typeof n === 'object');
      setConn(true);
      const s = JSON.stringify(NOTES) + '|' + FILTER;
      if (EDITING) return;
      if (force || s !== SIG) { SIG = s; render(); }
    } catch (e) { setConn(false); }
  }

  document.querySelectorAll('#gradePick button').forEach((b) => {
    b.onclick = () => { ADD_GRADE = b.dataset.g; document.querySelectorAll('#gradePick button').forEach((x) => x.classList.toggle('on', x === b)); };
  });
  document.querySelectorAll('#filters button').forEach((b) => {
    b.onclick = () => { FILTER = b.dataset.f; document.querySelectorAll('#filters button').forEach((x) => x.classList.toggle('on', x === b)); SIG = ''; render(); };
  });
  $('boardAdd').onsubmit = async (e) => {
    e.preventDefault();
    const v = $('postitIn').value.trim(); if (!v) return;
    try {
      await api('POST', '/api/notes', { text: v, priority: ADD_GRADE, due: $('postitDue').value.trim(), source: 'me' });
      $('postitIn').value = ''; $('postitDue').value = '';
      if (FILTER === 'done') { FILTER = 'all'; document.querySelectorAll('#filters button').forEach((x) => x.classList.toggle('on', x.dataset.f === 'all')); }
      SIG = ''; await poll(true);
    } catch (err) { actionFailed('붙이지 못했어요 · 다시 시도해 주세요'); }
  };

  /* v2.1: 로컬 주소에 못 닿는 웹 봇용. 봇 답변의 [포스트잇] 줄을 붙여 넣으면 서버의 같은 판단(중복·기한·완료)으로 들어간다.
     [포스트잇] 주제 | 보충 | 기한 | A    /  [포스트잇 완료] 주제  /  한 줄 JSON {"text":...} */
  function parsePaste(txt) {
    const adds = [], dones = [];
    String(txt || '').split(/\r?\n/).forEach((ln) => {
      const t = ln.trim(); if (!t) return;
      let m = t.match(/^\[포스트잇\s*(완료|끝)\]\s*(.+)$/);
      if (m) { dones.push(m[2].split('|')[0].trim()); return; }
      m = t.match(/^\[포스트잇\]\s*(.+)$/);
      if (m) {
        const p = m[1].split('|').map((x) => x.trim());
        if (!p[0]) return;
        const body = { text: p[1] ? p[0] + '\n' + p[1] : p[0], source: 'ai', sourceBot: '붙여넣기' };
        if (p[2]) body.due = p[2];
        if (p[3]) body.priority = p[3];
        adds.push(body); return;
      }
      if (t.charAt(0) === '{') { try { const o = JSON.parse(t); if (o && typeof o === 'object' && (o.text || o.content)) adds.push(Object.assign({ source: 'ai', sourceBot: '붙여넣기' }, o)); } catch (e) { /* 무시 */ } }
    });
    return { adds, dones };
  }
  $('pasteGo').onclick = async () => {
    const { adds, dones } = parsePaste($('pasteIn').value);
    const msg = $('pasteMsg');
    if (!adds.length && !dones.length) { msg.textContent = '[포스트잇] 줄을 찾지 못했어요'; return; }
    const cnt = { added: 0, merged: 0, duplicate: 0, already_done: 0, done: 0, check: 0, fail: 0 };
    try {
      if (adds.length) {
        const r = await api('POST', '/api/notes', adds);
        (r.results || []).forEach((x) => { if (cnt[x.status] != null) cnt[x.status]++; });
      }
    } catch (e) { cnt.fail += adds.length; }
    for (const d of dones) {
      try {
        const r = await fetch('/api/notes/resolve', { method: 'POST', cache: 'no-store', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ match: d, op: 'done' }) });
        if (r.ok) cnt.done++; else if (r.status === 409) cnt.check++; else cnt.fail++;
      } catch (e) { cnt.fail++; }
    }
    const parts = [];
    if (cnt.added) parts.push('새로 ' + cnt.added + '장');
    if (cnt.merged) parts.push('갱신 ' + cnt.merged + '장');
    if (cnt.duplicate) parts.push('이미 있음 ' + cnt.duplicate + '장');
    if (cnt.already_done) parts.push('이미 끝낸 일 ' + cnt.already_done + '장');
    if (cnt.done) parts.push('완료 ' + cnt.done + '장');
    if (cnt.check) parts.push('어느 메모인지 확인 필요 ' + cnt.check + '건');
    if (cnt.fail) parts.push('못 넣음 ' + cnt.fail + '건');
    msg.textContent = parts.join(' · ');
    if (!cnt.fail && !cnt.check) $('pasteIn').value = '';
    SIG = ''; await poll(true);
  };

  /* v2.2: 새 버전 알림. 확인은 자동, 설치는 버튼을 눌렀을 때만. 메모는 그대로 남는다. */
  async function checkUpdate() {
    try {
      const r = await api('GET', '/api/update/check');
      const box = $('updBox'); box.replaceChildren();
      if (r && r.available) {
        const b = document.createElement('button'); b.type = 'button';
        b.textContent = '새 버전 ' + r.latest + ' 업데이트'; b.title = r.notes || '';
        b.onclick = applyUpdate; box.appendChild(b);
      }
    } catch (e) { /* 알림만 못 띄움 */ }
  }
  async function applyUpdate() {
    if (!confirm('새 버전으로 업데이트할까요? 메모는 그대로 남아요.')) return;
    const box = $('updBox'); box.textContent = '업데이트 중…';
    try {
      const r = await fetch('/api/update/apply', { method: 'POST', cache: 'no-store', headers: { 'Content-Type': 'application/json', 'X-PostIt-UI': '1' }, body: '{}' });
      const j = await r.json();
      if (!j.ok) { box.textContent = '업데이트하지 못했어요 (' + (j.reason || '오류') + ')'; return; }
      for (let i = 0; i < 60; i++) {
        await new Promise((s) => setTimeout(s, 1000));
        try { const h = await api('GET', '/api/health'); if (h && h.appVersion === j.to) { location.reload(); return; } } catch (e) { /* 다시 켜지는 중 */ }
      }
      try {
        const st = await api('GET', '/api/update/status');
        box.textContent = st.last && st.last.ok === false ? '업데이트하지 못해서 이전 버전으로 돌아갔어요' : '업데이트 확인이 늦어지고 있어요';
      } catch (e) { box.textContent = '업데이트 확인이 늦어지고 있어요'; }
    } catch (e) { box.textContent = '업데이트하지 못했어요'; }
  }
  checkUpdate();
  setInterval(checkUpdate, 6 * 3600 * 1000);

  poll(true);
  setInterval(() => { if (!document.hidden) poll(); }, 3000);
  document.addEventListener('visibilitychange', () => { if (!document.hidden) poll(true); });
})();
