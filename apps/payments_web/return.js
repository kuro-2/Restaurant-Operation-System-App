// Where the payment page sends the guest. It never says "paid": only the app knows, because it asks.
import { h } from './common.js';
const left = new URLSearchParams(location.search).get('payment') === 'left';
document.getElementById('app').append(
  h('h1', left ? 'You left the payment page' : 'Thank you'),
  h('p', left ? 'Nothing was charged. Go back to the app to try again.' : 'Go back to the app. It shows your order as soon as the payment is confirmed.'),
  h('p.mute', 'You can close this page.'),
);
