'use strict';
/* Remit console. Plain DOM, no framework: every value from the server goes in as a text node, never as markup. */

const state = { meta: null, currency: null, customers: null };
const ZERO = new Set(['BIF','CLP','DJF','GNF','ISK','JPY','KMF','KRW','PYG','RWF','UGX','VND','VUV','XAF','XOF','XPF']);
const THREE = new Set(['BHD','IQD','JOD','KWD','LYD','OMR','TND']);
const exponent = c => ZERO.has(c) ? 0 : THREE.has(c) ? 3 : 2;

// ---------- DOM helpers ----------
/** Ignores a second click while the first is still waiting on the server, so a double click cannot issue two invoices. */
const once = (el, handler) => e => {
  if (el.getAttribute('aria-busy') === 'true') { e.preventDefault(); return; }
  const work = handler(e);
  if (!work || !work.then) return;
  el.setAttribute('aria-busy', 'true');
  const done = () => el.removeAttribute('aria-busy');
  work.then(done, done);
};
function h(tag, attrs, ...kids) {
  const svg = ['svg','path','rect','line','text','g','circle'].includes(tag);
  const el = svg ? document.createElementNS('http://www.w3.org/2000/svg', tag) : document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === 'onclick') el.addEventListener('click', once(el, v));
    else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'class') el.setAttribute('class', v);
    else if (k === 'value' && !svg) el.value = v;
    else if (k === 'checked' || k === 'disabled' || k === 'selected') el[k] = !!v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const kid of kids.flat(Infinity)) {
    if (kid == null || kid === false) continue;
    el.append(kid.nodeType ? kid : document.createTextNode(String(kid)));
  }
  return el;
}
const ICONS = {
  home: 'M3 11l9-7 9 7v9a1 1 0 0 1-1 1h-5v-6h-6v6H4a1 1 0 0 1-1-1z',
  doc: 'M7 3h7l5 5v12a1 1 0 0 1-1 1H7a1 1 0 0 1-1-1V4a1 1 0 0 1 1-1z M14 3v5h5 M9 13h6 M9 17h6',
  users: 'M16 19v-1a4 4 0 0 0-4-4H7a4 4 0 0 0-4 4v1 M9.5 10a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7z M21 19v-1a4 4 0 0 0-3-3.9 M15.5 3.2a3.5 3.5 0 0 1 0 6.6',
  repeat: 'M17 2l4 4-4 4 M3 11V9a3 3 0 0 1 3-3h15 M7 22l-4-4 4-4 M21 13v2a3 3 0 0 1-3 3H3',
  bank: 'M3 10l9-6 9 6 M5 10v8 M9.5 10v8 M14.5 10v8 M19 10v8 M3 21h18',
  bell: 'M6 9a6 6 0 1 1 12 0c0 6 2.5 7 2.5 7h-17S6 15 6 9z M10 20a2 2 0 0 0 4 0',
  chart: 'M4 20V10 M10 20V4 M16 20v-7 M22 20H2',
  gear: 'M12 15.5a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7z M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3h.1a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8v.1a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z',
  plus: 'M12 5v14 M5 12h14', x: 'M6 6l12 12 M18 6L6 18', back: 'M15 6l-6 6 6 6', menu: 'M4 7h16 M4 12h16 M4 17h16',
  sun: 'M12 16a4 4 0 1 0 0-8 4 4 0 0 0 0 8z M12 2v2 M12 20v2 M4.9 4.9l1.4 1.4 M17.7 17.7l1.4 1.4 M2 12h2 M20 12h2 M4.9 19.1l1.4-1.4 M17.7 6.300l1.4-1.4',
  trash: 'M4 7h16 M9 7V4h6v3 M6 7l1 13h10l1-13', send: 'M21 3L10 14 M21 3l-7 18-4-7-7-4z', link: 'M10 14a4 4 0 0 0 5.7 0l3-3a4 4 0 0 0-5.7-5.7l-1 1 M14 10a4 4 0 0 0-5.7 0l-3 3a4 4 0 0 0 5.7 5.7l1-1',
  down: 'M12 4v12 M6 11l6 6 6-6 M4 21h16', edit: 'M4 20h4L19 9l-4-4L4 16z',
  user: 'M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8z M4 20.5a8 8 0 0 1 16 0',
  shield: 'M12 3l8 3v6c0 4.6-3.3 8-8 9-4.7-1-8-4.4-8-9V6z M9 12l2 2 4-4',
};
/** Replaces an element's children; like h(), it accepts nested arrays and skips empty values. */
function fill(el, ...kids) {
  el.replaceChildren(...kids.flat(Infinity).filter(k => k != null && k !== false).map(k => k.nodeType ? k : document.createTextNode(String(k))));
}
const icon = name => h('svg', { viewBox: '0 0 24 24', 'aria-hidden': 'true' }, h('path', { d: ICONS[name] }));

