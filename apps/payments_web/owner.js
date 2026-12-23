// For a restaurant's owner: opens Stripe's own form. Bank and identity details are typed at Stripe, never here.
import { h, post, run } from './common.js';
const app = document.getElementById('app');
const token = location.hash.slice(1);
const out = h('div', { role: 'status' });
const show = (...k) => app.replaceChildren(h('div.card.stack', ...k, out));
const call = (b) => post('/functions/v1/pay/owner', { token, ...b });

function result(d, email) {
  if (d.state === 'READY') return show(h('h1', 'All done'), h('p.note.good', `${d.restaurant} can take card payments. The money goes to your bank account.`), h('p.mute', 'You can close this page.'));
  if (d.state === 'CHECKING') return show(h('h1', 'Stripe is checking your details'), h('p', 'This usually takes a few minutes, sometimes a day or two. You don\'t have to do anything.'), again(email));
  return show(h('h1', `${d.restaurant}: a few details are still needed`), h('p', 'Continue the form where you left off.'), openBtn(email));
}
const openBtn = (email) => h('button.main', { onclick: (e) => run(e.target, out, async () => { location.href = (await call({ email, action: 'open' })).url; }) }, 'Open the form');
const again = (email) => h('button', { onclick: (e) => run(e.target, out, async () => result(await call({ email }), email)) }, 'Check again');

try {
  const d = await call({});
  const email = h('input', { type: 'email', autocomplete: 'email', required: true });
  const btn = h('button.main', { type: 'submit' }, 'Continue');
  show(
    h('h1', `Card payments for ${d.restaurant}`),
    h('p', 'To pay you, Stripe needs your business details, your ID and your bank account. It takes about 10 minutes. Stripe is the company that handles the cards; what you type there goes to Stripe, not to us.'),
    h('form.stack', { onsubmit: (e) => { e.preventDefault(); run(btn, out, async () => {
      const r = await call({ email: email.value });
      if (r.state === 'WAITING_FOR_OWNER') location.href = (await call({ email: email.value, action: 'open' })).url;
      else result(r, email.value);
    }); } }, h('label', 'Your email', h('small', 'The one we sent this link to.'), email), btn),
  );
} catch (e) {
  show(h('h1', 'This link can\'t be opened'), h('p', e.message));
}
