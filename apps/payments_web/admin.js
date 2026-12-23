// The payments admin page, for our own team. Sign-in is a normal Supabase login; the pay function then checks
// that the person is on the team (pay.staff). Nothing here decides anything: every rule is on the server.
import { h, icon, money, post, run, when } from './common.js';
const root = document.getElementById('app');
const KEY = 'pay_admin_session';
let session = JSON.parse(sessionStorage.getItem(KEY) || 'null');
let live = sessionStorage.getItem('pay_live') === '1', tab = 'restaurants', home = null;

// ---- sign-in -------------------------------------------------------------------------------------------
const keep = (s) => { session = s && { access: s.access_token, refresh: s.refresh_token, until: Date.now() + (s.expires_in - 60) * 1000 }; session ? sessionStorage.setItem(KEY, JSON.stringify(session)) : sessionStorage.removeItem(KEY); };
async function api(action, b = {}) {
  if (Date.now() > session.until) {
    try { keep(await post('/auth/v1/token?grant_type=refresh_token', { refresh_token: session.refresh })); } catch (e) { if (e.status) { signOut(); throw new Error('Please sign in again.'); } throw e; }
  }
  return await post('/functions/v1/pay/admin', { action, live, ...b }, session.access);
}
function signOut() { keep(null); home = null; signIn(); }
function signIn(msg) {
  const out = h('div', msg ? h('p.note.bad', { role: 'alert' }, msg) : '');
  const email = h('input', { type: 'email', autocomplete: 'username', required: true }), pass = h('input', { type: 'password', autocomplete: 'current-password', required: true });
  const btn = h('button.main.big', { type: 'submit' }, 'Sign in');
  const point = (i, title, text) => h('li', icon(i), h('div', h('strong', title), h('span.mute', text)));
  root.replaceChildren(h('div.split.brief', h('aside.story', h('p.brand.dot', 'Payments'),
    h('div.stack', h('h2.dot', 'Every restaurant\'s card payments in one place'), h('ol.steps', point('shop', 'Restaurants', 'Add one and send its owner the form'), point('chart', 'Payments', 'See, check and refund'), point('lock', 'Apps', 'Each one has its own key'))),
    h('p.mute', 'Stripe handles the cards. No card number ever reaches us.')),
  h('main.do', h('form.stack.rise', { onsubmit: (e) => { e.preventDefault(); run(btn, out, async () => { keep(await post('/auth/v1/token?grant_type=password', { email: email.value, password: pass.value })); await start(); }); } },
    h('h1.dot', 'Sign in'), h('p.lead', 'For our own team.'), h('label', 'Email', email), h('label', 'Password', pass), btn, out))));
}

// ---- words ---------------------------------------------------------------------------------------------
const STATE = { NEW: ['Account not made yet', 'bad'], WAITING_FOR_OWNER: ['Waiting for the owner', 'warn'], MORE_NEEDED: ['More details needed', 'warn'], CHECKING: ['Stripe is checking', ''], READY: ['Ready', 'good'] };
const PAY = { waiting: ['Waiting', ''], paid: ['Paid', 'good'], failed: ['Failed', 'bad'], expired: ['Closed, not paid', ''], refunded: ['Refunded', 'warn'] };
const NEED = [[/external_account/, 'bank account'], [/verification\.(document|additional)/, 'photo of an ID'], [/tos_acceptance/, 'agreement with Stripe'], [/ssn|id_number/, 'social security number'], [/tax_id/, 'tax ID'], [/dob/, 'date of birth'], [/address/, 'address'], [/phone/, 'phone number'], [/email/, 'email'], [/url|product_description|business_profile|mcc/, 'website or what the business sells'], [/statement_descriptor/, 'name on card statements'], [/owners|directors|executives|representative|person/, 'the owners'], [/first_name|last_name|name/, 'name']];
const needs = (list) => [...new Set(list.map((r) => (NEED.find(([re]) => re.test(r)) || [0, r.replace(/[._]/g, ' ')])[1]))].join(', ');
const badge = ([text, tone]) => h(tone ? `span.badge.${tone}` : 'span.badge', text);
const stripeLink = (p) => (p.provider_payment_id ? `https://dashboard.stripe.com/${live ? '' : 'test/'}connect/accounts/${p.account}` : null);