// ---------- formatting ----------
function money(minor, cur) {
  const exp = exponent(cur);
  try {
    return new Intl.NumberFormat('en', { style: 'currency', currency: cur, minimumFractionDigits: exp, maximumFractionDigits: exp }).format(minor / 10 ** exp);
  } catch { return cur + ' ' + plain(minor, cur); }
}
function compact(minor, cur) {
  const v = minor / 10 ** exponent(cur);
  if (Math.abs(v) < 10000) return money(minor, cur).replace(/\.00$/, '');
  return new Intl.NumberFormat('en', { style: 'currency', currency: cur, notation: 'compact', maximumFractionDigits: 1 }).format(v);
}
function plain(minor, cur) {
  const exp = exponent(cur);
  let s = String(Math.abs(minor)).padStart(exp + 1, '0');
  if (exp) s = s.slice(0, -exp) + '.' + s.slice(-exp);
  return (minor < 0 ? '-' : '') + s;
}
/** "1,234.5" -> 123450. Works on the digits as text, so no amount is ever rounded by floating point. */
function parseDecimal(text, places) {
  const typed = String(text).trim().replace(/\s/g, '');
  // A comma may only separate thousands: "12,50" is refused rather than read as 1,250.
  if (typed.includes(',') && !/^\d{1,3}(,\d{3})+(\.\d*)?$/.test(typed)) return null;
  const s = typed.replace(/,/g, '');
  if (!/^\d*(\.\d*)?$/.test(s) || !/\d/.test(s)) return null;
  let [whole, frac = ''] = s.split('.');
  frac = frac.replace(/0+$/, '');
  if (frac.length > places || whole.length > 13) return null;
  return Number((whole || '0') + frac.padEnd(places, '0'));
}
const parseMoney = (text, cur) => parseDecimal(text, exponent(cur));
const qty = milli => String(milli / 1000);
const pct = bp => (bp / 100) + '%';
const MONTHS = ['Jan','Feb','Mar','Apr','May','Jun','Jul','Aug','Sep','Oct','Nov','Dec'];
function day(s, withYear = true) {
  if (!s) return '';
  const [y, m, d] = s.split('-').map(Number);
  return `${d} ${MONTHS[m - 1]}${withYear ? ' ' + y : ''}`;
}
const dayNumber = s => { const [y, m, d] = s.split('-').map(Number); return Math.round(Date.UTC(y, m - 1, d) / 86400000); };
const addDays = (s, n) => new Date((dayNumber(s) + n) * 86400000).toISOString().slice(0, 10);
function relative(s) {
  const n = dayNumber(s) - dayNumber(state.meta.today);
  if (n === 0) return 'today';
  if (n === 1) return 'tomorrow';
  if (n === -1) return 'yesterday';
  return n > 0 ? `in ${n} days` : `${-n} days ago`;
}
function stamp(epoch) {
  const d = new Date(epoch * 1000);
  return `${d.getDate()} ${MONTHS[d.getMonth()]} ${d.getFullYear()}, ${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
}
const plural = (n, word) => `${n} ${word}${n === 1 ? '' : 's'}`;
const STATES = { draft: ['Draft', ''], sent: ['Sent', 'info'], viewed: ['Viewed', 'info'], partial: ['Part paid', 'warn'], overdue: ['Overdue', 'bad'], paid: ['Paid', 'good'], void: ['Void', ''] };
const pill = st => h('span', { class: 'pill ' + (STATES[st] || ['', ''])[1] }, (STATES[st] || [st])[0]);

// ---------- API ----------
/** Ends the reads of a page that has been left, so its answer cannot arrive late and be drawn over the next one. */
let pageLoad = new AbortController();
const LEFT = -1;
class ApiError extends Error { constructor(message, status, field) { super(message); this.status = status; this.field = field; } }
/** Says whose page this is. If somebody else has signed in from another tab since, the server refuses instead of taking the
 *  numbers on this page for theirs. */
const whose = () => state.meta?.account ? { 'X-Remit-Account': state.meta.account.id } : {};
async function api(method, path, body) {
  const headers = whose();
  if (body !== undefined) headers['Content-Type'] = 'application/json';
  const signal = method === 'GET' ? pageLoad.signal : undefined;
  let res;
  try { res = await fetch('/api' + path, { method, headers, signal, body: body === undefined ? undefined : JSON.stringify(body) }); }
  catch { if (signal && signal.aborted) throw new ApiError('', LEFT); throw new ApiError('Cannot reach the server. Is remit still running?', 0); }
  if (res.status === 401) { signedOut(); throw new ApiError('Sign in first', 401); }
  const type = res.headers.get('content-type') || '';
  const data = await (type.includes('json') ? res.json() : res.text()).catch(() => { throw new ApiError(signal && signal.aborted ? '' : 'The answer from the server was cut short', signal && signal.aborted ? LEFT : 0); });
  if (!res.ok) throw new ApiError((data && data.error) || 'The request failed', res.status, data && data.field);
  return data;
}
const get = path => api('GET', path);
const withCurrency = path => state.currency ? path + (path.includes('?') ? '&' : '?') + 'currency=' + state.currency : path;

function toast(message, bad) {
  const el = h('div', { class: 'toast' + (bad ? ' bad' : '') }, message);
  document.getElementById('toasts').append(el);
  setTimeout(() => el.remove(), bad ? 6000 : 3200);
}
async function act(fn, done) {
  try { const r = await fn(); if (done) toast(done); return r; }
  catch (e) { if (e.status !== 401 && e.status !== LEFT) toast(e.message, true); return undefined; }
}

// ---------- dialogs ----------
let dialogs = 0;
function dialog({ title, body, submit = 'Save', danger = false, wide = false, onSubmit, hint }) {
  const error = h('span', { class: 'error-text', role: 'alert' });
  const ok = h('button', { class: 'btn ' + (danger ? 'danger' : 'primary'), type: 'submit' }, submit);
  const titleId = 'dialog-title-' + (++dialogs);
  const dlg = h('dialog', { class: wide ? 'wide' : '', 'aria-labelledby': titleId },
    h('form', { method: 'dialog', novalidate: true, onsubmit: async e => {
      e.preventDefault();
      if (!onSubmit) { dlg.close(); return; }
      error.textContent = '';
      ok.disabled = true;
      try { if (await onSubmit(dlg) !== false) dlg.close(); }
      catch (err) { error.textContent = err.message; }
      ok.disabled = false;
    } },
      h('header', {}, h('div', {}, h('h2', { id: titleId }, title), hint ? h('p', { class: 'muted small' }, hint) : null),
        h('button', { class: 'icon-btn', type: 'button', 'aria-label': 'Close', onclick: () => dlg.close() }, icon('x'))),
      h('div', { class: 'dbody stack' }, body),
      h('footer', {}, error, h('button', { class: 'btn', type: 'button', onclick: () => dlg.close() }, onSubmit ? 'Cancel' : 'Close'), onSubmit ? ok : null)));
  dlg.addEventListener('close', () => dlg.remove());
  document.body.append(dlg);
  dlg.showModal();
  // The browser would start on the close button. Start on the first field instead, or on Cancel where the only choice is a risky one.
  (dlg.querySelector('.dbody :is(input, select, textarea):not([type=checkbox])') || dlg.querySelector('footer button')).focus();
  return dlg;
}
const confirmDialog = (title, text, submit, onSubmit) => dialog({ title, body: h('p', {}, text), submit, danger: true, onSubmit });
const field = (label, input, hint) => h('label', { class: 'field' }, h('span', {}, label, hint ? h('span', { class: 'hint' }, ' · ' + hint) : null), input);

/** A table row that opens a page wherever it is clicked. The link in its first cell does the real work: it is what the keyboard
 *  reaches, what a screen reader announces, and what opens in a new tab. */
const rowTo = href => ({ class: 'link', onclick: e => { if (!e.target.closest('a')) e.metaKey || e.ctrlKey ? window.open(href, '_blank', 'noopener') : location.hash = href; } });

/** The button inside a row that opens its details. The whole row answers a mouse; this is what the keyboard and a screen reader use. */
const rowButton = (text, open) => h('button', { class: 'row-btn', type: 'button', 'aria-haspopup': 'dialog', onclick: e => { e.stopPropagation(); open(); } }, text);

/** Notes the filters of a list in the address without opening a new page, so Back, a reload and a copied link all keep them. */
function keepInAddress(page, filters) {
  const q = new URLSearchParams(Object.entries(filters).filter(([, v]) => v));
  history.replaceState(history.state, '', page + (String(q) ? '?' + q : ''));
}

async function runNow() {
  const r = await act(() => api('POST', '/tick'));
  if (!r) return;
  toast(`${plural(r.remindersSent, 'reminder')} sent, ${plural(r.invoicesGenerated, 'recurring invoice')} created`);
  if (r.remindersFailed) toast(`${plural(r.remindersFailed, 'reminder')} could not be sent. The outbox says why.`, true);
  reload();
}

/** Draws a row of tabs: [key, label, count]. One of them takes the Tab key and the arrows move between them. Choosing one redraws
 *  the row, so focus is put back on it. */
function drawTabs(host, items, current, choose) {
  const held = host.contains(document.activeElement);
  fill(host, items.map(([key, label, count]) => h('button', { role: 'tab', type: 'button', 'aria-selected': String(key === current), tabindex: key === current ? '0' : '-1', onclick: () => choose(key) },
    label, count == null ? null : h('span', {}, count))));
  host.onkeydown = e => {
    const all = [...host.children], at = all.indexOf(document.activeElement);
    const to = { ArrowRight: at + 1, ArrowLeft: at - 1, Home: 0, End: all.length - 1 }[e.key];
    if (to == null || at < 0) return;
    e.preventDefault();
    all[(to + all.length) % all.length].focus();
  };
  if (held) host.querySelector('[aria-selected=true]')?.focus();
}

// ---------- shell ----------
const NAV = [
  ['', 'Overview', 'home'], ['invoices', 'Invoices', 'doc'], ['customers', 'Customers', 'users'], ['recurring', 'Recurring', 'repeat'],
  null, ['bank', 'Bank', 'bank'], ['reminders', 'Reminders', 'bell'], ['reports', 'Reports', 'chart'], null, ['settings', 'Settings', 'gear'], ['admin', 'Admin', 'shield'], ['account', 'Account', 'user'],
];
function shell(section, content) {
  const side = h('aside', { class: 'side' },
    h('a', { class: 'brand', href: '#/' }, h('span', { class: 'mark' }, 'R'), h('span', {}, h('b', {}, 'Remit'), h('small', {}, state.meta.business || ''))),
    h('nav', { class: 'nav', 'aria-label': 'Sections' }, NAV.map(n => n === null ? h('div', { class: 'sep' }) :
      h('a', { href: '#/' + n[0], 'aria-current': n[0] === section ? 'page' : null }, icon(n[2]), n[1],
        n[0] === 'bank' && state.bankCount ? h('span', { class: 'count', title: 'Deposits to review' }, state.bankCount) : null))),
    h('div', { class: 'foot' }, h('span', {}, 'v' + state.meta.version),
      h('button', { class: 'linkish', onclick: signOut }, 'Sign out'),
      h('button', { class: 'icon-btn', 'aria-label': 'Switch between light and dark', title: 'Light or dark', onclick: () => {
        const next = document.documentElement.dataset.theme === 'dark' ? 'light' : 'dark';
        document.documentElement.dataset.theme = next;
        localStorage.setItem('remit-theme', next);
      } }, icon('sun'))));
  const openMenu = h('button', { class: 'icon-btn', 'aria-label': 'Open menu', 'aria-expanded': 'false', onclick: () => { menu(true); side.querySelector('a').focus(); } }, icon('menu'));
  const menu = open => { side.classList.toggle('open', open); scrim.hidden = !open; openMenu.setAttribute('aria-expanded', String(open)); };
  const scrim = h('div', { class: 'scrim', hidden: true, onclick: () => menu(false) });
  side.addEventListener('keydown', e => { if (e.key === 'Escape' && !scrim.hidden) { menu(false); openMenu.focus(); } });
  const top = h('div', { class: 'topbar' },
    openMenu, h('b', {}, 'Remit'));
  const app = document.getElementById('app');
  fill(app, h('div', { class: 'shell' }, side, h('div', {}, top, scrim, h('main', { class: 'main', id: 'main', tabindex: '-1' }, content))));
}
function head(title, sub, actions, crumb) {
  return h('div', { class: 'head' },
    h('div', {}, crumb ? h('a', { class: 'crumb', href: crumb[0] }, icon('back'), crumb[1]) : null, h('h1', {}, title), sub ? h('p', { class: 'sub' }, sub) : null),
    h('div', { class: 'actions' }, actions || []));
}
function currencyPicker(currencies) {
  if (!currencies || currencies.length < 2) return null;
  return h('select', { 'aria-label': 'Currency', style: 'width:auto', onchange: e => { state.currency = e.target.value; route(); } },
    currencies.map(c => h('option', { value: c, selected: c === state.currency }, c)));
}

// ---------- signing in ----------
let fields = 0;
/** A labelled field whose hint and error are read out with it. `fail` shows an error under it; typing again clears it. */
function formField(label, attrs, hint) {
  const id = 'field-' + (++fields);
  const error = h('p', { class: 'error-text small', id: id + '-error', role: 'alert' });
  const input = h('input', { id, 'aria-describedby': `${id}-error${hint ? ` ${id}-hint` : ''}`, ...attrs });
  const fail = message => { error.textContent = message; message ? input.setAttribute('aria-invalid', 'true') : input.removeAttribute('aria-invalid'); };
  input.addEventListener('input', () => fail(''));
  let box = input;
  if (attrs.type === 'password') {
    const show = h('button', { class: 'reveal', type: 'button', 'aria-label': 'Show password', 'aria-pressed': 'false', 'aria-controls': id, onclick: () => {
      const on = input.type === 'password';
      input.type = on ? 'text' : 'password';
      show.setAttribute('aria-pressed', String(on));
      show.textContent = on ? 'Hide' : 'Show';
    } }, 'Show');
    box = h('div', { class: 'secret' }, input, show);
  }
  return { input, fail, el: h('div', { class: 'field' }, h('label', { for: id }, label), box, hint ? h('p', { class: 'hint', id: id + '-hint' }, hint) : null, error) };
}
const sentence = text => text.charAt(0).toUpperCase() + text.slice(1);
/** A form of such fields. An error about one of them appears under it and takes the focus there; any other goes above the button. */
function accountForm({ inputs, submit, danger, send, before, after }) {
  const error = h('p', { class: 'error-text', role: 'alert' });
  const ok = h('button', { class: 'btn ' + (danger ? 'danger' : 'primary'), type: 'submit' }, submit);
  return h('form', { class: 'stack', novalidate: true, method: 'post', onsubmit: async e => {
    e.preventDefault();
    if (ok.getAttribute('aria-busy') === 'true') return;
    error.textContent = '';
    Object.values(inputs).forEach(f => f.fail(''));
    ok.setAttribute('aria-busy', 'true');
    try { await send(Object.fromEntries(Object.entries(inputs).map(([k, f]) => [k, f.input.value]))); }
    catch (err) {
      const f = inputs[err.field];
      if (f) { f.fail(sentence(err.message)); f.input.focus(); } else if (err.status !== LEFT) error.textContent = sentence(err.message);
    }
    ok.removeAttribute('aria-busy');
  } }, before, Object.values(inputs).map(f => f.el), error, h('div', { class: 'submit' }, ok), after);
}
/** Like api(), for the requests that decide who is signed in: there a 401 is an answer to show, not a reason to start over. */
async function authenticate(path, body, key) {
  let res;
  try { res = await fetch('/api/' + path, { method: 'POST', headers: { 'Content-Type': 'application/json', ...(key ? { Authorization: 'Bearer ' + key } : {}) }, body: JSON.stringify(body || {}) }); }
  catch { throw new ApiError('Cannot reach the server. Is remit still running?', 0); }
  const data = await res.json().catch(() => null);
  if (!res.ok) throw new ApiError((data && data.error) || 'The request failed', res.status, key && res.status === 401 ? 'key' : data && data.field);
  return data;
}
/** Starts the console afresh, so nothing the last person loaded is left in this page. */
function restart(hash) {
  unsaved = null;
  if (hash != null) history.replaceState(null, '', hash);
  location.reload();
}
async function signOut() { if (await act(() => authenticate('signout'))) restart('#/'); }

/** Called when the server no longer knows this browser: the session ended, or another tab changed it. */
async function signedOut() {
  navId++;
  const was = state.meta?.account;
  state.meta = null;
  const meta = await fetch('/api/meta').then(r => r.json()).catch(() => ({}));
  if (meta.account) restart(was && was.id !== meta.account.id ? '#/' : null);
  else welcome(meta, was ? 'You have been signed out. Sign in to carry on where you were.' : null);
}

/** What someone without a session sees: signing in, or signing up when nobody here has an account yet. */
function welcome(meta, notice) {
  document.querySelectorAll('dialog[open]').forEach(d => d.close());
  unsaved = null;
  const asked = /^#\/sign(in|up)$/.exec(location.hash);
  const done = () => { localStorage.removeItem('remit-key'); restart(asked ? '#/' : null); };
  const emailField = () => formField('Email', { type: 'email', name: 'email', autocomplete: 'username', autocapitalize: 'none', spellcheck: 'false' });
  const draw = (signUp, arrived) => {
    let form;
    if (signUp) {
      const inputs = {
        name: formField('Name', { type: 'text', name: 'name', autocomplete: 'name' }, 'You or your business. It heads your invoices until you change it.'),
        email: emailField(),
        password: formField('Password', { type: 'password', name: 'password', autocomplete: 'new-password' }, 'At least 10 characters'),
      };
      // Kept by this browser from when the key was how the console was opened.
      const held = localStorage.getItem('remit-key') || '';
      const key = formField('Access key', { type: 'password', name: 'access-key', autocomplete: 'off', value: held }, 'The one this server was started with. The books it opens become yours.');
      form = accountForm({ inputs, submit: 'Create account',
        before: meta.claim === 'first' ? h('p', { class: 'note' }, 'This server already holds books from before there were accounts. They go to the account you create now.') : null,
        send: async v => {
          const given = meta.claim === 'key' ? key.input.value.trim() : '';
          try { await authenticate('signup', v, given); } catch (e) {
            if (e.field !== 'key') throw e;
            key.el.closest('details').open = true; key.fail(sentence(e.message)); key.input.focus();
            return;
          }
          done();
        } });
      if (meta.claim === 'key') form.querySelector('.submit').before(h('details', { class: 'extra', open: held ? true : null }, h('summary', {}, 'I run this server and have its access key'), key.el));
    } else {
      form = accountForm({ inputs: { email: emailField(), password: formField('Password', { type: 'password', name: 'password', autocomplete: 'current-password' }) },
        submit: 'Sign in', before: notice ? h('p', { class: 'note' }, notice) : null, send: async v => { await authenticate('signin', v); done(); } });
    }
    const title = signUp ? 'Create your account' : 'Sign in';
    fill(document.getElementById('app'), h('main', { class: 'gate', id: 'main', tabindex: '-1' }, h('div', { class: 'card welcome' },
      h('div', { class: 'brand' }, h('span', { class: 'mark', 'aria-hidden': 'true' }, 'R'), h('b', {}, 'Remit')),
      h('h1', {}, title), h('p', { class: 'muted' }, signUp ? 'Invoicing that chases its own payments. You are signed in straight away.' : 'Welcome back.'),
      form,
      h('p', { class: 'switch-to' }, signUp ? 'Already have an account? ' : 'New here? ', h('button', { class: 'linkish', type: 'button', onclick: () => draw(!signUp) }, signUp ? 'Sign in' : 'Create an account')),
      meta.demo ? h('div', { class: 'demo-entry' }, h('button', { class: 'btn', type: 'button', onclick: () => act(async () => { await authenticate('demo'); done(); }) }, 'Try the demo'),
        h('p', { class: 'muted small' }, 'A sample business with seven months of history. Nothing to fill in.')) : null)));
    document.title = title + ' · Remit';
    if (!arrived) form.querySelector('input').focus();
  };
  // A keyboard opening over the page before it has been read is no welcome on a phone, so there nothing takes the focus.
  draw(asked ? asked[1] === 'up' : meta.empty && !notice, matchMedia('(pointer: coarse)').matches);
}

// ---------- account ----------
async function accountPage() {
  const a = await get('/account');
  const heading = head('Account', a.account.demo ? 'The demo' : a.account.email, [h('button', { class: 'btn', onclick: signOut }, 'Sign out')]);
  if (a.account.demo) {
    shell('account', [heading, h('div', { class: 'card empty' }, h('b', {}, 'You are in the demo'), 'Its sample books are shared by everyone who opens it on this server, so it has no password and cannot be changed or deleted.',
      h('div', {}, h('button', { class: 'btn primary', onclick: async () => { if (await act(() => authenticate('signout'))) restart('#/signup'); } }, 'Create your own account')))]);
    return;
  }
  const card = (title, note, ...kids) => h('section', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, title), note ? h('span', { class: 'note' }, note) : null), h('div', { class: 'body' }, kids));
  const send = (path, body, method = 'POST') => api(method, '/account' + path, body);
  const others = a.sessions - 1;
  shell('account', [heading, h('div', { class: 'grid', style: 'max-width:760px' },
    card('Your details', null, accountForm({ submit: 'Save name',
      inputs: { name: formField('Name', { type: 'text', name: 'name', autocomplete: 'name', value: a.account.name }, 'Only you see this. The name on your invoices is in Admin.') },
      send: async v => { await send('', v, 'PUT'); toast('Name saved'); } })),
    card('Password', null, accountForm({ submit: 'Change password',
      // Not shown, but it is how a password manager knows which account the new password belongs to.
      before: h('input', { type: 'email', name: 'email', autocomplete: 'username', value: a.account.email, hidden: true, readonly: true }),
      inputs: { current: formField('Current password', { type: 'password', name: 'current', autocomplete: 'current-password' }),
        new: formField('New password', { type: 'password', name: 'new', autocomplete: 'new-password' }, 'At least 10 characters. Every other browser is signed out.') },
      send: async v => { await send('/password', v); toast('Password changed'); reload(); } })),
    card('Where you are signed in', others ? `This browser and ${plural(others, 'other')}` : 'Only in this browser',
      h('p', { class: 'muted', style: 'margin-bottom:14px' }, 'A browser stays signed in for 30 days after you last use it there.'),
      h('button', { class: 'btn', onclick: () => confirmDialog('Sign out everywhere?', 'Every browser, this one included, has to sign in again.', 'Sign out everywhere', async () => { await send('/signout'); restart('#/'); }) }, 'Sign out everywhere')),
    card('Delete this account', null,
      h('p', { class: 'muted', style: 'margin-bottom:14px' }, 'Your customers, invoices, payments, bank statements and backups are deleted for good, and the links your customers have stop working. Download a backup from Admin first if you may need them.'),
      h('button', { class: 'btn danger', onclick: () => {
        const password = formField('Your password', { type: 'password', name: 'password', autocomplete: 'current-password' });
        dialog({ title: 'Delete this account and all its data?', submit: 'Delete for good', danger: true,
          body: [h('p', {}, `Everything in ${state.meta.business} is deleted. This cannot be undone.`), password.el],
          onSubmit: async () => {
            password.fail('');
            try { await send('/delete', { password: password.input.value }); }
            catch (e) { if (e.field !== 'password') throw e; password.fail(sentence(e.message)); password.input.focus(); return false; }
            restart('#/');
          } });
      } }, 'Delete account')))]);
}

// ---------- charts ----------
function tooltip(host) {
  const tip = h('div', { class: 'tip' });
  host.append(tip);
  return {
    show(x, y, title, rows) {
      fill(tip, h('b', {}, title), rows.map(r => h('span', {}, h('i', {}, r[0]), r[1])));
      const w = host.clientWidth;
      tip.style.left = Math.min(Math.max(x, 80), w - 80) + 'px';
      tip.style.top = (y - 8) + 'px';
      tip.classList.add('show');
    },
    hide() { tip.classList.remove('show'); },
  };
}
function niceMax(v) {
  if (v <= 0) return 1;
  const p = 10 ** Math.floor(Math.log10(v));
  // Every step here divides into four clean gridlines (20K, 40K, 60K, 80K), which 25 or 50 would not.
  for (const m of [1, 2, 4, 6, 8, 10]) if (m * p >= v) return m * p;
  return 10 * p;
}
/** Grouped or single bars. groups: [{label, title, values:[n...]}], series: [{name, color}] */
function barChart(groups, series, cur, opts = {}) {
  const W = 720, H = opts.height || 240, L = 52, R = 8, T = 10, B = 26;
  const major = 10 ** exponent(cur);
  // With nothing to plot yet the axis runs to 100 of the currency, so new books do not start with five gridlines of "$0.01".
  const most = Math.max(0, ...groups.flatMap(g => g.values));
  const max = most > 0 ? niceMax(most) : 100 * major;
  const host = h('div', { class: 'chart' });
  const svg = h('svg', { viewBox: `0 0 ${W} ${H}`, role: 'group', 'aria-label': opts.label || 'Chart' });
  const y = v => T + (H - T - B) * (1 - v / max);
  // One style for the whole axis: all compact (£5K, £10K) or all plain, never a mix.
  const short = new Intl.NumberFormat('en', { style: 'currency', currency: cur, notation: 'compact', maximumFractionDigits: 1 });
  const axis = v => max / major >= 10000 ? short.format(v / major) : money(v, cur).replace(/\.0+$/, '');
  for (let i = 0; i <= 4; i++) {
    const v = max * i / 4;
    svg.append(h('line', { class: 'gridline', x1: L, x2: W - R, y1: y(v), y2: y(v) }),
      h('g', { class: 'axis' }, h('text', { x: L - 8, y: y(v) + 4, 'text-anchor': 'end' }, axis(Math.round(v)))));
  }
  const slot = (W - L - R) / groups.length;
  const n = series.length;
  const bw = Math.min(22, (slot - 14 - (n - 1) * 2) / n);
  const tip = tooltip(host);
  groups.forEach((g, i) => {
    const x0 = L + slot * i + (slot - (bw * n + (n - 1) * 2)) / 2;
    g.values.forEach((v, k) => {
      const top = y(v), hgt = Math.max(H - B - top, v > 0 ? 2 : 0), r = Math.min(4, hgt);
      const x = x0 + k * (bw + 2);
      svg.append(h('path', { fill: series[k].color, d: `M${x} ${H - B}V${top + r}a${r} ${r} 0 0 1 ${r}-${r}h${bw - 2 * r}a${r} ${r} 0 0 1 ${r} ${r}V${H - B}z` }));
    });
    if (groups.length <= 14 || i % 2 === 0) svg.append(h('g', { class: 'axis' }, h('text', { x: L + slot * i + slot / 2, y: H - 8, 'text-anchor': 'middle' }, g.label)));
    const hit = h('rect', { class: 'hit', x: L + slot * i, y: T, width: slot, height: H - T - B, tabindex: '0', role: 'img', 'aria-label': `${g.title}: ` + series.map((s, k) => `${s.name} ${money(g.values[k], cur)}`).join(', ') });
    const show = () => { hit.classList.add('on'); tip.show((L + slot * i + slot / 2) / W * host.clientWidth, Math.min(...g.values.map(y)) / H * host.clientHeight, g.title, series.map((s, k) => [s.name, money(g.values[k], cur)]).concat(g.extra || [])); };
    const hide = () => { hit.classList.remove('on'); tip.hide(); };
    hit.addEventListener('mouseenter', show); hit.addEventListener('mouseleave', hide);
    hit.addEventListener('focus', show); hit.addEventListener('blur', hide);
    svg.append(hit);
  });
  host.prepend(svg);
  return host;
}
const AGES = [['current', 'Not yet due', '--age-0'], ['d30', '1 to 30 days late', '--age-1'], ['d60', '31 to 60 days', '--age-2'], ['d90', '61 to 90 days', '--age-3'], ['older', 'Over 90 days', '--age-4']];
function agingBlock(totals, cur) {
  if (!totals.total) return h('div', { class: 'empty' }, h('b', {}, 'Nothing is owed'), 'Every issued invoice has been paid.');
  return h('div', {},
    h('div', { class: 'agebar', 'aria-hidden': 'true' },
      AGES.filter(a => totals[a[0]] > 0).map(a => h('i', { style: `flex:${totals[a[0]]};background:var(${a[2]})`, title: `${a[1]}: ${money(totals[a[0]], cur)}` }))),
    h('div', { class: 'agelist' }, AGES.map(a => h('div', {}, h('i', { style: `background:var(${a[2]})` }), h('span', {}, a[1]), h('b', {}, money(totals[a[0]], cur))))));
}
/** Drops leading months with no activity, keeping at least six, so a young business does not get a mostly empty chart. */
function trimMonths(months) {
  let first = months.findIndex(m => m.invoiced || m.collected);
  if (first < 0) first = months.length;
  return months.slice(Math.min(first, Math.max(months.length - 6, 0)));
}
const monthLabel = key => MONTHS[Number(key.slice(5)) - 1];

// ---------- overview ----------
const EVENT_TONE = { paid: 'good', payment: 'good', payment_confirmed: 'good', issued: 'info', emailed: 'info', viewed: 'info', reminder: 'warn', voided: 'bad', email_failed: 'bad', reminder_failed: 'bad', payment_removed: 'bad', reopened: 'warn' };
async function overview() {
  const o = await get(withCurrency('/overview'));
  const s = o.summary, cur = s.currency;
  state.currency = cur; state.bankCount = s.bankToReview;
  const delta = s.collectedPrev30 > 0 ? Math.round((s.collected30 - s.collectedPrev30) / s.collectedPrev30 * 100) : null;
  const hour = new Date().getHours();
  shell('', [
    head(hour < 12 ? 'Good morning' : hour < 18 ? 'Good afternoon' : 'Good evening', `${o.business} · ${day(s.today)}`,
      [currencyPicker(s.currencies), h('a', { class: 'btn primary', href: '#/invoices/new' }, icon('plus'), 'New invoice')]),
    state.meta.account.demo ? h('div', { class: 'banner demo' }, 'This is the demo: sample data, shared by everyone who opens it. Email is simulated and nothing leaves this machine.') : null,
    s.bankToReview ? h('div', { class: 'banner' }, `${plural(s.bankToReview, 'bank deposit')} could not be matched with confidence.`, h('a', { class: 'btn sm', href: '#/bank' }, 'Review')) : null,
    h('div', { class: 'grid kpis' },
      h('div', { class: 'card kpi' }, h('div', { class: 'label' }, 'Outstanding'), h('div', { class: 'value' }, money(s.outstanding, cur)), h('div', { class: 'foot' }, plural(s.openCount, 'unpaid invoice') + (s.draftCount ? ` · ${plural(s.draftCount, 'draft')}` : ''))),
      h('div', { class: 'card kpi' + (s.overdue ? ' bad' : '') }, h('div', { class: 'label' }, 'Overdue'), h('div', { class: 'value' }, money(s.overdue, cur)), h('div', { class: 'foot' }, s.overdueCount ? plural(s.overdueCount, 'invoice') + ' past due' : 'Nothing is late')),
      h('div', { class: 'card kpi' }, h('div', { class: 'label' }, 'Collected, last 30 days'), h('div', { class: 'value' }, money(s.collected30, cur)),
        h('div', { class: 'foot' }, delta == null ? 'No earlier period to compare' : [h('span', { class: 'delta ' + (delta >= 0 ? 'up' : 'down') }, (delta >= 0 ? '+' : '−') + Math.abs(delta) + '%'), ' on the 30 days before'])),
      h('div', { class: 'card kpi' }, h('div', { class: 'label', title: 'Days sales outstanding: what is owed, as days of recent billing' }, 'Days sales outstanding'),
        h('div', { class: 'value' }, s.dso == null ? '–' : [String(s.dso), h('small', {}, ' days')]), h('div', { class: 'foot' }, s.averageDaysToPay == null ? 'No paid invoices yet' : `Customers take ${s.averageDaysToPay} days to pay on average`))),
    h('div', { class: 'grid two' },
      h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'Billed and collected'),
        h('div', { class: 'legend' }, h('span', {}, h('i', { style: 'background:var(--series-b)' }), 'Billed'), h('span', {}, h('i', { style: 'background:var(--series-a)' }), 'Collected'))),
        h('div', { class: 'body' }, barChart(trimMonths(o.cash).map(m => ({ label: monthLabel(m.month), title: `${MONTHS[Number(m.month.slice(5)) - 1]} ${m.month.slice(0, 4)}`, values: [m.invoiced, m.collected] })),
          [{ name: 'Billed', color: 'var(--series-b)' }, { name: 'Collected', color: 'var(--series-a)' }], cur, { label: 'Billed and collected by month' }))),
      h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'Who owes what, by age'), h('a', { class: 'note', href: '#/reports' }, 'Full report')), h('div', { class: 'body' }, agingBlock(o.aging, cur)))),
    h('div', { class: 'grid two even' },
      h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'Needs attention'), h('a', { class: 'note', href: '#/invoices?state=overdue' }, 'All overdue')),
        o.attention.length ? h('div', { class: 'list', style: 'margin-top:12px' }, o.attention.map(i => h('a', { href: '#/invoices/' + i.id }, h('span', { class: 'dot bad' }),
          h('span', { class: 'grow' }, h('b', {}, i.customerName), h('span', {}, `${i.number} · ${plural(i.daysOverdue, 'day')} overdue`)), h('b', { class: 'num' }, money(i.balance, i.currency)))))
          : h('div', { class: 'empty' }, h('b', {}, 'Nothing overdue'), 'Reminders go out on their own when an invoice runs late.')),
      h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'Expected cash, next 8 weeks'), h('span', { class: 'note' }, money(o.forecast.total, cur) + ' owed')),
        h('div', { class: 'body' }, o.forecast.total ? barChart(o.forecast.weeks.map(w => ({ label: day(w.start, false), title: 'Week of ' + day(w.start), values: [w.expected], extra: [['Invoices', String(w.count)]].concat(w.late ? [['Already late', money(w.late, cur)]] : []) })),
          [{ name: 'Expected', color: 'var(--series-a)' }], cur, { height: 200, label: 'Expected cash by week' }) : h('div', { class: 'empty' }, 'No money is owed, so there is nothing to forecast.')))),
    h('div', { class: 'card', style: 'margin-top:16px' }, h('div', { class: 'card-head' }, h('h2', {}, 'Recent activity')),
      o.activity.length ? h('div', { class: 'list', style: 'margin-top:12px' }, o.activity.map(e => h('a', { href: '#/invoices/' + e.invoiceId }, h('span', { class: 'dot ' + (EVENT_TONE[e.kind] || '') }),
        h('span', { class: 'grow' }, h('b', {}, e.detail), h('span', {}, `${e.invoiceNumber || 'Draft'} · ${e.customerName}`)), h('span', { class: 'muted small hide-sm' }, stamp(e.at)))))
        : h('div', { class: 'empty' }, 'Nothing has happened yet.')),
  ]);
}

// ---------- invoices ----------
async function invoiceList(params) {
  const all = await get('/invoices');
  let tab = params.get('state') || 'all';
  let q = (params.get('q') || '').toLowerCase();
  const remember = () => keepInAddress('#/invoices', { state: tab === 'all' ? '' : tab, q });
  const tabs = [['all', 'All'], ['draft', 'Drafts'], ['unpaid', 'Unpaid'], ['overdue', 'Overdue'], ['paid', 'Paid'], ['void', 'Void']];
  const matches = (i, t) => t === 'all' || (t === 'unpaid' ? i.status === 'open' : i.state === t);
  const body = h('div', { class: 'card table-wrap' });
  const tabBar = h('div', { class: 'tabs', role: 'tablist', 'aria-label': 'Invoices by status' });
  const PAGE = 200;
  let shown = PAGE, typing;
  const filter = () => { shown = PAGE; remember(); draw(); };
  function draw() {
    drawTabs(tabBar, tabs.map(([k, label]) => [k, label, all.filter(i => matches(i, k)).length]), tab,
      k => { tab = k; filter(); });
    const rows = all.filter(i => matches(i, tab) && (!q || (i.number || 'draft').toLowerCase().includes(q) || i.customerName.toLowerCase().includes(q) || i.poNumber.toLowerCase().includes(q)));
    fill(body, rows.length ? [h('table', { class: 'table' },
      h('thead', {}, h('tr', {}, h('th', {}, 'Invoice'), h('th', {}, 'Customer'), h('th', { class: 'hide-sm' }, 'Issued'), h('th', {}, 'Due'), h('th', {}, 'Status'), h('th', { class: 'num' }, 'Total'), h('th', { class: 'num hide-sm' }, 'Balance'))),
      h('tbody', {}, rows.slice(0, shown).map(i => h('tr', rowTo('#/invoices/' + i.id),
        h('td', { class: 'strong' }, h('a', { href: '#/invoices/' + i.id }, i.number || 'Draft')), h('td', {}, i.customerName), h('td', { class: 'muted hide-sm' }, day(i.issueDay)),
        h('td', {}, day(i.dueDay), i.status === 'open' ? h('div', { class: 'small ' + (i.state === 'overdue' ? 'error-text' : 'muted') }, relative(i.dueDay)) : null),
        h('td', {}, pill(i.state)), h('td', { class: 'num strong' }, money(i.total, i.currency)), h('td', { class: 'num hide-sm' }, i.status === 'open' ? money(i.balance, i.currency) : '–'))))),
      rows.length > shown ? h('div', { class: 'more' }, h('span', { class: 'muted' }, `${shown.toLocaleString()} of ${rows.length.toLocaleString()} shown`), h('button', { class: 'btn', onclick: () => {
        const next = shown; shown += PAGE * 2; draw(); body.querySelectorAll('tbody a')[next]?.focus({ preventScroll: true });
      } }, 'Show more')) : null]
      : h('div', { class: 'empty' }, h('b', {}, all.length ? 'No invoices match' : 'No invoices yet'), all.length ? 'Try another filter or search.' : 'Create your first invoice to start getting paid.',
        all.length ? null : h('div', {}, h('a', { class: 'btn primary', href: '#/invoices/new' }, 'New invoice'))));
  }
  shell('invoices', [
    head('Invoices', `${plural(all.length, 'invoice')}`, [
      h('button', { class: 'btn', onclick: invoicesDialog }, icon('down'), 'Export CSV'),
      h('a', { class: 'btn primary', href: '#/invoices/new' }, icon('plus'), 'New invoice')]),
    h('div', { class: 'toolbar' }, tabBar, h('input', { type: 'search', placeholder: 'Search number, customer or PO', 'aria-label': 'Search invoices', value: q, oninput: e => { q = e.target.value.trim().toLowerCase(); clearTimeout(typing); typing = setTimeout(filter, all.length > 2000 ? 150 : 0); } })),
    body]);
  draw();
}
// Downloads go through fetch so a failure can be explained on the page, then are handed to the browser as a file.
function saveAs(blob, name) {
  const url = URL.createObjectURL(blob);
  const a = h('a', { href: url, download: name });
  document.body.append(a); a.click(); a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}
async function download(path, name) {
  const text = await act(() => get(path));
  if (text != null) saveCsv(text, name);
}
/** Excel reads a CSV in the computer's old regional encoding, turning "Café" into "CafÃ©", unless the file starts with this mark. */
const saveCsv = (text, name) => saveAs(new Blob(['\uFEFF', text], { type: 'text/csv;charset=utf-8' }), name);
/** The same for a file that is not text, such as a backup: the bytes are kept exactly as sent. */
async function downloadFile(path, name) {
  await act(async () => {
    let res;
    try { res = await fetch('/api' + path, { headers: whose() }); }
    catch { throw new ApiError('Cannot reach the server. Is remit still running?', 0); }
    if (res.status === 401) { signedOut(); throw new ApiError('Sign in first', 401); }
    if (!res.ok) throw new ApiError(((await res.json().catch(() => null)) || {}).error || 'The download failed', res.status);
    saveAs(await res.blob(), name);
  });
}
function sheet(d) {
  const i = d.invoice, cur = i.currency, p = d.parties;
  const tone = { paid: 'good', overdue: 'bad', partial: 'warn', draft: '', void: '' }[i.state] ?? 'info';
  const label = { paid: 'Paid', void: 'Void', draft: 'Draft', partial: 'Partly paid', overdue: `Overdue by ${plural(i.daysOverdue, 'day')}` }[i.state] || 'Due ' + day(i.dueDay);
  const lines = text => String(text || '').split('\n').flatMap((l, k) => k ? [h('br'), l] : [l]);
  return h('div', { class: 'sheet' },
    h('header', {}, h('div', {}, h('div', { class: 'biz' }, p.businessName), h('div', { class: 'addr' }, lines(p.businessAddress)), h('div', { class: 'addr' }, p.businessEmail), p.taxNumber ? h('div', { class: 'addr tax' }, 'Tax number ' + p.taxNumber) : null),
      h('div', { class: 'meta' }, h('div', { class: 'doc' }, 'Invoice'), h('div', { class: 'no' }, i.number || 'Draft'), h('span', { class: 'pill ' + tone }, label))),
    h('section', { class: 'parties' }, h('div', {}, h('h2', {}, 'Billed to'), h('div', { class: 'who' }, p.customerName), h('div', { class: 'addr' }, lines(p.customerAddress))),
      h('div', { class: 'dates' }, h('div', {}, h('span', {}, 'Issued'), h('b', {}, day(i.issueDay))), h('div', {}, h('span', {}, 'Due'), h('b', {}, day(i.dueDay))), i.poNumber ? h('div', {}, h('span', {}, 'PO number'), h('b', {}, i.poNumber)) : null)),
    h('table', {}, h('thead', {}, h('tr', {}, h('th', {}, 'Description'), h('th', { class: 'num' }, 'Qty'), h('th', { class: 'num' }, 'Unit price'), h('th', { class: 'num' }, 'Tax'), h('th', { class: 'num' }, 'Amount'))),
      h('tbody', {}, d.lines.map(l => h('tr', {}, h('td', {}, l.description, h('span', { class: 'how' }, `${qty(l.qtyMilli)} × ${money(l.unitMinor, cur)}` + (l.taxBp ? `, plus ${pct(l.taxBp)} tax` : ''))), h('td', { class: 'num' }, qty(l.qtyMilli)), h('td', { class: 'num' }, money(l.unitMinor, cur)), h('td', { class: 'num' }, l.taxBp ? pct(l.taxBp) : '–'), h('td', { class: 'num' }, money(l.amount, cur)))))),
    h('section', { class: 'sums' },
      h('div', {}, h('span', {}, 'Subtotal'), h('span', {}, money(i.subtotal, cur))),
      i.discountAmount ? h('div', {}, h('span', {}, i.discount.kind === 'percent' ? `Discount (${pct(i.discount.value)})` : 'Discount'), h('span', {}, '−' + money(i.discountAmount, cur))) : null,
      d.taxGroups.map(g => h('div', {}, h('span', {}, `Tax ${pct(g.taxBp)} on ${money(g.base, cur)}`), h('span', {}, money(g.tax, cur)))),
      h('div', { class: 'total' }, h('span', {}, 'Total'), h('span', {}, money(i.total, cur))),
      i.paid ? h('div', {}, h('span', {}, 'Paid'), h('span', {}, '−' + money(i.paid, cur))) : null,
      i.status === 'open' ? h('div', { class: 'due' }, h('span', {}, 'Amount due'), h('span', {}, money(i.balance, cur))) : null),
    i.notes ? h('section', { class: 'notes' }, h('h2', {}, 'Notes'), h('p', {}, lines(i.notes))) : null);
}
/** A draft the editor saved but left for its own page to issue, because that page has a question to ask first. */
let issueNext = null;
async function invoiceDetail(id) {
  const d = await get('/invoices/' + id);
  const i = d.invoice, cur = i.currency;
  const post = (path, body, done) => act(() => api('POST', `/invoices/${id}/${path}`, body), done).then(r => { if (r) reload(); });
  const duplicate = async () => { const r = await act(() => api('POST', `/invoices/${id}/duplicate`), 'Draft copy created'); if (r) location.hash = '#/invoices/' + r.invoice.id; };
  const buttons = [];
  // A draft can sit for weeks. Issued as written it would be overdue the moment it arrives, so ask first.
  const issue = deliver => {
    const done = deliver ? 'Invoice issued and emailed' : 'Invoice issued';
    if (i.dueDay >= state.meta.today) return post('send', { deliver }, done);
    const days = dayNumber(i.dueDay) - dayNumber(i.issueDay);
    const redate = h('input', { type: 'checkbox', checked: true });
    dialog({ title: 'This draft is already past due', submit: deliver ? 'Issue and email' : 'Issue', body: [
      h('p', {}, `It is dated ${day(i.issueDay)} and was due ${day(i.dueDay)}. Issued as it is, the customer receives an overdue invoice.`),
      h('label', { class: 'check' }, redate, `Date it today instead, due ${day(addDays(state.meta.today, days))}`)],
      onSubmit: async () => { await api('POST', `/invoices/${id}/send`, { deliver, redate: redate.checked }); toast(done); reload(); } });
  };
  if (i.status === 'draft') {
    buttons.push(h('button', { class: 'btn primary', disabled: !d.customer.email, title: d.customer.email ? '' : 'This customer has no email address', onclick: () => issue(true) }, icon('send'), 'Issue and email'),
      h('div', { class: 'split' }, h('button', { class: 'btn', onclick: () => issue(false) }, 'Issue only'), h('a', { class: 'btn', href: `#/invoices/${id}/edit` }, icon('edit'), 'Edit')),
      h('button', { class: 'btn ghost danger', onclick: () => confirmDialog('Delete this draft?', 'The draft is removed for good. It has no number, so nothing is missing from your sequence.', 'Delete draft', async () => { await api('DELETE', '/invoices/' + id); toast('Draft deleted'); location.hash = '#/invoices'; }) }, 'Delete draft'));
  }
  if (i.status === 'open') {
    const wasEmailed = d.events.some(e => e.kind === 'emailed');
    buttons.push(h('button', { class: 'btn primary', onclick: () => paymentDialog(d, reload) }, icon('plus'), 'Record payment'),
      h('button', { class: 'btn', disabled: !d.customer.email, title: d.customer.email ? '' : 'This customer has no email address', onclick: () => dialog({ title: wasEmailed ? 'Email this invoice again?' : 'Email this invoice?', submit: 'Send email',
        body: h('p', {}, `${i.number} goes to ${d.customer.email} with a link to the invoice.`),
        onSubmit: async () => { const r = await api('POST', `/invoices/${id}/email`); toast(r.events.find(e => e.kind.startsWith('email')).detail); reload(); } }) }, icon('send'), wasEmailed ? 'Email again' : 'Email invoice'),
      h('div', { class: 'split' },
        h('button', { class: 'btn', onclick: async () => { try { await navigator.clipboard.writeText(d.link); toast('Customer link copied'); } catch { dialog({ title: 'Customer link', body: h('input', { type: 'text', readonly: true, value: d.link, onfocus: e => e.target.select() }) }); } } }, icon('link'), 'Copy link'),
        h('button', { class: 'btn', onclick: duplicate }, 'Duplicate')),
      h('button', { class: 'btn ghost danger', disabled: i.paid > 0, title: i.paid > 0 ? 'Remove the payments first' : '', onclick: () => confirmDialog(`Void ${i.number}?`, 'A void invoice stays on record with its number but is no longer owed. This cannot be undone.', 'Void invoice', async () => { await api('POST', `/invoices/${id}/void`); toast('Invoice voided'); reload(); }) }, 'Void invoice'));
  }
  if (i.status === 'paid' || i.status === 'void') {
    buttons.push(h('button', { class: 'btn', onclick: duplicate }, 'Duplicate as a new draft'));
  }
  const pauseDialog = () => {
    const soon = new Date(state.meta.today + 'T00:00:00Z'); soon.setUTCDate(soon.getUTCDate() + 7);
    const next = new Date(state.meta.today + 'T00:00:00Z'); next.setUTCDate(next.getUTCDate() + 1);
    const until = h('input', { type: 'date', required: true, value: soon.toISOString().slice(0, 10), min: next.toISOString().slice(0, 10) });
    dialog({ title: 'Pause reminders', submit: 'Pause', hint: 'The invoice stays overdue in your reports. When the pause ends, one reminder is sent.',
      body: h('label', { class: 'field' }, h('span', {}, 'The customer has promised to pay by'), until),
      onSubmit: async () => { await api('POST', `/invoices/${id}/pause`, { until: until.value }); toast('Reminders paused'); reload(); } });
  };
  const dueLine = i.status === 'open' ? `Due ${day(i.dueDay)} · ${relative(i.dueDay)}` : i.status === 'paid' ? `Paid ${day(i.paidDay)}` : i.status === 'draft' ? 'Not issued yet' : 'No longer owed';
  shell('invoices', [
    head(i.number || 'Draft invoice', h('span', {}, h('a', { href: '#/customers/' + i.customerId, style: 'text-decoration:underline' }, i.customerName)), [pill(i.state)], ['#/invoices', 'Invoices']),
    h('div', { class: 'detail' }, sheet(d),
      h('div', { class: 'aside' },
        h('div', { class: 'card due-card' }, h('div', { class: 'muted small strong' }, i.status === 'open' ? 'Amount due' : i.status === 'paid' ? 'Paid in full' : 'Total'),
          h('div', { class: 'amount' }, money(i.status === 'open' ? i.balance : i.total, cur)), h('div', { class: i.state === 'overdue' ? 'error-text' : 'muted' }, dueLine),
          i.remindersPausedUntil
            ? h('div', { class: 'muted small', style: 'margin-top:8px' }, `Reminders paused until ${day(i.remindersPausedUntil, false)} · `,
                h('button', { class: 'linkish', onclick: () => post('pause', { until: null }, 'Reminders resumed') }, 'Resume'))
            : i.status === 'open' && !d.customer.email ? h('div', { class: 'small error-text', style: 'margin-top:8px' }, 'No reminders can be sent: ', h('a', { href: '#/customers/' + d.customer.id, style: 'text-decoration:underline' }, 'add an email address'), '.')
            : d.nextReminder ? h('div', { class: 'muted small', style: 'margin-top:8px' }, `Next reminder ${relative(d.nextReminder.day)} (${day(d.nextReminder.day, false)}) · `,
                h('button', { class: 'linkish', onclick: pauseDialog }, 'Pause')) : null,
          h('div', { class: 'btns' }, buttons),
          i.status === 'draft' ? null : h('div', { class: 'muted small', style: 'margin-top:12px' }, 'Customer link sent to the wrong person? ',
            h('button', { class: 'linkish', onclick: () => confirmDialog('Replace the customer link?', `The link already sent for ${i.number} stops working at once. Send the customer the new one, by email or by copying it.`, 'Replace link',
              async () => { await api('POST', `/invoices/${id}/link`); toast('Link replaced'); reload(); }) }, 'Replace it'))),
        d.payments.length ? h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'Payments')),
          h('div', { class: 'list', style: 'margin-top:12px' }, d.payments.map(p => h('div', {}, h('span', { class: 'grow' }, h('b', {}, money(p.amount, cur)), h('span', {}, `${day(p.day)} · ${p.method}${p.bankLineId ? ' · from the bank' : ''}`)),
            h('button', { class: 'icon-btn', 'aria-label': `Remove the payment of ${money(p.amount, cur)} on ${day(p.day)}`, title: 'Remove this payment', onclick: () => confirmDialog('Remove this payment?', `${money(p.amount, cur)} will be owed again on ${i.number}.` + (p.bankLineId ? ' The bank deposit goes back to the review list.' : ''), 'Remove payment', async () => { await api('DELETE', '/payments/' + p.id); toast('Payment removed'); reload(); }) }, icon('trash')))))) : null,
        h('div', { class: 'card' }, h('div', { class: 'card-head', style: 'padding-bottom:12px' }, h('h2', {}, 'History')),
          h('div', { class: 'timeline' }, d.events.map(e => h('div', { class: EVENT_TONE[e.kind] || '' }, e.detail, h('time', {}, stamp(e.at)))))))),
  ]);
  if (issueNext === id && i.status === 'draft') issue(!!d.customer.email);
  issueNext = null;
}
function paymentDialog(d, done) {
  const i = d.invoice, cur = i.currency;
  const amount = h('input', { type: 'text', inputmode: 'decimal', value: plain(i.balance, cur), required: true });
  const date = h('input', { type: 'date', value: state.meta.today, max: addDays(state.meta.today, 1) });
  const method = h('select', {}, ['bank transfer', 'card', 'cash', 'cheque', 'other'].map(m => h('option', {}, m)));
  const reference = h('input', { type: 'text', placeholder: 'Optional', maxlength: '200' });
  dialog({ title: 'Record a payment', hint: `${i.number} · ${money(i.balance, cur)} owed`, submit: 'Record payment',
    body: [h('div', { class: 'row' }, field(`Amount (${cur})`, amount), field('Date received', date)), h('div', { class: 'row' }, field('Method', method), field('Reference', reference))],
    onSubmit: async () => {
      const minor = parseMoney(amount.value, cur);
      if (minor == null) throw new Error('Enter the amount as a number, like 1250.00');
      await api('POST', `/invoices/${i.id}/payments`, { amount: minor, day: date.value || undefined, method: method.value, reference: reference.value });
      toast('Payment recorded'); done();
    } });
  amount.select();
}

