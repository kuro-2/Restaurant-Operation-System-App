// Where the payment page sends the guest. It never says "paid": only the app knows, because it asks.
import { h, icon } from './common.js';
const left = new URLSearchParams(location.search).get('payment') === 'left';
if (left) document.title = 'Nothing was charged';
const hint = h('p.mute', { role: 'status' });
// a page may only close itself when the app opened it, so say what to do when the browser refuses
const close = () => { window.close(); setTimeout(() => { hint.textContent = 'Your app is still open. Close this page or switch back to it.'; }, 300); };
document.getElementById('app').append(h('div.split',
  h('div.photo', h('img', { src: 'img/pcd-logo.png', alt: 'Prime Concepts Detroit', width: 900, height: 590 })),
  h('main.do', h('div.stack.rise',
    icon(left ? 'back' : 'check', left ? 'mark' : 'mark good'),
    h('h1.dot', left ? 'Nothing was charged' : 'Thank you'),
    h('p.lead', left ? 'You left the payment page before paying. Go back to the app to try again.' : 'Go back to the app. It updates by itself as soon as your payment is confirmed.'),
    !left && h('ol.trail', h('li.done', 'Payment sent'), h('li.now', 'Confirming with the restaurant'), h('li', 'Follow it in the app')),
    h('button.main.big', { onclick: close }, 'Back to the app'), hint)),
));