function dialog(title, body, { ok, okText = 'Save', danger } = {}) {
  const out = h('div', { role: 'status' });
  const d = h('dialog', { 'aria-label': title });
  const btn = ok && h(danger ? 'button.danger' : 'button.main', { type: 'submit' }, okText);
  d.append(h('form.stack', { onsubmit: (e) => { e.preventDefault(); run(btn, out, async () => { if ((await ok()) !== false) d.close(); }); } }, h('h2', title), body, out,
    h('div.row', btn, h('button', { type: 'button', onclick: () => d.close() }, ok ? 'Cancel' : 'Close'))));
  d.addEventListener('close', () => d.remove());
  document.body.append(d);
  d.showModal();
  return d;
}
const secret = (label, value) => {
  const b = h('button', { type: 'button', onclick: async () => { await navigator.clipboard.writeText(value); b.textContent = 'Copied'; } }, 'Copy');
  return h('div.tight', h('strong', label), h('div.row', h('code', value), b));
};
const field = (label, props = {}, hint) => { const i = h('input', { type: 'text', ...props }); return { i, el: h('label', label, hint && h('small', hint), i) }; };

// ---- restaurants ---------------------------------------------------------------------------------------
function addRestaurant() {
  const f = {
    name: field('Restaurant name', { required: true }), owner_name: field('Owner\'s name'), owner_email: field('Owner\'s email', { type: 'email', required: true }),
    legal_name: field('Legal company name', {}, 'As on the tax papers'), tax_id: field('Tax ID (EIN)', { inputMode: 'numeric' }, 'Goes to Stripe only, not kept here'), phone: field('Business phone', { type: 'tel' }),
    website: field('Website', { type: 'url', placeholder: 'https://' }), support_email: field('Email for guests', { type: 'email' }), statement_name: field('Name on card statements', { minLength: 5, maxLength: 22 }, '5 to 22 letters'),
  };
  const kind = h('select', h('option', { value: 'company' }, 'Company (LLC, Inc.)'), h('option', { value: 'individual' }, 'One person, no company'));
  dialog(`Add a ${live ? 'live' : 'test'} restaurant`, h('div.stack', h('p.mute', 'Fill in what you know. The owner fills in the rest on Stripe\'s form: ID, bank account and signature.'),
    h('div.grid', f.name.el, f.owner_name.el, f.owner_email.el, h('label', 'Type of business', kind), f.legal_name.el, f.tax_id.el, f.phone.el, f.website.el, f.support_email.el, f.statement_name.el)), {
    okText: 'Add restaurant',
    ok: async () => {
      try {
        const { merchant } = await api('merchant_add', { ...Object.fromEntries(Object.entries(f).map(([k, v]) => [k, v.i.value.trim()])), business_type: kind.value });
        await load();
        ownerLink(merchant);
      } catch (e) {
        await load(); // the restaurant may be there without its account; it shows in the list
        throw e;
      }
    },
  });
}
async function ownerLink(m) {
  const { url } = await api('owner_link', { id: m.id });
  const mail = `mailto:${encodeURIComponent(m.owner_email)}?subject=${encodeURIComponent(`Card payments for ${m.name}`)}&body=${encodeURIComponent(`Hello${m.owner_name ? ` ${m.owner_name}` : ''},\n\nTo pay ${m.name} for card orders, Stripe needs a few details from you: your ID, your bank account and your signature. It takes about 10 minutes:\n\n${url}\n\nUse this email address (${m.owner_email}) to open it. The link works for 7 days.\n`)}`;
  dialog(`Link for ${m.owner_name || 'the owner'} of ${m.name}`, h('div.stack', h('p', `Send this to ${m.owner_email}. It works for 7 days and asks for that email. A new link ends the old one.`), secret('Link', url), h('a.btn.main', { href: mail }, 'Write the email')));
}
function editRestaurant(m) {
  const f = { name: field('Name', { value: m.name, required: true }), owner_name: field('Owner\'s name', { value: m.owner_name || '' }), owner_email: field('Owner\'s email', { type: 'email', value: m.owner_email || '', required: true }),
    fee_percent: field('Our fee, %', { type: 'number', step: '0.01', min: 0, max: 30, value: m.fee_percent }, 'Taken from each payment for our company'), fee_fixed_cents: field('Our fee, cents per payment', { type: 'number', min: 0, max: 10000, value: m.fee_fixed_cents }) };
  dialog(m.name, h('div.grid', Object.values(f).map((x) => x.el)), { ok: async () => { await api('merchant_save', { id: m.id, name: f.name.i.value, owner_name: f.owner_name.i.value, owner_email: f.owner_email.i.value, fee_percent: Number(f.fee_percent.i.value), fee_fixed_cents: Number(f.fee_fixed_cents.i.value) }); await load(); } });
}
function restaurants() {
  const card = (m) => {
    const out = h('div', { role: 'status' });
    const act = (text, fn, cls = 'button') => h(cls, { type: 'button', onclick: (e) => run(e.target, out, fn) }, text);
    const toggle = async () => {
      if (live && !confirm(m.accepting ? `Stop card payments at ${m.name}? Guests can't pay by card until you turn it on again.` : `Start taking real card payments at ${m.name}?`)) return;
      await api('merchant_save', { id: m.id, accepting: !m.accepting }); await load();
    };
    return h('section.card.stack', h('div.row.between', h('div.who', h('span.face', { 'aria-hidden': 'true' }, m.name.trim()[0].toUpperCase()), h('div.tight', h('h3', m.name), h('p.mute', 'Name for apps: ', h('code', m.slug)))), h('div.row', badge(STATE[m.state]), m.state === 'READY' && badge(m.can_charge ? ['Payments on', 'good'] : ['Payments off', 'bad']))),
      m.requirements.length > 0 && h('p.note.warn', 'Still missing: ', needs(m.requirements), '.'),
      m.charges_enabled && !m.payouts_enabled && h('p.note.warn', 'Cards work, but Stripe can\'t pay out to the bank yet.'),
      h('p.mute', `${m.owner_name ? `${m.owner_name}, ` : ''}${m.owner_email || ''} · last 30 days `, h('span.num', money(m.paid_30d_cents, m.currency)), m.apps.length ? ` · used by ${m.apps.join(', ')}` : ' · no app uses it yet', Number(m.fee_percent) || m.fee_fixed_cents ? ` · our fee ${Number(m.fee_percent)}% + ${m.fee_fixed_cents}¢` : ''),
      h('div.row', m.state === 'NEW' ? act('Make the Stripe account', async () => { await api('merchant_account', { id: m.id }); await load(); }, 'button.main') : m.state !== 'READY' && act('Link for the owner', () => ownerLink(m), 'button.main'),
        m.charges_enabled && act(m.accepting ? 'Turn payments off' : 'Turn payments on', toggle, m.accepting ? 'button.danger' : 'button.main'), m.state !== 'NEW' && act('Check with Stripe', async () => { await api('merchant_check', { id: m.id }); await load(); }), h('button', { onclick: () => editRestaurant(m) }, 'Edit')), out);
  };
  const all = home.merchants, tile = (v, text) => h('div.card.tile', h('strong', v), h('span', text));
  const cur = [...new Set(all.map((m) => m.currency))]; // one total only makes sense in one currency
  return h('div.stack', all.length > 0 && h('div.tiles', cur.length === 1 && tile(money(all.reduce((n, m) => n + Number(m.paid_30d_cents), 0), cur[0]), 'Paid, last 30 days'), tile(`${all.filter((m) => m.can_charge).length} of ${all.length}`, 'Taking cards'), tile(all.filter((m) => m.state !== 'READY').length, 'Not ready yet')),
    h('div.row.between', h('h2', 'Restaurants'), h('button.main', { onclick: addRestaurant }, 'Add a restaurant')),
    home.merchants.length ? home.merchants.map(card) : h('p.card.mute', live ? 'No live restaurant yet. Try everything in test first.' : 'No test restaurant yet. Add the first one.'));
}