/** The whole number in a box. An empty box is a question to ask, not a 0 to save. */
function whole(el, label) {
  const n = Number(el.value);
  if (el.value.trim() === '' || !Number.isInteger(n)) throw new Error(`${label} must be a whole number`);
  return n;
}

// A line-item editor shared by invoices and recurring schedules.
function lineEditor(initial, cur, defaultTaxBp, onChange) {
  const tbody = h('tbody');
  const rows = [];
  function addRow(line) {
    // `typed` is a row carried over from another editor, exactly as it stood, half-finished or not.
    const typed = line && line.typed;
    const row = {
      description: h('input', { type: 'text', placeholder: 'What was delivered', value: typed ? typed.description : line ? line.description : '', 'aria-label': 'Description', maxlength: '500' }),
      qty: h('input', { type: 'text', class: 'num', inputmode: 'decimal', value: typed ? typed.qty : line ? qty(line.qtyMilli) : '1', 'aria-label': 'Quantity' }),
      unit: h('input', { type: 'text', class: 'num', inputmode: 'decimal', value: typed ? typed.unit : line ? plain(line.unitMinor, cur) : '', placeholder: '0.00', 'aria-label': 'Unit price' }),
      tax: h('input', { type: 'text', class: 'num', inputmode: 'decimal', value: typed ? typed.tax : String((line ? line.taxBp : defaultTaxBp) / 100), 'aria-label': 'Tax percent' }),
      amount: h('td', { class: 'num amt' }, '–'),
    };
    row.tr = h('tr', {}, h('td', {}, row.description), h('td', { style: 'width:90px', 'data-label': 'Qty' }, row.qty), h('td', { style: 'width:130px', 'data-label': `Price (${cur})` }, row.unit), h('td', { style: 'width:84px', 'data-label': 'Tax %' }, row.tax), row.amount,
      h('td', { style: 'width:36px' }, h('button', { class: 'icon-btn', type: 'button', 'aria-label': 'Remove line', onclick: () => { rows.splice(rows.indexOf(row), 1); row.tr.remove(); if (!rows.length) addRow(); onChange(); } }, icon('x'))));
    for (const k of ['description', 'qty', 'unit', 'tax']) row[k].addEventListener('input', onChange);
    rows.push(row); tbody.append(row.tr);
    return row;
  }
  (initial && initial.length ? initial : [null]).forEach(addRow);
  const el = h('div', {}, h('table', { class: 'lines' },
    h('thead', {}, h('tr', {}, h('th', {}, 'Description'), h('th', { class: 'num' }, 'Qty'), h('th', { class: 'num' }, `Unit price (${cur})`), h('th', { class: 'num' }, 'Tax %'), h('th', { class: 'num' }, 'Amount'), h('th'))), tbody),
    h('button', { class: 'btn sm', type: 'button', style: 'margin-top:10px', onclick: () => { addRow().description.focus(); onChange(); } }, icon('plus'), 'Add line'));
  return {
    el,
    /** Returns the lines, or throws with the first problem. Blank trailing rows are ignored. */
    read() {
      const out = [];
      rows.forEach((r, n) => {
        const blank = !r.description.value.trim() && !r.unit.value.trim();
        if (blank && rows.length > 1) return;
        const q = parseDecimal(r.qty.value, 3), u = parseMoney(r.unit.value, cur), t = parseDecimal(r.tax.value || '0', 2);
        if (!r.description.value.trim()) throw new Error(`Line ${n + 1} needs a description`);
        if (q == null || q <= 0) throw new Error(`Line ${n + 1}: quantity must be a number above 0 (up to 3 decimals)`);
        if (u == null) throw new Error(`Line ${n + 1}: enter the unit price as a number`);
        if (t == null || t > 10000) throw new Error(`Line ${n + 1}: tax must be a percentage from 0 to 100`);
        out.push({ description: r.description.value.trim(), qtyMilli: q, unitMinor: u, taxBp: t });
      });
      return out;
    },
    /** Every row as text, to fill a new editor when the customer changes. Amounts are never converted: 100.00 dollars
     *  carried over as minor units would come back as 10,000 yen. */
    typed: () => rows.map(r => ({ typed: { description: r.description.value, qty: r.qty.value, unit: r.unit.value, tax: r.tax.value } })),
    setAmounts(amounts) {
      let k = 0;
      rows.forEach(r => { const blank = !r.description.value.trim() && !r.unit.value.trim(); r.amount.textContent = (blank && rows.length > 1) || amounts[k] == null ? '–' : money(amounts[k++], cur); });
    },
  };
}
function discountInputs(discount, cur, onChange, typed) {
  const kind = h('select', { 'aria-label': 'Discount type', onchange: () => { value.disabled = kind.value === 'none'; onChange(); } },
    [['none', 'No discount'], ['percent', 'Percent off'], ['fixed', `Amount off (${cur})`]].map(([v, l]) => h('option', { value: v, selected: discount && discount.kind === v }, l)));
  const value = h('input', { type: 'text', class: 'num', inputmode: 'decimal', 'aria-label': 'Discount value', disabled: !discount || discount.kind === 'none',
    value: !discount || discount.kind === 'none' ? '' : discount.kind === 'percent' ? String(discount.value / 100) : plain(discount.value, cur), oninput: onChange });
  if (typed) { kind.value = typed.kind; value.value = typed.value; value.disabled = typed.kind === 'none'; }
  return { kind, value, typed: () => ({ kind: kind.value, value: value.value }), read() {
    if (kind.value === 'none') return { kind: 'none', value: 0 };
    const v = kind.value === 'percent' ? parseDecimal(value.value, 2) : parseMoney(value.value, cur);
    if (v == null) throw new Error(kind.value === 'percent' ? 'Enter the discount as a percentage, like 10' : 'Enter the discount as an amount');
    return { kind: kind.value, value: v };
  } };
}
async function loadCustomers() { return (await get('/customers')).map(c => c.customer); }

