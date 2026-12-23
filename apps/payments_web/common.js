// Shared by the payments pages. The publishable key is meant to be public; it opens nothing by itself.
export const SUPABASE_URL = 'https://mjuxzellwtompiojnhph.supabase.co';
export const PUBLISHABLE_KEY = 'sb_publishable_4ZW9mk4Xj5kNl_yQLLHm_Q_JOYnjWlX';
// Only on this computer: ?api=http://localhost:… points the pages at a local copy.
const local = ['localhost', '127.0.0.1'].includes(location.hostname) ? new URLSearchParams(location.search).get('api') || sessionStorage.getItem('pay_api') : null;
if (local) sessionStorage.setItem('pay_api', local);
export const BASE = local || SUPABASE_URL;

/** h('div.card', {onclick}, 'text', child…). Text is always text, never HTML. */
export function h(tag, props, ...kids) {
  if (props instanceof Node || Array.isArray(props) || typeof props !== 'object' || props === null) { kids.unshift(props); props = {}; }
  const [name, ...cls] = tag.split('.');
  const el = document.createElement(name || 'div');
  if (cls.length) el.className = cls.join(' ');
  for (const [k, v] of Object.entries(props)) {
    if (v === undefined || v === null || v === false) continue;
    if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k in el && !k.startsWith('aria') && k !== 'list') el[k] = v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  el.append(...kids.flat(9).filter((x) => x !== null && x !== undefined && x !== false).map((x) => (x instanceof Node ? x : String(x))));
  return el;
}
/** Line icons, drawn on a 24-unit square. */
const ICONS = {
  check: ['M7.6 12.4l3 3 5.8-6.4'], back: ['M13.6 8.4L10 12l3.6 3.6'], cross: ['M9 9l6 6M15 9l-6 6'], clock: ['M12 7.6V12l3 2'],
  shop: ['M4 10v9.5h16V10M3 9.5L5 4.5h14l2 5a3 3 0 01-6 0 3 3 0 01-6 0 3 3 0 01-6 0zM10 19.5V15h4v4.5'], id: ['M3 5.5h18v13H3zM6.5 15.5a2.5 2.5 0 015 0M9 11.2a1.6 1.6 0 100-3.2 1.6 1.6 0 000 3.2zM14.5 10h3.500M14.5 13.500h3.500'],
  bank: ['M3.5 9.500L12 4.500l8.500 5zM5.500 9.500v8M10 9.500v8M14 9.500v8M18.500 9.500v8M3.500 19.500h17'], lock: ['M6 11h12v8.500H6zM8.500 11V8a3.500 3.500 0 017 0v3'], chart: ['M4 19.500h16M7 16v-4M12 16V6M17 16V9'],
  mug: ['M5 8h11v8a3 3 0 01-3 3H8a3 3 0 01-3-3zM16 10h1.500a2.500 2.500 0 010 5H16M8.500 5.500v-1M12.500 5.500v-1'], tote: ['M5 9h14l1 10.500H4zM8.500 11.500V7a3.500 3.500 0 017 0v4.500'], tee: ['M9 4.500L4 7l1.500 4L8 10v9.500h8V10l2.500 1L20 7l-5-2.500a3 3 0 01-6 0z'],
};
const NS = 'http://www.w3.org/2000/svg';
export function icon(name, cls = '') {
  const s = document.createElementNS(NS, 'svg');
  for (const [k, v] of [['viewBox', '0 0 24 24'], ['aria-hidden', 'true'], ['class', cls]]) s.setAttribute(k, v);
  if (cls.startsWith('mark')) { const c = document.createElementNS(NS, 'circle'); for (const [k, v] of [['cx', 12], ['cy', 12], ['r', 10.5]]) c.setAttribute(k, v); s.append(c); }
  for (const d of ICONS[name]) { const p = document.createElementNS(NS, 'path'); p.setAttribute('d', d); s.append(p); }
  return s;
}
export const money = (cents, cur = 'usd') => new Intl.NumberFormat('en-US', { style: 'currency', currency: cur.toUpperCase() }).format((cents || 0) / 100);
export const when = (iso) => (iso ? new Date(iso).toLocaleString('en-US', { dateStyle: 'medium', timeStyle: 'short' }) : '');

export async function post(path, body, token) {
  let r;
  try {
    r = await fetch(BASE + path, { method: 'POST', headers: { 'content-type': 'application/json', apikey: PUBLISHABLE_KEY, ...(token ? { authorization: `Bearer ${token}` } : {}) }, body: JSON.stringify(body) });
  } catch {
    throw Object.assign(new Error('No connection. Check your internet and try again.'), { status: 0 });
  }
  const d = await r.json().catch(() => ({}));
  if (!r.ok) throw Object.assign(new Error(d.error_description || d.msg || d.error || `Something went wrong (${r.status}).`), { status: r.status, code: d.code });
  return d;
}

/** Run an action from a button: busy state, and the error shown where it happened. */
export async function run(btn, out, fn) {
  const label = btn.textContent;
  btn.disabled = true;
  btn.textContent = 'Working…';
  out.replaceChildren();
  try {
    return await fn();
  } catch (e) {
    out.replaceChildren(h('p.note.bad', { role: 'alert' }, e.message));
  } finally {
    btn.disabled = false;
    btn.textContent = label;
  }
}