// ---- payments ------------------------------------------------------------------------------------------
function payments() {
  const box = h('div.stack'), out = h('div', { role: 'status' });
  const q = h('input', { type: 'search', placeholder: 'Order, email or payment number', 'aria-label': 'Search payments' });
  const who = h('select', { 'aria-label': 'Restaurant', onchange: () => find() }, h('option', { value: '' }, 'All restaurants'), home.merchants.map((m) => h('option', { value: m.id }, m.name)));
  const go = h('button', { type: 'submit' }, 'Search');
  let list = [];
  const row = (p) => h('tr', h('td', h('strong', p.restaurant_name), h('div.mute', p.description || p.reference)), h('td', badge(PAY[p.status]), p.disputed && h('div', badge(['Disputed', 'bad'])), p.reason && h('div.mute', p.reason)),
    h('td', when(p.created_at), h('div.mute', p.card ? p.card.label : p.app)), h('td.end.num', money(p.amount, p.currency), p.refunded_amount > 0 && h('div.mute', `${money(p.refunded_amount, p.currency)} back`)), h('td.end', h('button.link', { onclick: () => one(p) }, 'Open')));
  const draw = () => box.replaceChildren(list.length ? h('div.card.scroll', h('table', h('thead', h('tr', ['Restaurant', 'Status', 'When'].map((x) => h('th', x)), h('th.end', 'Amount'), h('th.end', h('span', { 'aria-label': 'Open' }, '')))), h('tbody', list.map(row)))) : h('p.card.mute', 'No payments found.'),
    list.length && list.length % 50 === 0 ? h('button', { onclick: (e) => run(e.target, out, () => find(true)) }, 'Show older') : '');
  async function find(more) {
    const r = await api('payments', { merchant_id: who.value, search: q.value, before: more ? list.at(-1).created_at : null });
    list = more ? [...list, ...r.payments] : r.payments;
    draw();
  }
  function one(p) {
    const left = (p.paid_amount || 0) - (p.refunds || []).filter((r) => r.status !== 'failed').reduce((n, r) => n + r.amount, 0);
    const msg = h('div', { role: 'status' });
    const d = dialog(`${money(p.amount, p.currency)} at ${p.restaurant_name}`, h('div.stack',
      h('div.row', badge(PAY[p.status]), p.late && badge(['Paid too late, sent back', 'warn'])), p.reason && h('p', p.reason),
      h('div.tight', [['App', p.app], ['For', p.description], ['App\'s number', p.reference], ['Payment number', p.payment_id], ['Started', when(p.created_at)], ['Paid', when(p.paid_at)], ['Card', p.card?.label], ['Our fee', p.fee ? money(p.fee, p.currency) : '']].filter(([, v]) => v).map(([k, v]) => h('p', h('span.mute', `${k}: `), v))),
      (p.refunds || []).length > 0 && h('div.tight', h('strong', 'Refunds'), p.refunds.map((r) => h('p', `${money(r.amount, p.currency)} · ${{ pending: 'on its way', succeeded: 'done', failed: 'failed' }[r.status]}${r.error ? ` (${r.error})` : ''}`))),
      stripeLink(p) && h('a', { href: stripeLink(p), target: '_blank', rel: 'noopener' }, 'Open the restaurant\'s account in Stripe'), msg,
      h('div.row', left > 0 && h('button.danger', { type: 'button', onclick: () => { d.close(); refund(p, left); } }, 'Refund'),
        h('button', { type: 'button', onclick: (e) => run(e.target, msg, async () => { await api('payment_check', { payment_id: p.payment_id }); await find(); msg.replaceChildren(h('p.note.good', 'Checked with Stripe. The list is up to date.')); }) }, 'Check with Stripe'))));
  }
  function refund(p, left) {
    const id = crypto.randomUUID(); // the same try can't refund twice
    const amount = field('Amount in dollars', { type: 'number', step: '0.01', min: 0.01, max: left / 100, value: (left / 100).toFixed(2), required: true });
    dialog(`Refund ${p.restaurant_name}`, h('div.stack', h('p.note.warn', 'For PCD orders, refund in PCD Kitchen instead, so the order and Toast stay right. Use this one only when that isn\'t possible.'), h('p', `Goes back to ${p.card?.label || 'the card'} from the restaurant's Stripe balance. This can't be undone.`), amount.el), {
      okText: 'Refund', danger: true, ok: async () => { const r = await api('refund', { payment_id: p.payment_id, amount: Math.round(Number(amount.i.value) * 100), request_id: id }); if (r.status === 'failed') throw new Error(r.error || 'Stripe refused the refund.'); await find(); },
    });
  }
  find().catch((e) => box.replaceChildren(h('p.note.bad', { role: 'alert' }, e.message)));
  return h('div.stack', h('h2', 'Payments'), h('form.find', { onsubmit: (e) => { e.preventDefault(); run(go, out, () => find()); } }, q, who, go), out, box);
}