async function invoiceEditor(id, params) {
  const [customers, settings, existing] = await Promise.all([loadCustomers(), get('/settings'), id ? get('/invoices/' + id) : null]);
  if (existing && existing.invoice.status !== 'draft') { location.hash = '#/invoices/' + id; return; }
  // The list holds active customers only. Falling back to the first of them would quietly bill someone else.
  if (existing && existing.customer.archived) {
    shell('invoices', [head('Edit draft', null, null, ['#/invoices/' + id, 'Back to the draft']), h('div', { class: 'card empty' }, h('b', {}, `${existing.customer.name} is archived`),
      'Restore the customer to edit or issue this draft.', h('div', {}, h('a', { class: 'btn primary', href: '#/customers/' + existing.customer.id }, 'Open the customer')))]);
    return;
  }
  if (!customers.length) {
    shell('invoices', [head('New invoice', null, null, ['#/invoices', 'Invoices']), h('div', { class: 'card empty' }, h('b', {}, 'Add a customer first'), 'An invoice needs someone to bill.', h('div', {}, h('button', { class: 'btn primary', onclick: () => customerDialog(null, () => route()) }, 'New customer')))]);
    return;
  }
  const preset = Number(params.get('customer')) || (existing ? existing.invoice.customerId : customers[0].id);
  let customer = customers.find(c => c.id === preset) || customers[0];
  const error = h('p', { class: 'error-text', role: 'alert' });
  const totals = h('div', { class: 'totals' });
  const issue = h('input', { type: 'date', value: existing ? existing.invoice.issueDay : state.meta.today });
  const due = h('input', { type: 'date', value: existing ? existing.invoice.dueDay : addDays(state.meta.today, customer.termsDays) });
  let dueTouched = !!existing;
  due.addEventListener('input', () => { dueTouched = true; });
  issue.addEventListener('input', () => { if (!dueTouched && issue.value) due.value = addDays(issue.value, customer.termsDays); });
  const notes = h('textarea', { rows: '3', placeholder: 'Shown on the invoice. Optional.', maxlength: '2000' }, existing ? existing.invoice.notes : '');
  const po = h('input', { type: 'text', maxlength: '60', placeholder: 'Optional', value: existing ? existing.invoice.poNumber : '' });
  const linesHost = h('div');
  let editor, discount, timer, seq = 0;
  const typed = () => JSON.stringify([customer.id, issue.value, due.value, po.value, notes.value, editor.typed(), discount.typed()]);
  let asLoaded;
  function collect() { return { customerId: customer.id, issueDay: issue.value || undefined, dueDay: due.value || undefined, lines: editor.read(), discount: discount.read(), notes: notes.value, poNumber: po.value }; }
  function preview() {
    clearTimeout(timer);
    timer = setTimeout(async () => {
      const mine = ++seq;
      let input;
      // A half-typed line is not a mistake yet: problems with the form are reported when it is saved.
      try { input = collect(); error.textContent = ''; } catch { return; }
      try {
        const t = await api('POST', '/preview', { lines: input.lines, discount: input.discount });
        if (mine !== seq) return;
        const cur = customer.currency;
        editor.setAmounts(t.lineAmounts);
        fill(totals, h('div', {}, h('span', {}, 'Subtotal'), h('span', {}, money(t.subtotal, cur))),
          t.discount ? h('div', {}, h('span', {}, 'Discount'), h('span', {}, '−' + money(t.discount, cur))) : null,
          t.taxGroups.map(g => h('div', {}, h('span', {}, `Tax ${pct(g.taxBp)}`), h('span', {}, money(g.tax, cur)))),
          h('div', { class: 'grand' }, h('span', {}, 'Total'), h('span', {}, money(t.total, cur))));
      } catch (e) { if (mine === seq) error.textContent = e.message; }
    }, 180);
  }
  const discountHost = h('div', { class: 'row', style: 'grid-template-columns:minmax(0,1fr) 120px' });
  function mount(lines, disc, typedDiscount) {
    editor = lineEditor(lines, customer.currency, settings.defaultTaxBp, preview);
    discount = discountInputs(disc, customer.currency, preview, typedDiscount);
    fill(linesHost, editor.el);
    fill(discountHost, discount.kind, discount.value);
    // Whatever stood here was worked out for the last customer, perhaps in another currency.
    fill(totals, h('div', { class: 'grand' }, h('span', {}, 'Total'), h('span', {}, money(0, customer.currency))));
    preview();
  }
  const pick = h('select', { onchange: () => {
    customer = customers.find(c => c.id === Number(pick.value));
    if (!dueTouched) due.value = addDays(issue.value || state.meta.today, customer.termsDays);
    mount(editor.typed(), null, discount.typed());
  } }, customers.map(c => h('option', { value: c.id, selected: c.id === customer.id }, `${c.name} (${c.currency})`)));
  let saving = false;
  async function save(thenSend) {
    if (saving) return;              // "Save draft" then "Save and issue" is two buttons but still one invoice
    saving = true;
    try { await saveOnce(thenSend); } finally { saving = false; }
  }
  async function saveOnce(thenSend) {
    let input;
    try { input = collect(); } catch (e) { error.textContent = e.message; return; }
    const saved = await act(() => id ? api('PUT', '/invoices/' + id, input) : api('POST', '/invoices', input));
    if (!saved) return;
    unsaved = null;
    const newId = saved.invoice.id;
    if (thenSend && saved.invoice.dueDay < state.meta.today) { issueNext = newId; location.hash = '#/invoices/' + newId; return; }
    if (thenSend) {
      const sent = await act(() => api('POST', `/invoices/${newId}/send`, { deliver: !!customer.email }), customer.email ? 'Invoice issued and emailed' : 'Invoice issued');
      if (!sent) { location.hash = '#/invoices/' + newId; return; }
    } else toast('Draft saved');
    location.hash = '#/invoices/' + newId;
  }
  shell('invoices', [
    head(id ? 'Edit draft' : 'New invoice', 'A draft has no number until it is issued.', null, id ? ['#/invoices/' + id, 'Back to the draft'] : ['#/invoices', 'Invoices']),
    h('div', { class: 'card' }, h('div', { class: 'body stack' },
      h('div', { class: 'row' }, field('Customer', pick), field('Issue date', issue), field('Due date', due), field('PO number', po, 'theirs')),
      linesHost,
      h('div', { class: 'grid two even', style: 'margin:0;align-items:start' }, h('div', { class: 'stack' }, field('Discount', discountHost), field('Notes', notes)), totals),
      error,
      h('div', { style: 'display:flex;gap:8px;justify-content:flex-end;flex-wrap:wrap' }, h('a', { class: 'btn ghost', href: id ? '#/invoices/' + id : '#/invoices' }, 'Cancel'),
        h('button', { class: 'btn', onclick: () => save(false) }, 'Save draft'), h('button', { class: 'btn primary', onclick: () => save(true) }, icon('send'), 'Save and issue')))),
  ]);
  mount(existing ? existing.lines : null, existing ? existing.invoice.discount : null);
  asLoaded = typed();
  unsaved = () => typed() !== asLoaded;
}

// ---------- customers ----------
async function customerDialog(c, done) {
  const defaults = c ? null : await act(() => get('/settings'));
  if (!c && !defaults) return;
  const name = h('input', { type: 'text', value: c ? c.name : '', required: true, maxlength: '200' });
  const email = h('input', { type: 'email', value: c ? c.email : '', placeholder: 'accounts@example.com' });
  const currency = h('input', { type: 'text', value: c ? c.currency : defaults.currency, maxlength: '3', style: 'text-transform:uppercase' });
  const terms = h('input', { type: 'number', min: '0', max: '365', value: c ? c.termsDays : defaults.defaultTermsDays });
  const address = h('textarea', { rows: '3', maxlength: '500' }, c ? c.address : '');
  const notes = h('textarea', { rows: '2', maxlength: '2000', placeholder: 'Private. Never shown to the customer.' }, c ? c.notes : '');
  dialog({ title: c ? 'Edit customer' : 'New customer', submit: c ? 'Save changes' : 'Add customer',
    body: [field('Name', name), field('Email', email, 'invoices and reminders go here'), h('div', { class: 'row' }, field('Currency', currency), field('Payment terms', terms, 'days')), field('Billing address', address), field('Notes', notes)],
    onSubmit: async () => {
      const input = { name: name.value, email: email.value, currency: currency.value.toUpperCase(), termsDays: whole(terms, 'Payment terms'), address: address.value, notes: notes.value };
      const saved = c ? await api('PUT', '/customers/' + c.id, input) : await api('POST', '/customers', input);
      toast(c ? 'Customer saved' : 'Customer added'); done(saved);
    } });
  name.focus();
}
function lateChip(n) {
  if (n == null) return h('span', { class: 'muted' }, 'No history');
  if (n <= 0) return h('span', { class: 'pill good plain' }, n === 0 ? 'On time' : `${-n}d early`);
  return h('span', { class: 'pill plain ' + (n > 14 ? 'bad' : 'warn') }, `${n}d late`);
}
/** Reads customers out of a spreadsheet. A name already here is left alone, so a corrected file can simply be imported again. */
function importCustomers() {
  const file = h('input', { type: 'file', accept: '.csv,text/csv,text/plain' });
  dialog({ title: 'Import customers', submit: 'Import', hint: 'From a spreadsheet saved as CSV.',
    body: [field('File', file), h('p', { class: 'muted small' }, 'The first row names the columns. Only “name” is needed; “email”, “address”, “currency”, “terms” and “notes” are read when they are there. Customers already here are left as they are.')],
    onSubmit: async () => {
      if (!file.files[0]) throw new Error('Choose a file');
      if (file.files[0].size > 3 * 1024 * 1024) throw new Error('That file is larger than 3 MB');
      const r = await api('POST', '/customers/import', { csv: await statementText(file.files[0]) });
      toast(`${plural(r.added, 'customer')} added` + (r.existing ? `, ${r.existing} already here` : ''));
      await reload();
      if (r.errors.length) dialog({ title: 'Some rows were skipped', body: h('pre', { class: 'msg' }, r.errors.join('\n')) });
    } });
}
async function customerList(params) {
  const all = await get('/customers?archived=1');
  let showArchived = params.get('archived') === '1', q = (params.get('q') || '').toLowerCase();
  const remember = () => keepInAddress('#/customers', { archived: showArchived ? '1' : '', q });
  const body = h('div', { class: 'card table-wrap' });
  function draw() {
    const rows = all.filter(c => (showArchived || !c.customer.archived) && (!q || (c.customer.name + ' ' + c.customer.email).toLowerCase().includes(q)));
    fill(body, rows.length ? h('table', { class: 'table' },
      h('thead', {}, h('tr', {}, h('th', {}, 'Customer'), h('th', { class: 'hide-sm' }, 'Email'), h('th', {}, 'Usually pays'), h('th', { class: 'num hide-sm' }, 'Invoices'), h('th', { class: 'num' }, 'Outstanding'), h('th', { class: 'num hide-sm' }, 'Overdue'))),
      h('tbody', {}, rows.map(c => h('tr', rowTo('#/customers/' + c.customer.id),
        h('td', { class: 'strong' }, h('a', { href: '#/customers/' + c.customer.id }, c.customer.name), c.customer.archived ? h('span', { class: 'pill plain', style: 'margin-left:8px' }, 'Archived') : null),
        h('td', { class: 'muted hide-sm' }, c.customer.email || 'No email'), h('td', {}, lateChip(c.averageDaysLate)), h('td', { class: 'num hide-sm' }, c.invoiceCount),
        h('td', { class: 'num strong' }, money(c.outstanding, c.customer.currency)), h('td', { class: 'num hide-sm ' + (c.overdue ? 'error-text' : 'muted') }, c.overdue ? money(c.overdue, c.customer.currency) : '–')))))
      : h('div', { class: 'empty' }, h('b', {}, q ? 'No customers match' : 'No customers yet'), q ? (showArchived || !all.some(c => c.customer.archived) ? 'Try part of a name or email address.' : 'Try part of a name or email address, or show archived customers.') : 'Add the people and companies you bill.'));
  }
  shell('customers', [
    head('Customers', plural(all.filter(c => !c.customer.archived).length, 'customer'), [all.length ? h('button', { class: 'btn', onclick: () => download('/export/customers.csv', `customers-${state.meta.today}.csv`) }, icon('down'), 'Export CSV') : null, h('button', { class: 'btn', onclick: importCustomers }, 'Import'), h('button', { class: 'btn primary', onclick: () => customerDialog(null, c => location.hash = '#/customers/' + c.id) }, icon('plus'), 'New customer')]),
    all.length ? h('div', { class: 'toolbar' }, h('input', { type: 'search', placeholder: 'Search name or email', 'aria-label': 'Search customers', value: q, oninput: e => { q = e.target.value.trim().toLowerCase(); remember(); draw(); } }), all.some(c => c.customer.archived) ? h('label', { class: 'check' }, h('input', { type: 'checkbox', checked: showArchived, onchange: e => { showArchived = e.target.checked; remember(); draw(); } }), 'Show archived') : null) : null,
    body]);
  draw();
}
async function customerDetail(id) {
  const p = await get('/customers/' + id);
  const c = p.summary.customer, cur = c.currency;
  shell('customers', [
    head(c.name, c.email || 'No email address: invoices and reminders cannot be emailed', [
      c.archived ? h('button', { class: 'btn', onclick: async () => { if (await act(() => api('POST', `/customers/${id}/restore`), p.schedules.some(s => !s.active) ? 'Customer restored. Recurring schedules stay paused until you switch them on.' : 'Customer restored')) reload(); } }, 'Restore')
        : h('button', { class: 'btn danger', onclick: () => confirmDialog(`Remove ${c.name}?`, 'A customer with no invoices is deleted. One with history is archived instead, so the records stay intact.', 'Remove', async () => { const r = await api('DELETE', '/customers/' + id); toast(r.result === 'deleted' ? 'Customer deleted' : 'Customer archived'); location.hash = '#/customers'; }) }, 'Remove'),
      h('button', { class: 'btn', onclick: () => customerDialog(c, reload) }, icon('edit'), 'Edit'),
      h('a', { class: 'btn', href: `#/customers/${id}/statement` }, 'Statement'),
      c.archived ? null : h('a', { class: 'btn primary', href: '#/invoices/new?customer=' + id }, icon('plus'), 'New invoice')], ['#/customers', 'Customers']),
    h('div', { class: 'grid kpis' },
      h('div', { class: 'card kpi' }, h('div', { class: 'label' }, 'Outstanding'), h('div', { class: 'value' }, money(p.summary.outstanding, cur)), h('div', { class: 'foot' }, plural(p.summary.openCount, 'unpaid invoice'))),
      h('div', { class: 'card kpi' + (p.summary.overdue ? ' bad' : '') }, h('div', { class: 'label' }, 'Overdue'), h('div', { class: 'value' }, money(p.summary.overdue, cur)), h('div', { class: 'foot' }, p.summary.overdue ? 'Past its due date' : 'Nothing is late')),
      h('div', { class: 'card kpi' }, h('div', { class: 'label' }, 'Paid to date'), h('div', { class: 'value' }, money(p.summary.paid, cur)), h('div', { class: 'foot' }, plural(p.summary.invoiceCount, 'invoice') + ' issued')),
      h('div', { class: 'card kpi' }, h('div', { class: 'label' }, 'Usually pays'), h('div', { class: 'value' }, p.summary.averageDaysLate == null ? '–' : p.summary.averageDaysLate <= 0 ? 'On time' : [String(p.summary.averageDaysLate), h('small', {}, ' days late')]), h('div', { class: 'foot' }, `Terms: ${c.termsDays} days`))),
    h('div', { class: 'detail' },
      h('div', { class: 'card table-wrap' }, p.invoices.length ? h('table', { class: 'table' },
        h('thead', {}, h('tr', {}, h('th', {}, 'Invoice'), h('th', {}, 'Due'), h('th', {}, 'Status'), h('th', { class: 'num' }, 'Total'))),
        h('tbody', {}, p.invoices.map(i => h('tr', rowTo('#/invoices/' + i.id),
          h('td', { class: 'strong' }, h('a', { href: '#/invoices/' + i.id }, i.number || 'Draft')), h('td', {}, day(i.dueDay)), h('td', {}, pill(i.state)), h('td', { class: 'num strong' }, money(i.total, cur))))))
        : h('div', { class: 'empty' }, h('b', {}, 'No invoices yet'), 'Nothing has been billed to this customer.')),
      h('div', { class: 'aside' }, h('div', { class: 'card' }, h('div', { class: 'body' }, h('dl', { class: 'kv' },
        h('dt', {}, 'Currency'), h('dd', {}, cur), h('dt', {}, 'Terms'), h('dd', {}, `${c.termsDays} days`),
        h('dt', {}, 'Address'), h('dd', {}, c.address || '–'), h('dt', {}, 'Notes'), h('dd', {}, c.notes || '–'),
        h('dt', {}, 'Recurring'), h('dd', {}, p.schedules.length ? [p.schedules.map(s => h('div', {}, s.name, h('span', { class: 'muted small' }, s.active ? ` · next ${day(s.nextDay, false)}` : ' · paused'))), h('a', { href: '#/recurring', class: 'small', style: 'text-decoration:underline' }, 'Manage schedules')] : 'None')))))),
  ]);
}

