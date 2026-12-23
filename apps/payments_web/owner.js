// For a restaurant's owner: opens Stripe's own form. Bank and identity details are typed at Stripe, never here.
import { h, icon, post, run } from './common.js';
const token = location.hash.slice(1);
// Stripe sends the owner here with ?back=1. A finished form ends our link, so then an ended link means "done".
const back = new URLSearchParams(location.search).has('back');
const KEY = `owner:${token.slice(0, 16)}`; // the email, so the owner doesn't type it again in this tab
const out = h('div', { role: 'status' });
const box = h('div.stack');
// on a phone the story shrinks to its title once the owner has started (see .brief)
const show = (...k) => { page.classList.toggle('brief', back || k[0] instanceof SVGElement); box.replaceChildren(h('div.stack.rise', ...k), out); };
const call = (b) => post('/functions/v1/pay/owner', { token, ...b });

const step = (i, title, text) => h('li', icon(i), h('div', h('strong', title), h('span.mute', text)));
const page = h('div.split',
  h('aside.story', h('p.brand.dot', 'Payments'),
    h('div.stack', h('h2.dot', 'Get paid by card, straight to your bank'),
      h('ol.steps', step('shop', 'Your business', 'Name, address and what you sell'), step('id', 'Your ID', 'So Stripe knows it\'s really you'), step('bank', 'Your bank', 'Where the money should go'))),
    h('p.mute', 'Stripe is the company that handles the cards. What you type on its form goes to Stripe, not to us.')),
  h('main.do', box));
document.getElementById('app').append(page);

const trail = (n) => h('ol.trail', ['Details sent', 'Stripe checks them', 'Card payments start'].map((t, i) => h(i < n ? 'li.done' : i === n ? 'li.now' : 'li', t)));
function finished() {
  document.title = 'All done';
  show(icon('check', 'mark good'), h('h1.dot', 'All done'), h('p.lead', 'Your details are with Stripe. Checking them usually takes a few minutes, sometimes a day or two.'), trail(1),
    h('p.mute', 'You don\'t have to do anything else. If Stripe needs more from you, you\'ll hear from us. You can close this page.'));
}
function result(d, email) {
  if (d.state === 'READY') { document.title = 'Ready'; return show(icon('check', 'mark good'), h('h1.dot', 'You\'re ready'), h('p.lead', `${d.restaurant} can take card payments. The money goes to your bank account.`), trail(3), h('p.mute', 'You can close this page.')); }
  if (d.state === 'CHECKING') return show(icon('clock', 'mark'), h('h1.dot', 'Stripe is checking your details'), h('p.lead', 'This usually takes a few minutes, sometimes a day or two. You don\'t have to do anything.'), trail(1), again(email));
  return show(h('h1.dot', 'A few details are still needed'), h('p.lead', `Continue the form for ${d.restaurant} where you left off.`), openBtn(email));
}
const open = async (email) => { sessionStorage.setItem(KEY, email); location.href = (await call({ email, action: 'open' })).url; };
const openBtn = (email) => h('button.main.big', { onclick: (e) => run(e.target, out, () => open(email)) }, 'Open the form');
const again = (email) => h('button.big', { onclick: (e) => run(e.target, out, () => check(email)) }, 'Check again');
async function check(email) {
  try { result(await call({ email }), email); } catch (e) {
    if (e.code !== 'link_ended') throw e;
    finished(); // this email opened the link before, so it ended because the form is complete
  }
}

async function start() {
  out.replaceChildren();
  try {
    const d = await call({}), known = back && sessionStorage.getItem(KEY);
    if (known) return await check(known);
    const email = h('input', { type: 'email', autocomplete: 'email', required: true, placeholder: 'you@restaurant.com' });
    const btn = h('button.main.big', { type: 'submit' }, 'Continue');
    show(
      h('h1.dot', back ? 'Welcome back' : 'Card payments'),
      h('p.lead', back ? `Enter your email to see where ${d.restaurant} stands.` : `Set up ${d.restaurant} in about 10 minutes. Have your ID and bank details ready.`),
      h('form.stack', { onsubmit: (e) => { e.preventDefault(); run(btn, out, async () => {
        const r = await call({ email: email.value });
        if (r.state === 'WAITING_FOR_OWNER' && !back) await open(email.value);
        else result(r, email.value);
      }); } }, h('label', 'Your email', h('small', 'The one we sent this link to'), email), btn),
    );
  } catch (e) {
    if (e.code === 'link_ended' && back) return finished();
    if (e.code === 'link_ended') return show(icon('cross', 'mark'), h('h1.dot', 'This link has ended'), h('p.lead', 'Links work for 7 days, and end once your details are complete. Ask us for a new one if you still need it.'));
    show(icon('cross', 'mark bad'), h('h1.dot', 'That didn\'t work'), h('p.lead', { role: 'alert' }, e.message), h('button.main.big', { onclick: start }, 'Try again'));
  }
}
start();
