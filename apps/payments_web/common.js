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