/** What a customer was billed and what they paid, ready to print or save as a PDF for them. */
async function customerStatement(id) {
  const { summary: { customer: c } } = await get('/customers/' + id);
  const cur = c.currency, paper = h('div', {});
  const lines = text => String(text || '').split('\n').flatMap((l, k) => k ? [h('br'), l] : [l]);
  const period = periodPicker('Everything', () => load());
  let seq = 0;
  async function load() {
    const mine = ++seq;
    const s = await act(() => get(`/customers/${id}/statement?` + period.query()));
    if (!s || mine !== seq) return;
    const row = (date, what, charge, paid, balance, strong) => h('tr', strong ? { class: 'strong' } : {}, h('td', { class: 'when' }, day(date)), h('td', {}, what), h('td', { class: 'num' }, charge ? money(charge, cur) : ''), h('td', { class: 'num' }, paid ? money(paid, cur) : ''), h('td', { class: 'num' }, money(balance, cur)));
    fill(paper, h('div', { class: 'sheet account' },
      h('header', {}, h('div', {}, h('div', { class: 'biz' }, s.business), h('div', { class: 'addr' }, lines(s.businessAddress)), h('div', { class: 'addr' }, s.businessEmail)),
        h('div', { class: 'meta' }, h('div', { class: 'doc' }, 'Statement of account'), h('div', { class: 'no' }, money(s.closing, cur)), h('div', { class: 'addr' }, `owed on ${day(s.to)}`))),
      h('section', { class: 'parties' }, h('div', {}, h('h2', {}, 'Account of'), h('div', { class: 'who' }, c.name), h('div', { class: 'addr' }, lines(c.address))),
        h('div', { class: 'dates' }, h('div', {}, h('span', {}, 'From'), h('b', {}, s.from ? day(s.from) : 'The first invoice')), h('div', {}, h('span', {}, 'To'), h('b', {}, day(s.to))))),
      h('table', {}, h('thead', {}, h('tr', {}, h('th', {}, 'Date'), h('th', {}, 'Entry'), h('th', { class: 'num' }, 'Billed'), h('th', { class: 'num' }, 'Paid'), h('th', { class: 'num' }, 'Balance'))),
        h('tbody', {}, s.from ? row(s.from, 'Opening balance', 0, 0, s.opening) : null,
          s.entries.map(e => row(e.day, [h('a', { href: '#/invoices/' + e.invoiceId }, e.kind === 'invoice' ? 'Invoice ' + e.number : 'Payment for ' + e.number), h('span', { class: 'sub' }, e.kind === 'invoice' ? e.detail : 'By ' + e.detail)], e.charge, e.payment, e.balance)),
          s.entries.length ? null : h('tr', {}, h('td', { colspan: '5', class: 'none' }, 'Nothing was billed or paid in this period.')))),
      h('section', { class: 'sums' }, h('div', {}, h('span', {}, 'Billed'), h('span', {}, money(s.billed, cur))), h('div', {}, h('span', {}, 'Paid'), h('span', {}, '−' + money(s.received, cur))),
        h('div', { class: 'due' }, h('span', {}, 'Amount owed'), h('span', {}, money(s.closing, cur))))));
  }
  shell('customers', [
    head('Statement of account', c.name, [
      h('button', { class: 'btn', onclick: () => download(`/export/statement.csv?` + period.query({ customer: id }), `statement-${period.name()}.csv`) }, icon('down'), 'CSV'),
      h('button', { class: 'btn primary', onclick: () => window.print() }, 'Print or save as PDF')], ['#/customers/' + id, c.name]),
    h('div', { class: 'filters' }, period.fields), paper]);
  await load();
}

// ---------- recurring ----------
const INTERVALS = { weekly: 'Every week', monthly: 'Every month', quarterly: 'Every quarter', yearly: 'Every year' };
async function recurring() {
  const [list, customers, settings] = await Promise.all([get('/schedules'), loadCustomers(), get('/settings')]);
  function edit(s) {
    if (s && !customers.some(c => c.id === s.customerId)) { toast(`${s.customerName} is archived. Restore the customer to edit this schedule.`, true); return; }
    if (!customers.length) { toast('Add a customer first', true); return; }
    let customer = customers.find(c => c.id === (s ? s.customerId : customers[0].id)) || customers[0];
    const name = h('input', { type: 'text', value: s ? s.name : 'Monthly retainer', maxlength: '120' });
    const interval = h('select', {}, Object.entries(INTERVALS).map(([k, l]) => h('option', { value: k, selected: s ? s.interval === k : k === 'monthly' }, l)));
    const next = h('input', { type: 'date', value: s ? s.nextDay : addDays(state.meta.today, 1) });
    const end = h('input', { type: 'date', value: s && s.endDay ? s.endDay : '' });
    const terms = h('input', { type: 'number', min: '0', max: '365', value: s ? s.termsDays : customer.termsDays });
    const auto = h('input', { type: 'checkbox', checked: s ? s.autoSend : true });
    const active = h('input', { type: 'checkbox', checked: s ? s.active : true });
    const host = h('div'), discountHost = h('div', { class: 'row', style: 'grid-template-columns:minmax(0,1fr) 120px' });
    const notes = h('textarea', { rows: '3', placeholder: 'Shown on every invoice it creates. Optional.', maxlength: '2000' }, s ? s.notes : '');
    const po = h('input', { type: 'text', maxlength: '60', placeholder: 'Optional', value: s ? s.poNumber : '' });
    const total = h('div', { class: 'muted', role: 'status' });
    let editor, discount, timer, seq = 0;
    const preview = () => { clearTimeout(timer); timer = setTimeout(async () => {
      const mine = ++seq;
      try {
        const t = await api('POST', '/preview', { lines: editor.read(), discount: discount.read() });
        if (mine !== seq) return;
        editor.setAmounts(t.lineAmounts);
        fill(total, 'Each invoice comes to ', h('b', {}, money(t.total, customer.currency)), t.tax ? `, including ${money(t.tax, customer.currency)} tax` : '');
      } catch { if (mine === seq) total.textContent = ''; }       // half-typed: problems are reported on saving
    }, 180); };
    const mount = (lines, disc, typedDiscount) => {
      editor = lineEditor(lines, customer.currency, settings.defaultTaxBp, preview);
      discount = discountInputs(disc, customer.currency, preview, typedDiscount);
      fill(host, editor.el); fill(discountHost, discount.kind, discount.value);
      preview();
    };
    const pick = h('select', { onchange: () => { customer = customers.find(c => c.id === Number(pick.value)); mount(editor.typed(), null, discount.typed()); } },
      customers.map(c => h('option', { value: c.id, selected: c.id === customer.id }, `${c.name} (${c.currency})`)));
    dialog({ title: s ? 'Edit schedule' : 'New recurring invoice', wide: true, submit: s ? 'Save changes' : 'Create schedule',
      hint: 'On each date a new invoice is created from these lines. A schedule on the 31st uses the last day of shorter months.',
      body: [h('div', { class: 'row' }, field('Customer', pick), field('Name', name), field('PO number', po, 'theirs')), h('div', { class: 'row' }, field('Repeats', interval), field('Next invoice', next), field('Ends', end, 'optional'), field('Terms', terms, 'days')), host,
        h('div', { class: 'grid two even', style: 'margin:0;align-items:start' }, field('Discount', discountHost), field('Notes', notes)), total,
        h('div', { style: 'display:flex;gap:20px;flex-wrap:wrap' }, h('label', { class: 'check' }, auto, 'Issue and email automatically'), h('label', { class: 'check' }, active, 'Active')),
        s && !s.active && s.nextDay < state.meta.today ? h('p', { class: 'muted small' }, 'Paused past its next date. Switching it on creates one invoice, for the latest date missed. To skip that one too, choose a later next invoice date.') : null],
      onSubmit: async () => {
        const input = { customerId: customer.id, name: name.value, interval: interval.value, nextDay: next.value, endDay: end.value || undefined, termsDays: whole(terms, 'Terms'), autoSend: auto.checked, active: active.checked, lines: editor.read(), discount: discount.read(), notes: notes.value, poNumber: po.value };
        if (!input.nextDay) throw new Error('Choose the date of the next invoice');
        if (s) await api('PUT', '/schedules/' + s.id, input); else await api('POST', '/schedules', input);
        toast(s ? 'Schedule saved' : 'Schedule created'); reload();
      } });
    mount(s ? s.lines : null, s ? s.discount : null);
  }
  shell('recurring', [
    head('Recurring invoices', 'Retainers and subscriptions that bill themselves.', [h('button', { class: 'btn primary', onclick: () => edit(null) }, icon('plus'), 'New schedule')]),
    h('div', { class: 'card table-wrap' }, list.length ? h('table', { class: 'table' },
      h('thead', {}, h('tr', {}, h('th', {}, 'Schedule'), h('th', {}, 'Repeats'), h('th', {}, 'Next invoice'), h('th', { class: 'hide-sm' }, 'Sending'), h('th', { class: 'num hide-sm' }, 'Created'), h('th', { class: 'num' }, 'Amount'), h('th'))),
      h('tbody', {}, list.map(s => h('tr', {},
        h('td', {}, h('div', { class: 'strong' }, s.name), h('a', { class: 'muted small', href: '#/customers/' + s.customerId }, s.customerName)),
        h('td', {}, INTERVALS[s.interval]),
        h('td', {}, s.active ? [day(s.nextDay), h('div', { class: 'muted small' }, relative(s.nextDay))] : s.stoppedBecause ? [h('span', { class: 'pill bad' }, 'Stopped'), h('div', { class: 'small error-text', style: 'max-width:280px;margin-top:4px' }, s.stoppedBecause[0].toUpperCase() + s.stoppedBecause.slice(1))] : h('span', { class: 'pill plain' }, 'Paused')),
        h('td', { class: 'hide-sm' }, s.autoSend ? 'Issued and emailed' : 'Left as a draft'), h('td', { class: 'num hide-sm' }, s.generated),
        h('td', { class: 'num strong' }, money(s.amount, s.currency)),
        h('td', { class: 'num' }, h('button', { class: 'icon-btn', 'aria-label': `Edit ${s.name}`, onclick: () => edit(s) }, icon('edit')),
          h('button', { class: 'icon-btn', 'aria-label': `Delete ${s.name}`, onclick: () => confirmDialog(`Delete “${s.name}”?`, 'No more invoices will be created from it. Invoices it already created are kept.', 'Delete schedule', async () => { await api('DELETE', '/schedules/' + s.id); toast('Schedule deleted'); reload(); }) }, icon('trash')))))))
      : h('div', { class: 'empty' }, h('b', {}, 'No recurring invoices'), 'Set one up for a retainer and it will bill itself on schedule.')),
  ]);
}

// ---------- bank ----------
/** The text of a statement in whatever encoding the bank or a spreadsheet saved it. Read as UTF-8 regardless, "Café" would arrive
 *  as "Caf\uFFFD" and match nobody, and Excel's "Unicode text" would not read at all. */
async function statementText(file) {
  const raw = new Uint8Array(await file.arrayBuffer());
  const as = (encoding, fatal) => new TextDecoder(encoding, { fatal }).decode(raw);
  if (raw[0] === 0xFF && raw[1] === 0xFE || raw.length > 1 && raw[0] && raw[1] === 0) return as('utf-16le');
  if (raw[0] === 0xFE && raw[1] === 0xFF || raw.length > 1 && !raw[0] && raw[1]) return as('utf-16be');
  try { return as('utf-8', true); } catch { return as('windows-1252'); }
}