// ---- apps ----------------------------------------------------------------------------------------------
function editApp(a) {
  const name = field('Name', { value: a?.name || '', required: true, disabled: !!a }), url = field('Address for updates', { type: 'url', placeholder: 'https://', value: a?.update_url || '' }, 'We send every change of a payment here, signed. Can be added later.');
  const boxes = home.merchants.map((m) => { const c = h('input', { type: 'checkbox', checked: !!a?.merchants.includes(m.id) }); return { m, c, el: h('label.check', c, m.name) }; });
  dialog(a ? a.name : `Add a ${live ? 'live' : 'test'} app`, h('div.stack', name.el, url.el, h('div', h('strong', 'Restaurants it may use'), boxes.length ? boxes.map((b) => b.el) : h('p.mute', 'Add a restaurant first.'))), {
    okText: a ? 'Save' : 'Add app',
    ok: async () => { const r = await api('app_save', { id: a?.id, name: a ? undefined : name.i.value, update_url: url.i.value, merchants: boxes.filter((b) => b.c.checked).map((b) => b.m.id) }); await load(); if (r.access_key) keys(r); },
  });
}
const FONTS = { default: 'Standard', montserrat: 'Montserrat', nunito: 'Nunito', inter: 'Inter', lato: 'Lato', lora: 'Lora', open_sans: 'Open Sans', raleway: 'Raleway', roboto: 'Roboto', source_sans_pro: 'Source Sans' };
function editLook(a) {
  const l = home.looks[a.id] || {}, own = Object.keys(l).length > 0;
  const pick = (label, list, v) => { const i = h('select', Object.entries(list).map(([k, t]) => h('option', { value: k, selected: k === v }, t))); return { i, el: h('label', label, i) }; };
  const on = h('input', { type: 'checkbox', checked: own, onchange: () => { more.hidden = !on.checked; } });
  const f = { background: field('Background', { type: 'color', value: l.background || '#171717' }), button: field('Button', { type: 'color', value: l.button || '#151515' }), corners: pick('Corners', { rounded: 'Rounded', pill: 'Pill', square: 'Square' }, l.corners), font: pick('Font', FONTS, l.font) };
  const logo = field('Logo address', { type: 'url', placeholder: 'https://', value: l.logo || '' }, 'Takes the place of the restaurant\'s name. Shown very small, so best left empty.');
  const pic = field('Icon address', { type: 'url', placeholder: 'https://', value: l.icon || '' }, 'A square picture beside the restaurant\'s name.');
  const more = h('div.stack', { hidden: !own }, h('div.grid', Object.values(f).map((x) => x.el)), pic.el, logo.el);
  dialog(`Card page for ${a.name}`, h('div.stack', h('p.mute', 'How Stripe\'s card page looks when guests come from this app.'), h('label.check', on, 'Use this app\'s own look'), more), {
    ok: async () => { await api('app_look', { id: a.id, look: on.checked ? { ...Object.fromEntries(Object.entries(f).map(([k, x]) => [k, x.i.value])), logo: logo.i.value.trim(), icon: pic.i.value.trim() } : {} }); await load(); } });
}
const keys = (r) => dialog(`Keys for ${r.name}`, h('div.stack', h('p.note.warn', 'Shown once. Put them in the app\'s own settings on its server now; never in an email or chat.'), secret('Access key', r.access_key), r.signing_secret && secret('Signing secret', r.signing_secret)));
function apps() {
  const card = (a) => {
    const out = h('div', { role: 'status' });
    return h('section.card.stack', h('div.row.between', h('h3', a.name), badge(a.active ? ['On', 'good'] : ['Off', 'bad'])),
      h('p.mute', 'Key ', h('code', a.key_hint), ` · ${a.merchants.length} restaurant${a.merchants.length === 1 ? '' : 's'} · `, a.update_url ? h('span', 'updates to ', h('code', a.update_url)) : 'no address for updates'),
      a.updates_waiting > 0 && h('p.note.warn', `${a.updates_waiting} update${a.updates_waiting === 1 ? '' : 's'} not received yet. ${a.update_error || ''}`),
      h('div.row', h('button', { onclick: () => editApp(a) }, 'Edit'), h('button', { onclick: () => editLook(a) }, 'Card page look'), h('button', { onclick: (e) => run(e.target, out, async () => { if (confirm(`Make a new access key for ${a.name}? The old one stops working at once.`)) keys(await api('app_save', { id: a.id, new_key: true })); await load(); }) }, 'New access key'),
        h(a.active ? 'button.danger' : 'button', { onclick: (e) => run(e.target, out, async () => { if (confirm(a.active ? `Turn ${a.name} off? It can't take or refund payments until you turn it on.` : `Turn ${a.name} on?`)) await api('app_save', { id: a.id, active: !a.active }); await load(); }) }, a.active ? 'Turn off' : 'Turn on')), out);
  };
  const out = h('div', { role: 'status' });
  return h('div.stack', h('div.row.between', h('h2', 'Apps'), h('button.main', { onclick: () => editApp() }, 'Add an app')), home.apps.length ? home.apps.map(card) : h('p.card.mute', 'No app yet. Each app that takes payments gets its own key here.'),
    !live && h('section.card.stack', h('h3', 'Demo shop'), h('p.mute', 'A small shop that isn\'t PCD, to try payments with test money at every test restaurant.'), h('div.row', h('button', { onclick: (e) => run(e.target, out, async () => { const r = await api('demo_setup'); await load(); out.replaceChildren(); alert(`The demo shop is ready with ${r.restaurants} test restaurant${r.restaurants === 1 ? '' : 's'}.`); }) }, 'Set up the demo shop'), h('a.btn', { href: 'demo.html', target: '_blank', rel: 'noopener' }, 'Open the demo shop')), out));
}

