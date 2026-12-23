// The demo shop: another app using the payment service. Test money only.
import { h, icon, money, post, run } from './common.js';
const app = h('main.small');
document.getElementById('app').append(app);
const out = h('div', { role: 'status' });
const call = (b) => post('/functions/v1/demo-shop', b);
const id = new URLSearchParams(location.search).get('payment_id');
const LOOK = { paid: ['check', 'mark good'], refunded: ['check', 'mark good'], failed: ['cross', 'mark bad'], expired: ['back', 'mark'], waiting: ['clock', 'mark'] };
const SAY = { waiting: ['Not paid yet', 'warn'], paid: ['Paid', 'good'], failed: ['Not paid', 'bad'], expired: ['Closed without paying', 'bad'], refunded: ['Refunded', 'good'] };

async function status() {
  const p = await call({ action: 'status', payment_id: id });
  const [text, tone] = SAY[p.status];
  app.replaceChildren(h('div.card.stack', h('div.stack.rise', icon(...LOOK[p.status]), h('h1.dot', text),
    h(`p.note.${tone}`, money(p.amount, p.currency), p.card ? ` · ${p.card.label}` : '', p.reason ? ` · ${p.reason}` : '')),
    h('p.mute', 'Payment ', h('code', p.payment_id)),
    h('div.row',
      p.status === 'waiting' && h('a.btn.main', { href: p.pay_url }, 'Back to the payment page'),
      p.status === 'waiting' && h('button', { onclick: (e) => run(e.target, out, async () => { await call({ action: 'cancel', payment_id: id }); await status(); }) }, 'Cancel'),
      p.status === 'paid' && h('button', { onclick: (e) => run(e.target, out, async () => { await call({ action: 'refund', payment_id: id }); await status(); }) }, 'Refund'),
      h('button', { onclick: (e) => run(e.target, out, status) }, 'Check again'),
      h('a.btn', { href: 'demo.html' }, 'Buy something else')), out));
}
async function shop() {
  const d = await call({ action: 'shop' });
  if (!d.ready || !d.restaurants.length) return app.replaceChildren(h('div.card.stack', h('h1.dot', 'Demo shop'), h('p.note.warn', d.ready ? 'No test restaurant is ready to take payments yet.' : 'The demo shop isn\'t set up yet. Set it up on the payments page, under Apps.')));
  const who = h('select', d.restaurants.map((r) => h('option', { value: r.id }, r.name)));
  app.replaceChildren(h('div.card.stack', h('h1.dot', 'Demo shop'), h('p.mute', 'Test money only. Pay with card ', h('code', '4242 4242 4242 4242'), ', any later date and any CVC. Card ', h('code', '4000 0000 0000 0002'), ' is declined.'),
    h('label', 'Paid to', who),
    h('div', d.items.map((i) => h('div.item', icon(['mug', 'tote', 'tee'].includes(i.id) ? i.id : 'shop'), h('div', h('strong', i.name), h('span.mute', money(i.price))), h('button.main', { 'aria-label': `Buy ${i.name}`, onclick: (e) => run(e.target, out, async () => { location.href = (await call({ action: 'buy', item: i.id, restaurant: who.value })).pay_url; }) }, 'Buy')))), out));
}
try {
  await (id ? status() : shop());
} catch (e) {
  app.replaceChildren(h('div.card.stack', h('h1.dot', 'Demo shop'), h('p.note.bad', { role: 'alert' }, e.message), h('a', { href: 'demo.html' }, 'Start again')));
}