async function bank(params) {
  const [lines, payers, statements, customers, base] = await Promise.all([get('/bank'), get('/bank/payers'), get('/bank/statements'), get('/customers?archived=1'), get('/settings').then(s => s.currency)]);
  state.bankCount = lines.filter(l => l.state === 'unmatched' || l.state === 'partial').length;
  // Kept in the address, so matching or restoring a deposit comes back to the same list.
  let tab = params.get('tab') || 'review';
  const order = h('select', { 'aria-label': 'Date format' }, [['auto', 'Dates: detect'], ['dmy', 'Dates: day first'], ['mdy', 'Dates: month first']].map(([v, l]) => h('option', { value: v }, l)));
  // A statement rarely names its currency, and 500.00 from a euro account must not pay a 500.00 dollar invoice.
  const currencies = [...new Set([base, ...customers.map(c => c.customer.currency)])];
  const currency = h('select', { 'aria-label': 'Currency of the account', title: 'Used unless the file has a currency column' }, currencies.map(c => h('option', { value: c }, 'Account in ' + c)));
  const fileInput = h('input', { type: 'file', accept: '.csv,text/csv,text/plain', hidden: true, onchange: () => fileInput.files[0] && upload(fileInput.files[0]) });
  async function upload(file) {
    if (file.size > 3 * 1024 * 1024) { toast('That file is larger than 3 MB', true); return; }
    const r = await act(() => statementText(file).then(csv => api('POST', '/bank/import', { name: file.name, csv, currency: currency.value, dateOrder: order.value })));
    fileInput.value = '';
    if (!r) return;
    toast(`${plural(r.added, 'deposit')} added, ${r.autoMatched} matched automatically` + (r.duplicates ? `, ${r.duplicates} already imported` : '') + (r.skippedDebits ? `, ${r.skippedDebits} paid out and left aside` : ''));
    await reload();
    if (r.errors && r.errors.length) dialog({ title: 'Some rows were skipped', body: h('pre', { class: 'msg' }, r.errors.join('\n')) });
  }
  const drop = h('div', { class: 'drop', ondragover: e => { e.preventDefault(); drop.classList.add('over'); }, ondragleave: () => drop.classList.remove('over'),
    ondrop: e => { e.preventDefault(); drop.classList.remove('over'); if (e.dataTransfer.files[0]) upload(e.dataTransfer.files[0]); } },
    h('div', { class: 'grow' }, h('b', {}, 'Import a bank statement'), h('div', { class: 'muted small' }, 'Drop a CSV export here. Money in is matched to unpaid invoices; money out is ignored. Importing the same file twice adds nothing.')),
    currencies.length > 1 ? currency : null, order, fileInput, h('button', { class: 'btn primary', onclick: () => fileInput.click() }, 'Choose file'));
  const body = h('div', { class: 'card' });
  const tabBar = h('div', { class: 'tabs', role: 'tablist', 'aria-label': 'Deposits' });
  const inTab = (l, t) => t === 'review' ? (l.state === 'unmatched' || l.state === 'partial') : l.state === t;
  function allocate(line) {
    get('/invoices?state=unpaid').then(open => {
      const candidates = open.filter(i => i.currency === line.currency);
      if (!candidates.length) { toast(`There are no unpaid ${line.currency} invoices`, true); return; }
      const suggested = new Map((line.suggestion ? line.suggestion.allocations : []).map(a => [a.invoiceId, a.amount]));
      const left = h('b', {});
      const inputs = candidates.map(i => ({ i, input: h('input', { type: 'text', class: 'num', inputmode: 'decimal', style: 'width:120px', placeholder: '0.00', 'aria-label': `Amount for ${i.number}`, value: suggested.has(i.id) ? plain(suggested.get(i.id), line.currency) : '' }) }));
      const sum = () => inputs.reduce((t, r) => t + (parseMoney(r.input.value || '0', line.currency) || 0), 0);
      const update = () => { const rest = line.remaining - sum(); left.textContent = money(rest, line.currency); left.className = rest < 0 ? 'error-text' : ''; };
      inputs.forEach(r => r.input.addEventListener('input', update));
      dialog({ title: 'Match this deposit', wide: true, submit: 'Record payments', hint: `${line.description} · ${day(line.day)} · ${money(line.remaining, line.currency)} to place`,
        body: [h('div', { class: 'table-wrap' }, h('table', { class: 'table' }, h('thead', {}, h('tr', {}, h('th', {}, 'Invoice'), h('th', {}, 'Customer'), h('th', { class: 'num' }, 'Owed'), h('th', { class: 'num' }, 'Apply'))),
          h('tbody', {}, inputs.map(r => h('tr', {}, h('td', { class: 'strong' }, r.i.number), h('td', {}, r.i.customerName), h('td', { class: 'num' }, money(r.i.balance, line.currency)),
            h('td', { class: 'num' }, r.input)))))), h('div', { style: 'display:flex;justify-content:space-between' }, h('span', { class: 'muted' }, 'Left on the deposit'), left)],
        onSubmit: async () => {
          const allocations = [];
          for (const r of inputs) {
            if (!r.input.value.trim()) continue;
            const v = parseMoney(r.input.value, line.currency);
            if (v == null) throw new Error(`The amount for ${r.i.number} is not a number`);
            if (v > 0) allocations.push({ invoiceId: r.i.id, amount: v });
          }
          if (!allocations.length) throw new Error('Enter an amount against at least one invoice');
          await api('POST', `/bank/${line.id}/apply`, { allocations });
          toast('Deposit matched'); reload();
        } });
      update();
    }).catch(e => { if (e.status !== LEFT && e.status !== 401) toast(e.message, true); });
  }
  function draw() {
    const counts = { payers: payers.length, statements: statements.length };
    drawTabs(tabBar, [['review', 'To review'], ['matched', 'Matched'], ['ignored', 'Ignored'], ['statements', 'Statements'], ['payers', 'Learned payers']]
      .map(([k, label]) => [k, label, counts[k] ?? lines.filter(l => inTab(l, k)).length]), tab,
      k => { tab = k; history.replaceState(history.state, '', k === 'review' ? '#/bank' : '#/bank?tab=' + k); draw(); });
    if (tab === 'statements') {
      fill(body, statements.length ? h('div', { class: 'table-wrap' }, h('table', { class: 'table' },
        h('thead', {}, h('tr', {}, h('th', {}, 'File'), h('th', { class: 'hide-sm' }, 'Imported'), h('th', { class: 'num' }, 'Deposits'), h('th', { class: 'num' }, 'Matched'), h('th', {}))),
        h('tbody', {}, statements.map(s => h('tr', {}, h('td', { class: 'strong' }, s.name), h('td', { class: 'hide-sm muted' }, stamp(s.importedAt)), h('td', { class: 'num' }, s.deposits), h('td', { class: 'num' }, s.placed),
          h('td', { class: 'num' }, h('button', { class: 'btn sm ghost', disabled: s.placed > 0, title: s.placed ? 'Remove the payments its deposits made first' : '', 'aria-label': `Undo the import of ${s.name}`,
            onclick: () => confirmDialog('Undo this import?', `${plural(s.deposits, 'deposit')} from ${s.name} will be removed, and the file can be imported again.`, 'Undo import', async () => { await api('DELETE', '/bank/statements/' + s.id); toast('Import undone'); reload(); }) }, 'Undo')))))))
        : h('div', { class: 'empty' }, h('b', {}, 'No statements yet'), 'Each file you import is listed here, and can be taken back if it was the wrong one.'));
      return;
    }
    if (tab === 'payers') {
      fill(body, payers.length ? h('div', { class: 'table-wrap' }, h('table', { class: 'table' },
        h('thead', {}, h('tr', {}, h('th', {}, 'On the statement'), h('th', {}, 'Is this customer'), h('th', { class: 'hide-sm' }, 'Learned'), h('th', {}))),
        h('tbody', {}, payers.map(p => h('tr', {}, h('td', { class: 'strong' }, p.payer),
          h('td', {}, h('a', { href: '#/customers/' + p.customerId, style: 'text-decoration:underline' }, p.customerName)),
          h('td', { class: 'hide-sm muted' }, stamp(p.learnedAt)),
          h('td', { class: 'num' }, h('button', { class: 'btn sm ghost', onclick: async () => { if (await act(() => api('DELETE', '/bank/payers/' + p.id), 'Forgotten')) reload(); } }, 'Forget')))))))
        : h('div', { class: 'empty' }, h('b', {}, 'Nothing learned yet'), 'When you match a deposit whose description does not name the customer, Remit remembers the payer and places their next payment for you.'));
      return;
    }
    const rows = lines.filter(l => inTab(l, tab));
    fill(body, rows.length ? rows.map(l => {
      const s = l.suggestion;
      return h('div', { class: 'bankline' },
        h('div', {}, h('div', { class: 'desc' }, l.description || 'No description'), h('div', { class: 'muted small' }, day(l.day) + (l.state === 'partial' ? ` · ${money(l.remaining, l.currency)} still to place` : l.state === 'ignored' && l.allocated ? ` · ${money(l.remaining, l.currency)} set aside` : ''))),
        h('div', { class: 'amount' }, money(l.amount, l.currency)),
        l.payments.length ? h('div', { class: 'suggest' }, h('div', { class: 'allocs' }, l.payments.map(p => h('div', {}, h('a', { href: '#/invoices/' + p.invoiceId, style: 'text-decoration:underline' }, `${p.invoiceNumber} · ${p.customerName}`), h('b', {}, money(p.amount, l.currency)))))) : null,
        tab === 'review' ? h('div', { class: 'suggest' },
          l.alreadyEntered ? h('div', { class: 'small' }, 'This may be the payment you entered by hand for ', h('a', { href: '#/invoices/' + l.alreadyEntered.invoiceId, style: 'text-decoration:underline' }, l.alreadyEntered.invoiceNumber), ` on ${day(l.alreadyEntered.day)}. Matching it as well would count the money twice. `,
            h('button', { class: 'linkish', onclick: async () => { if (await act(() => api('POST', `/bank/${l.id}/link`, { paymentId: l.alreadyEntered.id }), 'Deposit joined to that payment')) reload(); } }, 'It is that payment')) : null,
          s ? [h('div', { class: 'top' }, h('span', { class: 'score ' + (s.score >= 90 ? 'high' : s.score >= 70 ? 'mid' : '') }, `${s.score}% match`), h('span', { class: 'reasons' }, s.reasons.join(' · '))),
            h('div', { class: 'allocs' }, s.allocations.map(a => h('div', {}, h('span', {}, `${a.number} · ${a.customerName}`, h('span', { class: 'muted' }, ` (owes ${money(a.balance, l.currency)})`)), h('b', {}, money(a.amount, l.currency)))),
              s.leftover ? h('div', { class: 'muted' }, h('span', {}, 'Left unplaced'), h('span', {}, money(s.leftover, l.currency))) : null)]
            : h('div', { class: 'reasons' }, 'No unpaid invoice fits this deposit.'),
          h('div', { class: 'acts' },
            s ? h('button', { class: 'btn sm primary', onclick: async () => { if (await act(() => api('POST', `/bank/${l.id}/apply`, { allocations: s.allocations.map(a => ({ invoiceId: a.invoiceId, amount: a.amount })) }), 'Deposit matched')) reload(); } }, 'Accept') : null,
            h('button', { class: 'btn sm', onclick: () => allocate(l) }, s ? 'Choose differently' : 'Choose invoices'),
            h('button', { class: 'btn sm ghost', onclick: async () => { if (await act(() => api('POST', `/bank/${l.id}/ignore`), l.allocated ? 'The rest is set aside' : 'Deposit ignored')) reload(); } }, l.allocated ? 'Set the rest aside' : 'Not a customer payment'))) : null,
        tab === 'ignored' ? h('div', { style: 'grid-column:1/-1' }, h('button', { class: 'btn sm', onclick: async () => { if (await act(() => api('POST', `/bank/${l.id}/restore`), 'Deposit restored')) reload(); } }, 'Restore')) : null);
    }) : h('div', { class: 'empty' }, h('b', {}, tab === 'review' ? 'Nothing to review' : 'Nothing here'), tab === 'review' ? 'Every deposit has been matched to an invoice or set aside.' : ''));
  }
  shell('bank', [head('Bank', 'Match money received to the invoices it pays.'), drop, h('div', { class: 'toolbar' }, tabBar), body]);
  draw();
}

// ---------- reminders ----------
async function reminders() {
  const data = await get('/reminders');
  const when = n => n === 0 ? ['On the due date', ''] : n < 0 ? [`${plural(-n, 'day')} before`, 'it is due'] : [`${plural(n, 'day')} after`, 'the due date'];
  const named = r => 'the reminder sent ' + when(r.offsetDays).filter(Boolean).join(' ').toLowerCase();
  function edit(r) {
    const offset = h('input', { type: 'number', min: '-60', max: '365', value: r ? r.offsetDays : 14 });
    const subject = h('input', { type: 'text', value: r ? r.subject : 'Invoice {{invoice.number}} is {{days_overdue}} days overdue', maxlength: '200' });
    const body = h('textarea', { rows: '9' }, r ? r.body : 'Hi {{customer.name}},\n\nInvoice {{invoice.number}} for {{amount_due}} was due on {{due_date}}.\n\nView it here: {{link}}\n\n{{business.name}}');
    const active = h('input', { type: 'checkbox', checked: r ? r.active : true });
    let last = body;
    subject.addEventListener('focus', () => { last = subject; }); body.addEventListener('focus', () => { last = body; });
    const chips = h('div', { class: 'chips' }, data.mergeFields.map(f => h('button', { class: 'chip', type: 'button', onclick: () => {
      const at = last.selectionStart ?? last.value.length;
      last.value = last.value.slice(0, at) + `{{${f}}}` + last.value.slice(last.selectionEnd ?? at);
      last.focus(); last.selectionStart = last.selectionEnd = at + f.length + 4;
    } }, `{{${f}}}`)));
    // What the customer would read, from a real unpaid invoice, redrawn shortly after each keystroke.
    const shown = h('pre', { class: 'msg', 'aria-live': 'polite' });
    const shownFor = h('div', { class: 'muted small', style: 'margin-bottom:6px' }, 'Preview');
    let timer, seq = 0;
    const preview = () => { clearTimeout(timer); timer = setTimeout(async () => {
      const mine = ++seq;
      try {
        const p = await api('POST', '/reminders/preview', { subject: subject.value, body: body.value, offsetDays: offset.value.trim() && Number.isInteger(Number(offset.value)) ? Number(offset.value) : undefined });
        if (mine !== seq) return;
        shownFor.textContent = p.sample ? 'Preview, with made-up figures' : `Preview, as ${p.recipient || 'the customer'} would read it for ${p.invoiceNumber}`;
        fill(shown, h('b', {}, p.subject), '\n\n' + p.body); shown.classList.remove('error-text');
      } catch (e) { if (mine === seq) { shown.textContent = e.message; shown.classList.add('error-text'); } }
    }, 250); };
    offset.addEventListener('input', preview); subject.addEventListener('input', preview); body.addEventListener('input', preview);
    chips.addEventListener('click', preview);
    preview();
    dialog({ title: r ? 'Edit reminder' : 'New reminder', wide: true, submit: r ? 'Save changes' : 'Add reminder',
      body: [field('Days from the due date', offset, 'negative is before, positive is after'), field('Subject', subject), field('Message', body), h('div', {}, h('div', { class: 'muted small', style: 'margin-bottom:6px' }, 'Insert a merge field'), chips), h('div', {}, shownFor, shown), h('label', { class: 'check' }, active, 'Active')],
      onSubmit: async () => {
        const input = { offsetDays: whole(offset, 'Days from the due date'), subject: subject.value, body: body.value, active: active.checked };
        if (r) await api('PUT', '/reminders/' + r.id, input); else await api('POST', '/reminders', input);
        toast('Reminder saved'); reload();
      } });
  }
  shell('reminders', [
    head('Reminders', 'Sent on their own. A paid invoice is never chased, and a backlog collapses into one message.', [
      h('button', { class: 'btn', onclick: runNow }, 'Run now'),
      h('button', { class: 'btn primary', onclick: () => edit(null) }, icon('plus'), 'New reminder')]),
    h('div', { class: 'card rail', style: 'margin-bottom:16px' }, data.rules.length ? data.rules.map(r => h('div', { class: 'rule' + (r.active ? '' : ' off') },
      h('div', { class: 'when' }, when(r.offsetDays)[0], h('small', {}, when(r.offsetDays)[1])),
      h('div', { style: 'min-width:0' }, h('div', { class: 'strong' }, r.subject), h('div', { class: 'muted small', style: 'white-space:nowrap;overflow:hidden;text-overflow:ellipsis' }, r.body.replace(/\s+/g, ' '))),
      h('div', {}, r.active ? null : h('span', { class: 'pill plain' }, 'Off'), h('button', { class: 'icon-btn', 'aria-label': 'Edit ' + named(r), onclick: () => edit(r) }, icon('edit')),
        h('button', { class: 'icon-btn', 'aria-label': 'Delete ' + named(r), onclick: () => confirmDialog('Delete this reminder?', 'It will stop being sent. Messages already sent stay in the outbox.', 'Delete reminder', async () => { await api('DELETE', '/reminders/' + r.id); toast('Reminder deleted'); reload(); }) }, icon('trash')))))
      : h('div', { class: 'empty' }, h('b', {}, 'No reminders'), 'Late invoices will not be chased until you add one.')),
    h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'Outbox'), h('span', { class: 'note' }, 'Email is simulated: messages are recorded here and nothing leaves this machine')),
      data.outbox.length ? h('div', { class: 'table-wrap', style: 'margin-top:8px' }, h('table', { class: 'table' },
        h('thead', {}, h('tr', {}, h('th', {}, 'Sent'), h('th', {}, 'To'), h('th', {}, 'Subject'), h('th', {}, 'Type'), h('th', {}, 'Result'))),
        h('tbody', {}, data.outbox.map(m => h('tr', { class: 'link', onclick: () => show(m) },
          h('td', { class: 'muted', style: 'white-space:nowrap' }, stamp(m.at)), h('td', {}, m.recipient || '–'), h('td', { class: 'strong' }, rowButton(m.subject, () => show(m))), h('td', { class: 'muted' }, m.kind),
          h('td', {}, h('span', { class: 'pill ' + (m.status === 'sent' ? 'good' : 'bad') }, m.status === 'sent' ? 'Recorded' : 'Failed')))))))
        : h('div', { class: 'empty' }, 'No messages yet.')),
  ]);
  function show(m) {
    dialog({ title: m.subject, wide: true, hint: `${m.recipient || 'No recipient'} · ${stamp(m.at)}`,
      body: [m.error ? h('p', { class: 'error-text' }, 'Not sent: ' + m.error) : null, h('pre', { class: 'msg' }, m.body), h('a', { class: 'btn sm', href: '#/invoices/' + m.invoiceId, style: 'width:fit-content', onclick: e => e.target.closest('dialog').close() }, 'Open the invoice')] });
  }
}

// ---------- reports ----------
/** The months and years a bookkeeper asks for, worked out from the business's own date. */
function periods(today) {
  const [y, m] = today.split('-').map(Number);
  const month = (yy, mm) => { const d = new Date(Date.UTC(yy, mm - 1, 1)); return [d.toISOString().slice(0, 10), new Date(Date.UTC(d.getUTCFullYear(), d.getUTCMonth() + 1, 0)).toISOString().slice(0, 10)]; };
  const quarter = Math.floor((m - 1) / 3) * 3 + 1;
  return [['This month', [month(y, m)[0], today]], ['Last month', month(y, m - 1)], ['Last quarter', [month(y, quarter - 3)[0], month(y, quarter - 1)[1]]],
    ['This year', [`${y}-01-01`, today]], ['Last year', [`${y - 1}-01-01`, `${y - 1}-12-31`]], ['Everything', ['', '']]];
}
const paymentsDialog = () => exportDialog('payments', 'Every payment received between two days, both included.', 'No payments were received in that period');
const invoicesDialog = () => exportDialog('invoices', 'Every issued invoice dated between two days, both included.', 'No invoices are dated in that period');
function exportDialog(kind, hint, none) {
  const from = h('input', { type: 'date' }), to = h('input', { type: 'date' });
  const set = ([a, b]) => { from.value = a; to.value = b; };
  const all = periods(state.meta.today);
  set(all[1][1]);
  dialog({ title: 'Export ' + kind, submit: 'Download CSV', hint,
    body: [h('div', { class: 'chips' }, all.map(([label, range]) => h('button', { class: 'chip words', type: 'button', onclick: () => set(range) }, label))),
      h('div', { class: 'row' }, field('From', from, 'empty for the first'), field('To', to, 'empty for the latest'))],
    onSubmit: async () => {
      const q = new URLSearchParams(); if (from.value) q.set('from', from.value); if (to.value) q.set('to', to.value);
      const csv = await get(`/export/${kind}.csv?` + q);
      if (csv.trim().split('\n').length < 2) throw new Error(none);
      saveCsv(csv, `${kind}-${from.value || 'first'}-to-${to.value || state.meta.today}.csv`);
    } });
}
/** Three boxes that choose a span of days: a named period, or any two dates. */
function periodPicker(initial, changed) {
  const all = periods(state.meta.today);
  const from = h('input', { type: 'date' }), to = h('input', { type: 'date' });
  const pick = h('select', { onchange: () => { if (pick.value !== '') { [from.value, to.value] = all[pick.value][1]; changed(); } } },
    all.map(([label], n) => h('option', { value: n, selected: label === initial }, label)), h('option', { value: '' }, 'Other dates'));
  for (const el of [from, to]) el.addEventListener('change', () => { pick.value = ''; changed(); });
  [from.value, to.value] = all[pick.value][1];
  return {
    fields: [field('Period', pick), field('From', from), field('To', to)],
    query: more => { const q = new URLSearchParams(more); if (from.value) q.set('from', from.value); if (to.value) q.set('to', to.value); return q; },
    name: () => `${from.value || 'first'}-to-${to.value || state.meta.today}`,
  };
}
/** Tax by rate for a period the reader picks. It starts on the last full quarter, which is what most returns cover. */
function taxCard(cur) {
  const period = periodPicker('Last quarter', () => load());
  const query = () => period.query({ currency: cur });
  const body = h('div', {});
  let seq = 0;
  async function load() {
    const mine = ++seq;
    const t = await act(() => get('/reports/tax?' + query()));
    if (!t || mine !== seq) return;
    fill(body, t.rows.length ? h('div', { class: 'table-wrap' }, h('table', { class: 'table' },
      h('thead', {}, h('tr', {}, h('th', {}, 'Rate'), h('th', { class: 'num hide-sm' }, 'Invoices'), h('th', { class: 'num' }, 'Billed before tax'), h('th', { class: 'num' }, 'Tax'))),
      h('tbody', {}, t.rows.map(r => h('tr', {}, h('td', { class: 'strong' }, r.taxBp ? pct(r.taxBp) : 'No tax'), h('td', { class: 'num hide-sm' }, r.invoices), h('td', { class: 'num' }, money(r.base, cur)), h('td', { class: 'num strong' }, r.taxBp ? money(r.tax, cur) : '–')))),
      h('tfoot', {}, h('tr', {}, h('td', {}, 'Total'), h('td', { class: 'hide-sm' }), h('td', { class: 'num' }, money(t.base, cur)), h('td', { class: 'num' }, money(t.tax, cur))))))
      : h('div', { class: 'empty' }, h('b', {}, 'Nothing was billed in this period'), 'Choose other dates.'));
  }
  load();
  return h('div', { class: 'card', style: 'margin-bottom:16px' }, h('div', { class: 'card-head' }, h('h2', {}, 'Tax charged'), h('span', { class: 'note' }, 'By invoice date, paid or not; void invoices are left out')),
    h('div', { class: 'body' }, h('div', { class: 'filters', style: 'margin:0' }, period.fields,
      h('button', { class: 'btn', onclick: () => download('/export/tax.csv?' + query(), `tax-${period.name()}.csv`) }, icon('down'), 'Tax CSV'))), body);
}
async function reports() {
  const [aging, forecast, cash, summary] = await Promise.all([get(withCurrency('/reports/aging')), get(withCurrency('/reports/forecast?weeks=8')), get(withCurrency('/reports/cash?months=12')), get(withCurrency('/overview')).then(o => o.summary)]);
  const cur = aging.currency;
  state.currency = cur;
  const cell = v => h('td', { class: 'num' + (v ? '' : ' muted') }, v ? money(v, cur) : '–');
  shell('reports', [
    head('Reports', `Figures in ${cur}, as of ${day(state.meta.today)}`, [currencyPicker(summary.currencies),
      h('button', { class: 'btn', onclick: () => download(withCurrency('/export/aging.csv'), `aged-receivables-${state.meta.today}.csv`) }, icon('down'), 'Aging CSV'),
      h('button', { class: 'btn', onclick: paymentsDialog }, icon('down'), 'Payments CSV')]),
    h('div', { class: 'card', style: 'margin-bottom:16px' }, h('div', { class: 'card-head' }, h('h2', {}, 'Aged receivables'), h('span', { class: 'note' }, 'What each customer owes, by how late it is')),
      h('div', { class: 'body' }, agingBlock(aging.totals, cur)),
      aging.rows.length ? h('div', { class: 'table-wrap' }, h('table', { class: 'table' },
        h('thead', {}, h('tr', {}, h('th', {}, 'Customer'), h('th', { class: 'num' }, 'Not due'), h('th', { class: 'num' }, '1–30'), h('th', { class: 'num' }, '31–60'), h('th', { class: 'num' }, '61–90'), h('th', { class: 'num' }, '90+'), h('th', { class: 'num' }, 'Total'))),
        h('tbody', {}, aging.rows.map(r => h('tr', rowTo('#/customers/' + r.customerId),
          h('td', { class: 'strong' }, h('a', { href: '#/customers/' + r.customerId }, r.customerName)), cell(r.current), cell(r.d30), cell(r.d60), cell(r.d90), cell(r.older), h('td', { class: 'num strong' }, money(r.total, cur))))),
        h('tfoot', {}, h('tr', {}, h('td', {}, 'Total'), ...['current', 'd30', 'd60', 'd90', 'older', 'total'].map(k => h('td', { class: 'num' }, money(aging.totals[k], cur))))))) : null),
    taxCard(cur),
    h('div', { class: 'grid two even' },
      h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'Cash forecast'), h('span', { class: 'note' }, 'Due date plus how late each customer usually pays')),
        h('div', { class: 'table-wrap', style: 'margin-top:8px' }, h('table', { class: 'table' }, h('thead', {}, h('tr', {}, h('th', {}, 'Week of'), h('th', { class: 'num' }, 'Invoices'), h('th', { class: 'num' }, 'Expected'), h('th', { class: 'num' }, 'Already late'))),
          h('tbody', {}, forecast.weeks.map(w => h('tr', {}, h('td', {}, day(w.start)), h('td', { class: 'num' }, w.count), h('td', { class: 'num strong' }, w.expected ? money(w.expected, cur) : '–'), h('td', { class: 'num ' + (w.late ? 'error-text' : 'muted') }, w.late ? money(w.late, cur) : '–')))),
          h('tfoot', {}, h('tr', {}, h('td', {}, 'Later than 8 weeks'), h('td'), h('td', { class: 'num' }, money(forecast.later, cur)), h('td')))))),
      h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'Billed and collected'), h('span', { class: 'note' }, 'Last 12 months')),
        h('div', { class: 'table-wrap', style: 'margin-top:8px' }, h('table', { class: 'table' }, h('thead', {}, h('tr', {}, h('th', {}, 'Month'), h('th', { class: 'num' }, 'Billed'), h('th', { class: 'num' }, 'Collected'))),
          h('tbody', {}, cash.slice().reverse().map(m => h('tr', {}, h('td', {}, `${monthLabel(m.month)} ${m.month.slice(0, 4)}`), h('td', { class: 'num' }, money(m.invoiced, cur)), h('td', { class: 'num strong' }, money(m.collected, cur))))))))),
  ]);
}