// ---- frame ---------------------------------------------------------------------------------------------
const TABS = { restaurants: ['Restaurants', restaurants], payments: ['Payments', payments], apps: ['Apps', apps] };
function draw() {
  const s = home.setup, a = home.attention;
  const mode = (v, text) => h(v ? 'button.live' : 'button', { 'aria-pressed': String(live === v), onclick: async () => { if (live === v) return; live = v; sessionStorage.setItem('pay_live', v ? '1' : '0'); await start(); } }, text);
  const env = live ? 'LIVE' : 'TEST';
  root.replaceChildren(
    h('header.top', h('div.row.between', h('div.row', h('h1.dot', 'Payments'), h('div.seg', { role: 'group', 'aria-label': 'Test or live' }, mode(false, 'Test'), mode(true, 'Live · real money'))), h('div.row', h('span.mute', home.me), h('button.link', { onclick: signOut }, 'Sign out'))),
      h('nav', { 'aria-label': 'Pages' }, h('div.row', Object.entries(TABS).map(([k, [t]]) => h('button', { 'aria-current': tab === k ? 'page' : null, onclick: () => { tab = k; draw(); } }, t))))),
    h('main.stack',
      (!s.stripe_key || !s.webhook_secret) && h('div.note.warn.tight', { role: 'status' }, h('strong', `${live ? 'Live' : 'Test'} payments aren't set up yet`), !s.stripe_key && h('p', 'Add ', h('code', `STRIPE_${env}_KEY`), ' in Supabase → Edge Functions → Secrets.'), !s.webhook_secret && h('p', 'Add ', h('code', `STRIPE_${env}_WEBHOOK_SECRET`), ' there too, from the webhook in Stripe.')),
      s.stripe_key && s.webhook_secret && home.merchants.some((m) => m.charges_enabled) && !home.last_event_at && h('p.note.warn', 'Stripe hasn\'t sent any update yet. Check the webhook\'s address in Stripe; it must listen to connected accounts.'),
      a.disputes.map((d) => h('p.note.bad', h('strong', `Dispute: ${money(d.amount, d.currency)} at ${d.restaurant}. `), d.dispute.due_by ? `Answer by ${when(d.dispute.due_by)} in the restaurant's Stripe account.` : 'See the restaurant\'s Stripe account.')),
      a.refund_failures.map((r) => h('p.note.bad', h('strong', `Refund failed: ${money(r.amount, r.currency)} at ${r.restaurant}. `), r.error || '')),
      TABS[tab][1]()));
}
async function load() { home = await api('home'); draw(); }
async function start() {
  try { await load(); } catch (e) {
    if (e.code === 'not_on_team') { keep(null); return signIn(e.message); }
    if (!session) return signIn(e.message);
    root.replaceChildren(h('main.small', h('div.card.stack', h('h1.dot', 'Payments'), h('p.note.bad', { role: 'alert' }, e.message), h('div.row', h('button.main', { onclick: start }, 'Try again'), h('button', { onclick: signOut }, 'Sign out')))));
  }
}
session ? start() : signIn();
