(function(){
var F='var(--ink)';
function mascot(mood,size){
 var F='var(--on-magenta)', s='" fill="none" stroke-linecap="round" stroke-width="5" style="stroke:'+F+'"';
 var eyes = mood==='excited' ? '<path d="M38 66q7-10 14 0M68 66q7-10 14 0'+s+'/>' : '<g class="eyes"><circle cx="45" cy="63" r="6" style="fill:'+F+'"/><circle cx="75" cy="63" r="6" style="fill:'+F+'"/></g>';
 var brow = mood==='sorry' ? '<path d="M37 53l14-5M83 53l-14-5'+s+'/>' : '';
 var mouth = mood==='sorry' ? '<path d="M50 88q10-8 20 0'+s+'/>' : '<path class="mouth" d="M47 77q13 20 26 0z" style="fill:'+F+'"/>';
 var steam = mood==='cooking' ? '<path d="M20 28q-9-9 0-18M100 28q9-9 0-18" fill="none" style="stroke:var(--ink)" stroke-width="4" stroke-linecap="round"/>' : '';
 return '<svg class="pip" width="'+(size||96)+'" height="'+(size||96)+'" viewBox="0 0 120 120" role="img" aria-label="Pip the takeout bag mascot, '+(mood||'happy')+'">'+steam+
 '<path d="M44 26C44 2 76 2 76 26" fill="none" style="stroke:var(--ink)" stroke-width="6"/>'+
 '<path d="M24 24l9 7 9-7 9 7 9-7 9 7 9-7 9 7 9-7 5 82q0 8-8 8H27q-8 0-8-8z" style="fill:var(--magenta)"/>'+(mood==='excited'?'<g fill="none" stroke-width="7" stroke-linecap="round" style="stroke:var(--magenta)"><path class="armL" d="M27 62Q8 54 7 34"/><path class="armR" d="M93 62q19-8 20-28"/></g>':'')+eyes+brow+mouth+'</svg>';
}
function say(host,bubble,mood,text,voice){
 clearInterval(host.timer); host.innerHTML=mascot(mood,host.dataset.size); bubble.setAttribute('aria-label',text);
 var calm=matchMedia('(prefers-reduced-motion: reduce)').matches, i=0;
 if(calm){bubble.textContent=text;}else{
  host.classList.add('talking'); bubble.textContent='';
  host.timer=setInterval(function(){bubble.textContent=text.slice(0,++i); if(i>=text.length){clearInterval(host.timer);host.classList.remove('talking');}},28);
 }
 if(voice){try{speechSynthesis.cancel();var u=new SpeechSynthesisUtterance(text);u.lang='en-US';u.pitch=1.35;speechSynthesis.speak(u);}catch(e){}}
}
var ART={
 burger:'<ellipse cx="60" cy="101" rx="46" ry="7" fill="#000" opacity=".13"/><path d="M17 52C17 28 36 17 60 17s43 11 43 35z" fill="#e8962e"/><path d="M28 36q12-13 32-13" fill="none" stroke="#ffd08a" stroke-width="5" stroke-linecap="round"/><g fill="#fff1cf"><ellipse cx="48" cy="34" rx="3" ry="1.8"/><ellipse cx="66" cy="28" rx="3" ry="1.8"/><ellipse cx="80" cy="39" rx="3" ry="1.8"/></g><path d="M14 56q8-8 15 0t16 0 15 0 15 0 16 0 15 0l-3 8H17z" fill="#5da52f"/><rect x="18" y="61" width="84" height="8" rx="4" fill="#d8352a"/><rect x="15" y="69" width="90" height="14" rx="7" fill="#6b3319"/><path d="M20 68h80l-9 8-8-5-9 12-9-13H38l-9 7z" fill="#ffc22e"/><path d="M18 83h84q-2 15-18 15H36q-16 0-18-15z" fill="#dd8a27"/>',
 chicken:'<ellipse cx="60" cy="101" rx="46" ry="7" fill="#000" opacity=".13"/><path d="M19 50C19 27 38 18 60 18s41 9 41 32z" fill="#eaa23c"/><path d="M30 35q11-11 30-11" fill="none" stroke="#ffd795" stroke-width="5" stroke-linecap="round"/><path d="M13 63l8-9 10 5 9-7 11 6 11-6 11 6 10-5 9 7 12-3 3 12-9 10-12-3-9 8-12-5-11 7-11-6-12 4-8-8-9-3z" fill="#c9781f"/><g fill="#eaa94a"><circle cx="30" cy="68" r="5"/><circle cx="52" cy="65" r="6"/><circle cx="76" cy="69" r="5"/><circle cx="93" cy="65" r="4"/></g><path d="M18 76q9-6 17 1t17 0 17 0 17 0 16-1l-3 8H21z" fill="#6cb33a"/><path d="M19 83h82q-2 16-18 16H37q-16 0-18-16z" fill="#dd8f2d"/>',
 fries:'<ellipse cx="60" cy="108" rx="32" ry="6" fill="#000" opacity=".13"/><g fill="#ffc933" stroke="#d99a12" stroke-width="1.5"><path d="M32 22l10-2 8 50-10 2z"/><path d="M47 12h10v56H47z"/><path d="M62 18l10 2-8 50-10-2z"/><path d="M76 14l10 4-16 52-9-3z"/><path d="M28 40l8-6 18 34-8 5z"/><path d="M88 32l7 7-24 33-7-5z"/></g><path d="M28 55q32 18 64 0l-9 50q-1 5-6 5H43q-5 0-6-5z" fill="#c2107a"/><path d="M36 70q24 11 48 0l-2 11q-22 10-44 0z" fill="#fff" opacity=".9"/>',
 shake:'<ellipse cx="60" cy="109" rx="28" ry="5" fill="#000" opacity=".13"/><path d="M68 36L80 6h9L78 37z" fill="#c2107a"/><path d="M34 46h52l-8 58q-1 5-6 5H48q-5 0-6-5z" fill="#f6dfae"/><path d="M40 52l7 52" stroke="#fff" stroke-width="5" opacity=".7" stroke-linecap="round"/><path d="M37 66h46l-3 22H40z" fill="#c2107a"/><rect x="29" y="40" width="62" height="9" rx="4.5" fill="#e9d3e0"/><path d="M34 40q-2-14 13-14 3-13 17-9 13-3 13 9 13 1 9 14z" fill="#fff6e4" stroke="#eed9b4" stroke-width="2"/><circle cx="55" cy="16" r="7" fill="#d1203a"/>'
};
function food(k,size){return '<svg width="'+(size||96)+'" height="'+(size||96)+'" viewBox="0 0 120 120" aria-hidden="true">'+ART[k]+'</svg>';}
var IC={menu:'M4 7h16M4 12h16M4 17h10',orders:'M7 3h10v18l-2.5-2-2.5 2-2.5-2L7 21zM10 8h4M10 12h4',gift:'M4 10h16v10H4zM3 7h18v3H3zM12 7v13M12 7C9 2 5 5 9 7M12 7c3-5 7-2 3 0',user:'M12 12a4 4 0 100-8 4 4 0 000 8zM4 21c1-8 15-8 16 0',sound:'M4 9v6h4l5 4V5L8 9zM17 9q3 3 0 6',mute:'M4 9v6h4l5 4V5L8 9zM17 9l5 6M22 9l-5 6',sort:'M7 4v16M3 8l4-4 4 4M17 20V4M13 16l4 4 4-4',pin:'M12 22s7-7 7-12a7 7 0 10-14 0c0 5 7 12 7 12zM12 12a2 2 0 100-4 2 2 0 000 4z'};
function icon(n,s){return '<svg width="'+(s||20)+'" height="'+(s||20)+'" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="'+IC[n]+'"/></svg>';}
function calm(){return matchMedia('(prefers-reduced-motion: reduce)').matches;}
function celebrate(host){
 if(calm())return;
 host.classList.remove('yay');void host.offsetWidth;host.classList.add('yay');
 for(var i=0;i<14;i++){var c=document.createElement('span'),a=i/14*6.283,r=34+(i%3)*12;c.className='confetti';c.style.background=i%2?'var(--magenta)':'var(--plum)';host.appendChild(c);
  c.animate([{transform:'translate(0,0) scale(1)',opacity:1},{transform:'translate('+Math.cos(a)*r+'px,'+Math.sin(a)*r+'px) rotate('+i*70+'deg) scale(.4)',opacity:0}],{duration:850,easing:'cubic-bezier(.2,.7,.3,1)'}).onfinish=c.remove.bind(c);}
}
function fly(from,to,html,box){
 if(calm())return;
 var a=from.getBoundingClientRect(),b=to.getBoundingClientRect(),o=box.getBoundingClientRect(),k=o.width/box.offsetWidth||1,e=document.createElement('span');
 e.className='flyer';e.innerHTML=html;box.appendChild(e);
 var x=(a.left-o.left)/k-box.clientLeft,y=(a.top-o.top)/k-box.clientTop,x2=(b.left-o.left)/k-box.clientLeft,y2=(b.top-o.top)/k-box.clientTop;
 e.animate([{transform:'translate('+x+'px,'+y+'px) scale(1)'},{transform:'translate('+(x+x2)/2+'px,'+(Math.min(y,y2)-70)+'px) scale(.9) rotate(12deg)',offset:.45},{transform:'translate('+x2+'px,'+y2+'px) scale(.2) rotate(40deg)',opacity:.5}],{duration:650,easing:'ease-in',fill:'forwards'}).onfinish=e.remove.bind(e);
}

var DIET={
 v:['Vegetarian','<circle cx="12" cy="12" r="11" fill="#1f7a3a"/><path d="M6.5 7l5.5 11L17.5 7" fill="none" stroke="#fff" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>'],
 vg:['Vegan','<circle cx="12" cy="12" r="10.2" fill="#fff" stroke="#1f7a3a" stroke-width="2"/><path d="M6.5 16.5C6 9.5 11 6 18 6c0 7-3.5 11.5-9.5 11.5" fill="#2e9e5b"/><path d="M6.5 17.5c2.5-4 5-6 8-7.5" fill="none" stroke="#fff" stroke-width="1.5" stroke-linecap="round"/>'],
 ch:['Chicken','<circle cx="12" cy="12" r="11" fill="#fff1d6" stroke="#c9792f" stroke-width="1.4"/><circle cx="14.6" cy="9.4" r="5" fill="#c9792f"/><path d="M11.4 12.6L6.2 17.8" stroke="#6b4328" stroke-width="2.6" stroke-linecap="round"/><circle cx="5.3" cy="16.2" r="1.7" fill="#6b4328"/><circle cx="7.8" cy="18.9" r="1.7" fill="#6b4328"/>']
};
function diet(k,s){var d=DIET[k];s=s||16;return '<svg class="dt" width="'+s+'" height="'+s+'" viewBox="0 0 24 24" role="img" aria-label="'+d[0]+'"><title>'+d[0]+'</title>'+d[1]+'</svg>';}
var HOT=['','Mild','Medium','Hot'];
function chili(on,s){return '<svg width="'+s+'" height="'+s+'" viewBox="0 0 24 24" aria-hidden="true" style="opacity:'+(on?1:.28)+'"><path d="M16.5 7.5c3.2 1 4.4 4.2 2.6 7.6-2.2 4.2-7.6 6.6-14.1 5.9 3.7-1.8 5.2-4.2 6.2-8.2.6-2.4 2.6-5.3 5.3-5.3z" fill="'+(on?'var(--chili)':'currentColor')+'"/><path d="M16.5 7.5c-.2-1.8.8-3.1 2.4-3.6" fill="none" stroke="#2e9e5b" stroke-width="2.2" stroke-linecap="round"/></svg>';}
function spice(n,s){if(!n)return '';s=s||14;var o='';for(var i=1;i<=3;i++)o+=chili(i<=n,s);return '<span class="sp" role="img" aria-label="Spice level: '+HOT[n]+'" title="'+HOT[n]+'" style="display:inline-flex;align-items:center;gap:1px;color:var(--muted)">'+o+'</span>';}
function marks(i,s){var o='';(i.d||[]).forEach(function(k){o+=diet(k,s||16)});o+=spice(i.sp,(s||16)-2);return o;}
function legend(){return '<div class="legend" style="display:flex;flex-wrap:wrap;gap:4px 12px;align-items:center;font-size:12px;color:var(--muted)"><span>'+diet('v',14)+' Vegetarian</span><span>'+diet('vg',14)+' Vegan</span><span>'+diet('ch',14)+' Chicken</span><span>'+spice(2,12)+' Spice: mild, medium, hot</span></div>';}
window.Pip={diet:diet,spice:spice,marks:marks,legend:legend,celebrate:celebrate,fly:fly,mascot:mascot,say:say,food:food,icon:icon};
})();