// ---------- settings ----------
async function settings() {
  const s = await get('/settings');
  const f = {
    timezone: h('input', { type: 'text', value: s.timezone, placeholder: 'Europe/London', list: 'zones', spellcheck: 'false' }),
    defaultTax: h('input', { type: 'text', inputmode: 'decimal', value: String(s.defaultTaxBp / 100) }), baseUrl: h('input', { type: 'text', value: s.baseUrl }),
    dailyBackupsKept: h('select', {}, [...new Set([0, 7, 14, 30, 90, s.dailyBackupsKept])].sort((a, b) => a - b).map(n => h('option', { value: n, selected: n === s.dailyBackupsKept }, n ? `Keep the last ${n}` : 'Off'))),
    sendReceipts: h('input', { type: 'checkbox', checked: s.sendReceipts }),
    remindFromHour: h('select', {}, Array.from({ length: 24 }, (_, n) => h('option', { value: n, selected: n === s.remindFromHour }, n ? `${String(n).padStart(2, '0')}:00` : 'Midnight'))),
  };
  const error = h('p', { class: 'error-text', role: 'alert' });
  shell('settings', [
    head('Settings', 'How your invoices behave.'),
    h('form', { class: 'card', style: 'max-width:760px', novalidate: true, onsubmit: async e => {
      e.preventDefault(); error.textContent = '';
      const tax = parseDecimal(f.defaultTax.value || '0', 2);
      if (tax == null) { error.textContent = 'Default tax must be a percentage, like 20'; return; }
      // Read again first, so the business profile saved from the Admin page is carried through, not overwritten.
      try { await api('PUT', '/settings', { ...(await get('/settings')), timezone: f.timezone.value.trim(), defaultTaxBp: tax, baseUrl: f.baseUrl.value, sendReceipts: f.sendReceipts.checked, remindFromHour: Number(f.remindFromHour.value), dailyBackupsKept: Number(f.dailyBackupsKept.value) }); toast('Settings saved'); reload(); }
      catch (err) { if (err.status !== 401) error.textContent = err.message; }
    } }, h('datalist', { id: 'zones' }, ['UTC', ...(Intl.supportedValuesOf ? Intl.supportedValuesOf('timeZone') : [])].map(z => h('option', { value: z }))),
      h('div', { class: 'body stack' },
      h('div', { class: 'row' }, field('Time zone', f.timezone, 'decides when a day starts'), field('Send reminders from', f.remindFromHour, 'on that clock'), field('Default tax', f.defaultTax, '% on new invoice lines')),
      h('div', { class: 'row' }, field('Public address', f.baseUrl, 'used in email links'), field('Daily backups', f.dailyBackupsKept, 'in the data folder')),
      h('label', { class: 'check' }, f.sendReceipts, 'Email a receipt when an invoice is paid in full'), error,
      h('div', { style: 'display:flex;justify-content:space-between;align-items:center;gap:12px;flex-wrap:wrap' },
        h('span', { class: 'muted small' }, 'Your business name, address, tax number and invoice numbering are in ', h('a', { href: '#/admin', style: 'text-decoration:underline' }, 'Admin'), '.'),
        h('button', { class: 'btn primary', type: 'submit' }, 'Save settings')))),
  ]);
}

// ---------- admin ----------
const bytes = n => n < 1024 ? `${n} bytes` : n < 1048576 ? `${Math.round(n / 1024)} KB` : `${(n / 1048576).toFixed(1)} MB`;
function ago(epoch, now) {
  const s = Math.max(0, now - epoch);
  if (s < 60) return 'Just now';
  if (s < 3600) return plural(Math.floor(s / 60), 'minute') + ' ago';
  if (s < 86400) return plural(Math.floor(s / 3600), 'hour') + ' ago';
  return plural(Math.floor(s / 86400), 'day') + ' ago';
}
const multiline = text => String(text || '').split('\n').flatMap((l, k) => k ? [h('br'), l] : [l]);
const ADMIN_TABS = [['', 'Business profile'], ['audit', 'Audit log'], ['data', 'Data'], ['automation', 'Automation'], ['security', 'Security']];
const AREAS = { invoice: 'Invoices', payment: 'Payments', reminder: 'Reminders', customer: 'Customers', settings: 'Settings', schedule: 'Recurring', bank: 'Bank', payer: 'Learned payers', backup: 'Backups' };
const ACTORS = { console: 'Console', automation: 'Automation', customer: 'Customer', system: 'System', demo: 'Sample data', 'command line': 'Command line' };
const ACTIONS = {
  'invoice.created': ['Draft created', ''], 'invoice.edited': ['Draft edited', ''], 'invoice.deleted': ['Draft deleted', 'bad'], 'invoice.sent': ['Invoice issued', 'info'],
  'invoice.viewed': ['Invoice viewed', 'info'], 'invoice.emailed': ['Invoice emailed', 'info'], 'invoice.link_replaced': ['Link replaced', 'warn'], 'invoice.voided': ['Invoice voided', 'bad'], 'invoice.paid': ['Paid in full', 'good'], 'invoice.reopened': ['Invoice reopened', 'warn'],
  'payment.recorded': ['Payment recorded', 'good'], 'payment.confirmed': ['Found at the bank', 'good'], 'payment.removed': ['Payment removed', 'bad'],
  'reminder.sent': ['Reminder sent', 'warn'], 'reminder.failed': ['Reminder failed', 'bad'], 'reminder.paused': ['Reminders paused', 'warn'], 'reminder.resumed': ['Reminders resumed', 'good'],
  'reminder.paused_all': ['All reminders paused', 'warn'], 'reminder.resumed_all': ['All reminders resumed', 'good'],
  'reminder.rule_added': ['Rule added', ''], 'reminder.rule_edited': ['Rule edited', ''], 'reminder.rule_deleted': ['Rule deleted', 'bad'],
  'customer.created': ['Customer added', ''], 'customer.edited': ['Customer edited', ''], 'customer.archived': ['Customer archived', 'warn'], 'customer.deleted': ['Customer deleted', 'bad'], 'customer.restored': ['Customer restored', 'good'],
  'settings.changed': ['Settings changed', 'info'],
  'schedule.created': ['Schedule created', ''], 'schedule.edited': ['Schedule edited', ''], 'schedule.deleted': ['Schedule deleted', 'bad'], 'schedule.paused': ['Schedule stopped', 'bad'],
  'bank.imported': ['Statement imported', 'info'], 'bank.import_undone': ['Import undone', 'warn'], 'bank.ignored': ['Deposit set aside', ''], 'bank.restored': ['Deposit restored', ''],
  'payer.learned': ['Payer learned', 'good'], 'payer.forgotten': ['Payer forgotten', 'warn'],
  'backup.taken': ['Backup taken', 'good'], 'backup.deleted': ['Backup deleted', 'bad'], 'backup.restored': ['Backup restored', 'warn'],
};
const actionPill = action => h('span', { class: 'pill ' + (ACTIONS[action] || ['', ''])[1] }, (ACTIONS[action] || [action])[0]);
/** Where an audit entry's subject can still be opened, if anywhere. */
function auditLink(e) {
  if (e.entityId == null) return null;
  const onInvoice = e.entity === 'payment' || (e.entity === 'invoice' && e.action !== 'invoice.deleted') || ['reminder.sent', 'reminder.failed', 'reminder.paused', 'reminder.resumed'].includes(e.action);
  if (onInvoice) return '#/invoices/' + e.entityId;
  if ((e.entity === 'customer' && e.action !== 'customer.deleted') || e.entity === 'payer') return '#/customers/' + e.entityId;
  return null;
}

async function admin(tab, params) {
  tab = tab || '';
  if (!ADMIN_TABS.some(t => t[0] === tab)) throw new ApiError('That page does not exist', 404);
  const a = await get('/admin');
  const d = a.data, auto = a.automation;
  const lastBackup = a.backups[0];
  const rulesOn = auto.rules.filter(r => r.rule.active).length;
  const body = h('div', { role: 'tabpanel' });
  const tabBar = h('div', { class: 'tabs', role: 'tablist', 'aria-label': 'Admin sections' });
  drawTabs(tabBar, ADMIN_TABS, tab, k => { location.hash = '#/admin' + (k ? '/' + k : ''); });
  shell('admin', [
    head('Admin', 'Who the invoices are from, a record of every change, and the state of the data behind them.'),
    h('div', { class: 'grid kpis compact' },
      h('div', { class: 'card kpi' }, h('div', { class: 'label' }, 'Database'), h('div', { class: 'value' }, bytes(d.sizeBytes)),
        h('div', { class: 'foot' }, d.schemaVersion === d.expectedSchemaVersion ? `Schema version ${d.schemaVersion}, up to date` : `Schema version ${d.schemaVersion}; this build expects ${d.expectedSchemaVersion}`)),
      h('div', { class: 'card kpi' }, h('div', { class: 'label' }, 'Last backup'), h('div', { class: 'value' }, lastBackup ? ago(lastBackup.createdAt, d.now) : 'Never'),
        h('div', { class: 'foot' }, a.backupFolder ? (a.backups.length ? plural(a.backups.length, 'backup') + ' kept' : 'Take one from the Data tab') : 'This server has no data folder')),
      h('div', { class: 'card kpi' + (auto.remindersPaused ? ' bad' : '') }, h('div', { class: 'label' }, 'Reminders'), h('div', { class: 'value' }, auto.remindersPaused ? 'On hold' : 'Sending'),
        h('div', { class: 'foot' }, auto.remindersPaused ? `Paused ${ago(auto.pausedAt, d.now).toLowerCase()}` : `${rulesOn} of ${plural(auto.rules.length, 'rule')} on`)),
      h('div', { class: 'card kpi' + (d.health.ok ? '' : ' bad') }, h('div', { class: 'label' }, 'Automatic runs'), h('div', { class: 'value' }, d.health.ok ? 'Running' : 'Stalled'),
        h('div', { class: 'foot' }, d.lastRun ? `Last ran ${ago(d.lastRun, d.now).toLowerCase()}` : 'Has not run yet'))),
    h('div', { class: 'toolbar' }, tabBar),
    body]);
  if (tab === '') await adminProfile(body);
  else if (tab === 'audit') await adminAudit(body, params);
  else if (tab === 'data') adminData(body, a, reload);
  else if (tab === 'automation') adminAutomation(body, a, reload);
  else adminSecurity(body, a);
}

async function adminProfile(host) {
  const p = await get('/admin/profile');
  const f = {
    businessName: h('input', { type: 'text', value: p.businessName, maxlength: '120', required: true }), businessEmail: h('input', { type: 'email', value: p.businessEmail, placeholder: 'accounts@example.com' }),
    businessAddress: h('textarea', { rows: '3', maxlength: '500' }, p.businessAddress), taxNumber: h('input', { type: 'text', value: p.taxNumber, maxlength: '40', placeholder: 'VAT, GST or EIN' }),
    paymentInstructions: h('textarea', { rows: '3', maxlength: '1000' }, p.paymentInstructions),
    defaultTermsDays: h('input', { type: 'number', min: '0', max: '365', value: p.defaultTermsDays }), currency: h('input', { type: 'text', value: p.currency, maxlength: '3', style: 'text-transform:uppercase' }),
    numberPrefix: h('input', { type: 'text', value: p.numberPrefix, maxlength: '12' }), nextNumber: h('input', { type: 'number', min: '1', value: p.nextNumber }),
  };
  let numberTouched = false;
  f.nextNumber.addEventListener('input', () => { numberTouched = true; });
  const error = h('p', { class: 'error-text', role: 'alert' });
  const preview = h('div', { class: 'sheet mini', 'aria-label': 'How an invoice will be headed' });
  const number = () => f.numberPrefix.value.trim() + String(Math.max(1, Math.floor(Number(f.nextNumber.value)) || 1)).padStart(4, '0');
  function draw() {
    const terms = Math.min(365, Math.max(0, Math.floor(Number(f.defaultTermsDays.value)) || 0));
    fill(preview,
      h('header', {}, h('div', {}, h('div', { class: 'biz' }, f.businessName.value.trim() || 'Your business'), h('div', { class: 'addr' }, multiline(f.businessAddress.value.trim())),
        h('div', { class: 'addr' }, f.businessEmail.value.trim()), f.taxNumber.value.trim() ? h('div', { class: 'addr tax' }, 'Tax number ' + f.taxNumber.value.trim()) : null),
        h('div', { class: 'meta' }, h('div', { class: 'doc' }, 'Invoice'), h('div', { class: 'no' }, number()), h('span', { class: 'pill info' }, 'Due ' + day(addDays(state.meta.today, terms))))),
      f.paymentInstructions.value.trim() ? h('section', { class: 'notes pay' }, h('h2', {}, 'How to pay'), h('p', {}, multiline(f.paymentInstructions.value.trim())), h('p', {}, 'Reference: ', h('b', {}, number()))) : null);
  }
  Object.values(f).forEach(el => el.addEventListener('input', draw));
  fill(host, h('div', { class: 'detail' },
    h('form', { class: 'card', novalidate: true, onsubmit: async e => {
      e.preventDefault(); error.textContent = '';
      try {
        const next = { businessName: f.businessName.value, businessEmail: f.businessEmail.value, businessAddress: f.businessAddress.value, taxNumber: f.taxNumber.value, paymentInstructions: f.paymentInstructions.value,
          defaultTermsDays: whole(f.defaultTermsDays, 'Default terms'), currency: f.currency.value.trim().toUpperCase(), numberPrefix: f.numberPrefix.value, nextNumber: whole(f.nextNumber, 'Next number') };
        // Invoices may have been issued since this page was opened, by a schedule or in another tab. Unless the number was
        // changed on purpose, keep the current one, or saving a new address would try to hand a used number out again.
        if (!numberTouched) next.nextNumber = (await get('/admin/profile')).nextNumber;
        const saved = await api('PUT', '/admin/profile', next);
        state.meta.business = saved.businessName; toast('Business profile saved'); route();
      } catch (err) { if (err.status !== 401) error.textContent = err.message; }
    } }, h('div', { class: 'card-head' }, h('h2', {}, 'Business profile'), h('span', { class: 'note' }, 'Printed on every invoice you issue from now on')),
      h('div', { class: 'body stack' },
        h('div', { class: 'row' }, field('Business name', f.businessName), field('Business email', f.businessEmail)),
        field('Business address', f.businessAddress), field('Tax number', f.taxNumber, 'printed under your address; leave empty to print nothing'),
        field('How to pay', f.paymentInstructions, 'shown on every unpaid invoice'),
        h('div', { class: 'row' }, field('Default terms', f.defaultTermsDays, 'days, for new customers'), field('Default currency', f.currency, 'for new customers')),
        h('div', { class: 'row' }, field('Invoice number prefix', f.numberPrefix), field('Next number', f.nextNumber, 'given to the next invoice issued')),
        error, h('div', { style: 'display:flex;justify-content:flex-end' }, h('button', { class: 'btn primary', type: 'submit' }, 'Save profile')))),
    h('div', { class: 'aside' }, h('div', {}, h('div', { class: 'muted small strong', style: 'margin:0 2px 8px' }, 'How your next invoice will be headed'), preview),
      h('p', { class: 'muted small', style: 'margin:0 2px' }, 'Time zone, default tax, the public address and receipts are in ', h('a', { href: '#/settings', style: 'text-decoration:underline' }, 'Settings'), '.'))));
  draw();
}

async function adminAudit(host, params) {
  const f = { area: params.get('area') || '', who: '', from: '', to: '', q: params.get('q') || '' };
  const limit = 25;
  let offset = 0, seq = 0, timer;
  const query = () => { const p = new URLSearchParams(); for (const [k, v] of Object.entries(f)) if (v) p.set(k, v); return p; };
  const list = h('div', { class: 'card' });
  const area = h('select', { 'aria-label': 'Area', onchange: () => { f.area = area.value; offset = 0; load(); } });
  const who = h('select', { 'aria-label': 'Who', onchange: () => { f.who = who.value; offset = 0; load(); } });
  const from = h('input', { type: 'date', 'aria-label': 'From', max: state.meta.today, onchange: () => { f.from = from.value; offset = 0; load(); } });
  const to = h('input', { type: 'date', 'aria-label': 'To', max: state.meta.today, onchange: () => { f.to = to.value; offset = 0; load(); } });
  const search = h('input', { type: 'search', placeholder: 'Search invoice, customer or detail', 'aria-label': 'Search the audit log', value: f.q,
    oninput: () => { clearTimeout(timer); timer = setTimeout(() => { f.q = search.value.trim(); offset = 0; load(); }, 250); } });
  const options = (select, first, values, labels, chosen) => fill(select, h('option', { value: '' }, first),
    [...new Set(values.concat(chosen ? [chosen] : []))].map(v => h('option', { value: v, selected: v === chosen }, labels[v] || v)));
  function show(e) {
    const link = auditLink(e);
    dialog({ title: (ACTIONS[e.action] || [e.action])[0], wide: true, hint: `${stamp(e.at)} · ${ACTORS[e.actor] || e.actor}`,
      body: [h('dl', { class: 'kv left' }, h('dt', {}, 'Reference'), h('dd', {}, e.label || '–'), h('dt', {}, 'What happened'), h('dd', {}, e.summary),
        e.before ? [h('dt', {}, 'Before'), h('dd', {}, e.before)] : null, e.after ? [h('dt', {}, 'After'), h('dd', {}, e.after)] : null,
        h('dt', {}, 'Action'), h('dd', { class: 'mono' }, e.action), h('dt', {}, 'Entry'), h('dd', {}, '#' + e.id)),
        link ? h('a', { class: 'btn sm', href: link, style: 'width:fit-content', onclick: ev => ev.target.closest('dialog').close() }, e.entity === 'customer' || e.entity === 'payer' ? 'Open the customer' : 'Open the invoice') : null] });
  }
  async function load() {
    const mine = ++seq;
    const p = query(); p.set('offset', offset); p.set('limit', limit);
    const page = await act(() => get('/admin/audit?' + p));
    if (!page || mine !== seq) return;
    options(area, 'All areas', page.entities, AREAS, f.area);
    options(who, 'Anyone', page.actors, ACTORS, f.who);
    const filtered = Object.values(f).some(Boolean);
    fill(list, page.entries.length ? [h('div', { class: 'table-wrap' }, h('table', { class: 'table audit' },
      h('thead', {}, h('tr', {}, h('th', {}, 'When and who'), h('th', {}, 'What'), h('th', {}, 'Details'), h('th', { class: 'hide-sm' }, 'Before and after'))),
      h('tbody', {}, page.entries.map(e => h('tr', { class: 'link', onclick: () => show(e) },
        h('td', { class: 'when' }, stamp(e.at), h('div', { class: 'muted small' }, ACTORS[e.actor] || e.actor)), h('td', {}, actionPill(e.action)),
        h('td', { class: 'what' }, h('div', { class: 'strong' }, rowButton(e.label || 'Details', () => show(e))), h('div', { class: 'muted small' }, e.summary)),
        h('td', { class: 'hide-sm diff' }, e.before || e.after ? [e.before ? h('div', { class: 'was' }, e.before) : null, e.after ? h('div', { class: 'now' }, e.after) : null] : '–'))))),
      h('div', { class: 'pager' }, h('span', {}, `${offset + 1} to ${offset + page.entries.length} of ${page.total.toLocaleString('en')}`),
        h('div', {}, h('button', { class: 'btn sm', disabled: offset === 0, onclick: () => { offset = Math.max(0, offset - limit); load(); } }, 'Newer'),
          h('button', { class: 'btn sm', disabled: offset + page.entries.length >= page.total, onclick: () => { offset += limit; load(); } }, 'Older'))))]
      : h('div', { class: 'empty' }, h('b', {}, filtered ? 'No entries match' : 'Nothing has been recorded yet'), filtered ? 'Try a wider date range or another filter.' : 'Changes appear here as they are made.'));
  }
  fill(host,
    h('div', { class: 'filters' }, field('Area', area), field('Who', who), field('From', from), field('To', to), h('label', { class: 'field wide' }, h('span', {}, 'Search'), search),
      h('button', { class: 'btn', onclick: () => download('/export/audit.csv?' + query(), `audit-log-${state.meta.today}.csv`) }, icon('down'), 'Export CSV')),
    list);
  options(area, 'All areas', [], AREAS, f.area);
  options(who, 'Anyone', [], ACTORS, f.who);
  await load();
}

function adminData(host, a, reload) {
  const d = a.data;
  const result = h('div', { class: 'muted small', role: 'status' }, 'Reads every page of the file and confirms the indexes and links between records agree.');
  const check = h('button', { class: 'btn', onclick: async () => {
    check.disabled = true;
    const r = await act(() => api('POST', '/admin/integrity'));
    check.disabled = false;
    if (!r) return;
    fill(result, h('span', { class: 'pill ' + (r.ok ? 'good' : 'bad') }, r.ok ? 'No problems found' : plural(r.problems.length, 'problem') + ' found'), ` Checked ${stamp(r.checkedAt)}`,
      r.ok ? null : h('pre', { class: 'msg', style: 'margin-top:10px' }, r.problems.join('\n')));
  } }, 'Check integrity');
  const backup = h('button', { class: 'btn primary', disabled: !a.backupFolder, onclick: async () => {
    backup.disabled = true;
    const b = await act(() => api('POST', '/admin/backups'));
    backup.disabled = false;
    if (b) { toast(`Backup taken: ${b.name} (${bytes(b.sizeBytes)})`); reload(); }
  } }, icon('down'), 'Back up now');
  fill(host, h('div', { class: 'grid two even' },
    h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'Database'), h('span', { class: 'pill ' + (d.health.ok ? 'good' : 'bad') }, d.health.ok ? 'Healthy' : 'Needs attention')),
      h('div', { class: 'body' }, d.health.ok ? null : h('p', { class: 'error-text', style: 'margin-bottom:12px' }, d.health.problem),
        h('dl', { class: 'kv' }, h('dt', {}, 'Size'), h('dd', {}, bytes(d.sizeBytes)),
          h('dt', {}, 'Schema version'), h('dd', {}, d.schemaVersion === d.expectedSchemaVersion ? `${d.schemaVersion}, up to date` : `${d.schemaVersion} (expected ${d.expectedSchemaVersion})`),
          h('dt', {}, 'SQLite'), h('dd', {}, d.sqliteVersion),
          h('dt', {}, 'Last automatic run'), h('dd', {}, d.lastRun ? `${stamp(d.lastRun)} · ${ago(d.lastRun, d.now).toLowerCase()}` : 'Not yet'),
          a.backupFolder && a.backupFolder !== 'backups' ? [h('dt', {}, 'Data folder'), h('dd', { class: 'mono' }, a.backupFolder.replace(/\/backups$/, ''))] : null),
        h('div', { class: 'integrity' }, check, result))),
    h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'What is stored'), h('span', { class: 'note' }, d.counts.reduce((t, c) => t + c.rows, 0).toLocaleString('en') + ' rows')),
      h('div', { class: 'table-wrap', style: 'margin-top:8px' }, h('table', { class: 'table' },
        h('tbody', {}, d.counts.map(c => h('tr', {}, h('td', {}, c.name), h('td', { class: 'num strong' }, c.rows.toLocaleString('en'))))))))),
  h('div', { class: 'card' }, h('div', { class: 'card-head wrap' }, h('div', {}, h('h2', {}, 'Backups'),
      h('p', { class: 'note', style: 'margin-top:2px' }, a.backupFolder ? ['A complete copy of the books, safe to take while the server runs. One is taken every day, as set in Settings; those you take yourself are never deleted for you. Kept ', a.backupFolder === 'backups' ? 'on the server.' : ['in ', h('span', { class: 'mono' }, a.backupFolder)]] : 'This server was started without a data folder, so it has nowhere to keep backups.')), backup),
    a.backups.length ? h('div', { class: 'table-wrap', style: 'margin-top:10px' }, h('table', { class: 'table' },
      h('thead', {}, h('tr', {}, h('th', {}, 'File'), h('th', {}, 'Taken'), h('th', { class: 'num' }, 'Size'), h('th'))),
      h('tbody', {}, a.backups.map(b => h('tr', {}, h('td', { class: 'mono', style: 'white-space:nowrap' }, b.name), h('td', { style: 'white-space:nowrap' }, stamp(b.createdAt), h('div', { class: 'muted small' }, ago(b.createdAt, d.now).toLowerCase())),
        h('td', { class: 'num' }, bytes(b.sizeBytes)),
        h('td', { class: 'num' }, h('button', { class: 'icon-btn', 'aria-label': `Download ${b.name}`, title: 'Download', onclick: () => downloadFile('/admin/backups/' + b.name, b.name) }, icon('down')),
          h('button', { class: 'icon-btn', 'aria-label': `Delete ${b.name}`, title: 'Delete', onclick: () => confirmDialog('Delete this backup?', `${b.name} is removed from the backups folder for good. The books themselves are not touched.`, 'Delete backup',
            async () => { await api('DELETE', '/admin/backups/' + b.name); toast('Backup deleted'); reload(); }) }, icon('trash'))))))))
      : h('div', { class: 'empty' }, h('b', {}, 'No backups yet'), a.backupFolder ? 'One is taken every day unless that is switched off in Settings. Take one now before a big change.' : '')));
}

function adminAutomation(host, a, reload) {
  const auto = a.automation, d = a.data;
  const when = n => n === 0 ? ['On the due date', ''] : n < 0 ? [`${plural(-n, 'day')} before`, 'it is due'] : [`${plural(n, 'day')} after`, 'the due date'];
  const pause = () => dialog({ title: 'Pause every reminder?', submit: 'Pause all reminders',
    body: h('p', {}, 'No reminder will be sent for any invoice until you resume. Invoices stay overdue in your reports and recurring invoices are still created. When you resume, each invoice gets its latest reminder, not the ones it missed.'),
    onSubmit: async () => { await api('POST', '/admin/reminders/pause'); toast('Every reminder is on hold'); reload(); } });
  fill(host,
    h('div', { class: 'card switch' + (auto.remindersPaused ? ' off' : ''), style: 'margin-bottom:16px' },
      h('div', {}, h('div', { class: 'state' }, auto.remindersPaused ? 'Every reminder is on hold' : 'Reminders are being sent'),
        h('p', { class: 'muted' }, auto.remindersPaused ? `Paused ${stamp(auto.pausedAt)}. Nothing is chased until you resume.`
          : `${plural(auto.unpaidInvoices, 'unpaid invoice')} covered` + (auto.heldInvoices ? `, ${auto.heldInvoices} with ${auto.heldInvoices === 1 ? 'its' : 'their'} own pause until a promised date.` : '.'))),
      auto.remindersPaused
        ? h('button', { class: 'btn primary', onclick: async () => { if (await act(() => api('POST', '/admin/reminders/resume'), 'Reminders are being sent again')) reload(); } }, 'Resume reminders')
        : h('button', { class: 'btn', onclick: pause }, 'Pause all reminders')),
    h('div', { class: 'grid two' },
      h('div', { class: 'card rail' }, h('div', { class: 'card-head', style: 'padding-bottom:12px' }, h('h2', {}, 'Reminder rules'), h('a', { class: 'note', href: '#/reminders', style: 'text-decoration:underline' }, 'Edit rules')),
        auto.rules.length ? auto.rules.map(r => h('div', { class: 'rule' + (r.rule.active && !auto.remindersPaused ? '' : ' off') },
          h('div', { class: 'when' }, when(r.rule.offsetDays)[0], h('small', {}, when(r.rule.offsetDays)[1])),
          h('div', { style: 'min-width:0' }, h('div', { class: 'strong', style: 'white-space:nowrap;overflow:hidden;text-overflow:ellipsis' }, r.rule.subject),
            h('div', { class: 'muted small' }, `${plural(r.sent, 'message')} sent` + (r.failed ? `, ${r.failed} failed` : '') + (r.lastSentAt ? ` · last ${ago(r.lastSentAt, d.now).toLowerCase()}` : ''))),
          h('span', { class: 'pill plain ' + (!r.rule.active ? '' : auto.remindersPaused ? 'warn' : 'good') }, !r.rule.active ? 'Off' : auto.remindersPaused ? 'On hold' : 'On')))
          : h('div', { class: 'empty' }, h('b', {}, 'No reminder rules'), 'Late invoices are not chased until you add one.')),
      h('div', { class: 'card' }, h('div', { class: 'card-head' }, h('h2', {}, 'Automatic runs'), h('span', { class: 'pill ' + (auto.health.ok ? 'good' : 'bad') }, auto.health.ok ? 'Running' : 'Stalled')),
        h('div', { class: 'body' }, auto.health.ok ? null : h('p', { class: 'error-text', style: 'margin-bottom:12px' }, auto.health.problem),
          h('dl', { class: 'kv' }, h('dt', {}, 'Last run'), h('dd', {}, auto.lastRun ? `${stamp(auto.lastRun)} · ${ago(auto.lastRun, d.now).toLowerCase()}` : 'Not yet'),
            h('dt', {}, 'Runs'), h('dd', {}, 'Every minute; reminders from the hour chosen in Settings'),
            h('dt', {}, 'Recurring schedules'), h('dd', {}, `${auto.activeSchedules} active`),
            h('dt', {}, 'Next recurring invoice'), h('dd', {}, auto.nextScheduledInvoice ? `${day(auto.nextScheduledInvoice)} · ${relative(auto.nextScheduledInvoice)}` : 'None scheduled'),
            h('dt', {}, 'Email'), h('dd', {}, a.security.emailSimulated ? 'Simulated: recorded, never sent' : 'Delivered by the configured mailer')),
          h('button', { class: 'btn', style: 'margin-top:14px', onclick: runNow }, 'Run now')))));
}

function adminSecurity(host, a) {
  const s = a.security;
  const row = (title, text, tone, label, extra) => h('div', {}, h('div', {}, h('b', {}, title), h('p', {}, text)), h('span', { class: 'pill ' + tone }, label), extra || null);
  fill(host, h('div', { class: 'card checks' },
    row('Accounts', 'Every account has its own password and its own books, kept in a file of their own that no other account is given. Passwords are stored only as salted hashes.', 'good', 'Required'),
    row('Access key', s.accessKey ? 'Scripts with the server\'s key can read and change these books through the API. It is never shown here; to change it, restart the server with a new REMIT_KEY.'
      : 'No key opens these books: they can be reached only by signing in.', s.accessKey ? 'info' : 'good', s.accessKey ? 'In use' : 'None'),
    row('Listening on', s.loopbackOnly ? 'Only programs on this machine can connect. Put a TLS proxy in front before opening it to anyone else.'
      : 'Reachable from other machines. Remit speaks plain HTTP, so it should sit behind a TLS proxy.', s.loopbackOnly ? 'good' : 'warn', `${s.host}:${s.port}`),
    row('Host name check', s.loopbackOnly ? 'Requests addressed to any other host name are refused, so a page on another site cannot read the books through your browser. Changes asked for by another site are refused too.'
      : 'Off, because the server is reached by whatever name its proxy uses.', s.loopbackOnly ? 'good' : '', s.loopbackOnly ? 'On' : 'Off'),
    row('Content security policy', 'Pages may load only this server\'s own files and run no inline script.', 'good', 'On', h('code', { class: 'policy' }, s.contentPolicy)),
    row('Customer invoice links', 'Each invoice has its own unguessable link. Links open without signing in so customers can read what they owe.', 'info', 'Open by design'),
    row('Request log', s.requestLog ? 'One line per request is printed, with invoice link tokens left out.' : 'Off. Start the server with --log to print one line per request.', s.requestLog ? 'good' : '', s.requestLog ? 'On' : 'Off'),
    row('Email', s.emailSimulated ? 'Simulated: every message is recorded in the outbox and nothing leaves this machine.' : 'Messages are handed to the configured mailer.', 'info', s.emailSimulated ? 'Simulated' : 'Live')));
}

// ---------- router ----------
let navId = 0, navigated = false;
// The browser cannot restore a position on a page that is not drawn yet, so each entry in the history remembers its own.
history.scrollRestoration = 'manual';
const positions = new Map();
let entry = history.state?.entry ?? Date.now(), lastEntry = Date.now(), scrollTo = null;
history.replaceState({ entry }, '');
/** Draws the open page again after a change. The button that was pressed is replaced too, so focus moves as it does for a new page. */
function reload() { navigated = true; return route(); }
async function route() {
  const mine = ++navId;
  pageLoad.abort(); pageLoad = new AbortController();
  const [path, queryString = ''] = (location.hash.slice(1) || '/').split('?');
  const parts = path.split('/').filter(Boolean);
  const params = new URLSearchParams(queryString);
  document.querySelectorAll('dialog[open]').forEach(d => d.close());
  try {
    const meta = await get('/meta');
    if (mine !== navId) return;
    if (!meta.account) { if (state.meta) signedOut(); else welcome(meta); return; }
    if (state.meta && state.meta.account.id !== meta.account.id) { restart('#/'); return; }       // somebody else signed in, in another tab
    if (/^sign(in|up)$/.test(parts[0])) { location.hash = '#/'; return; }
    state.meta = meta;
    if (state.meta.toReview != null) state.bankCount = state.meta.toReview;
    const [a, b, c] = parts;
    if (!a) await overview();
    else if (a === 'invoices' && !b) await invoiceList(params);
    else if (a === 'invoices' && b === 'new') await invoiceEditor(null, params);
    else if (a === 'invoices' && c === 'edit') await invoiceEditor(Number(b), params);
    else if (a === 'invoices') await invoiceDetail(Number(b));
    else if (a === 'customers' && !b) await customerList(params);
    else if (a === 'customers' && c === 'statement') await customerStatement(Number(b));
    else if (a === 'customers') await customerDetail(Number(b));
    else if (a === 'recurring') await recurring();
    else if (a === 'bank') await bank(params);
    else if (a === 'reminders') await reminders();
    else if (a === 'reports') await reports();
    else if (a === 'settings') await settings();
    else if (a === 'admin' && !c) await admin(b, params);
    else if (a === 'account' && !b) await accountPage();
    else throw new ApiError('That page does not exist', 404);
    document.title = (document.querySelector('.head h1')?.textContent || 'Remit') + ' · Remit';
    // The page was rebuilt, so the link that was pressed is gone and focus fell back to the top of the document.
    // Put it on the new page, where a keyboard continues from and a screen reader starts reading.
    if (navigated && mine === navId && (document.activeElement === document.body || !document.activeElement)) document.getElementById('main')?.focus({ preventScroll: true });
    navigated = false;
    if (scrollTo != null && mine === navId) { window.scrollTo(0, scrollTo); scrollTo = null; }
  } catch (e) {
    if (e.status === 401 || mine !== navId) return;
    if (!state.meta) { document.getElementById('app').replaceChildren(h('div', { class: 'gate' }, h('div', { class: 'card empty' }, h('b', {}, 'Cannot reach the server'), e.message, h('div', {}, h('button', { class: 'btn', onclick: route }, 'Try again'))))); return; }
    shell('', [head(e.status === 404 ? 'Not found' : 'Something went wrong'), h('div', { class: 'card empty' }, h('b', {}, e.message), h('div', {}, h('a', { class: 'btn', href: '#/' }, 'Back to the overview')))]);
    document.title = (e.status === 404 ? 'Not found' : 'Something went wrong') + ' · Remit';
  }
}
function start() { route(); }
/** Set by a page that holds typed work: whether leaving now would lose any. */
let unsaved = null, here = location.hash;
window.addEventListener('hashchange', () => {
  const to = location.hash;
  if (unsaved && unsaved()) {
    history.replaceState({ entry }, '', here || '#/');           // stay put until the question is answered
    if (document.querySelector('dialog[open]')) return;
    dialog({ title: 'Leave without saving?', submit: 'Discard changes', danger: true, body: h('p', {}, 'What you typed on this invoice has not been saved.'),
      onSubmit: async () => { unsaved = null; location.hash = to; } });
    return;
  }
  positions.set(entry, window.scrollY);
  const back = history.state?.entry;
  if (back == null) { entry = ++lastEntry; history.replaceState({ entry }, ''); } else entry = back;
  scrollTo = back == null ? 0 : positions.get(back) || 0;
  unsaved = null; here = to; navigated = true; route();
});
window.addEventListener('beforeunload', e => { if (unsaved && unsaved()) e.preventDefault(); });
// "#main" would be read as a page by the router, so the skip link moves focus itself.
document.querySelector('.skip').addEventListener('click', e => { e.preventDefault(); document.getElementById('main')?.focus(); });
start();
