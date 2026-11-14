/// The page a tablet or phone opens to be the customer display. One file with
/// no outside requests: it draws the same four screens as the second monitor
/// from the messages the till sends over /events.
String lanDisplayPage(String nonce) => _page.replaceAll('{{NONCE}}', nonce);

/// A tiny page that asks for the pairing code.
String lanPairPage(String nonce, {String? error}) => '''<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Cave Restaurants customer display</title>
<style nonce="$nonce">
body{margin:0;min-height:100vh;display:grid;place-items:center;background:#182643;color:#fff;font:16px system-ui,sans-serif}
form{width:min(340px,90vw);text-align:center}
h1{font-size:22px;margin:0 0 6px}p{margin:0 0 18px;color:#cbd5e0}
input{width:100%;box-sizing:border-box;font-size:32px;text-align:center;letter-spacing:.3em;padding:12px;border-radius:12px;border:0;margin-bottom:12px}
button{width:100%;font-size:18px;padding:14px;border:0;border-radius:12px;background:#3fc7bd;color:#182643;font-weight:700}
.e{color:#fbd38d;margin-bottom:10px}
</style></head><body>
<form method="post" action="/pair">
<h1>Customer display</h1><p>Enter the code shown in Cave Restaurants, Settings, Customer display.</p>
${error == null ? '' : '<div class="e">$error</div>'}
<input name="code" inputmode="numeric" maxlength="6" autofocus autocomplete="off" placeholder="000000">
<button type="submit">Connect</button></form></body></html>''';

const _page = r'''<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="mobile-web-app-capable" content="yes"><meta name="apple-mobile-web-app-capable" content="yes">
<title>Customer display</title>
<style nonce="{{NONCE}}">
:root{--bg:#f8f8f8;--panel:#fff;--text:#182643;--muted:#525c72;--line:#e2e8f0;--brand:#047283;--on:#fff;--soft:rgba(4,114,131,.12)}
[data-theme=dark]{--bg:#182643;--panel:#26334e;--text:#fff;--muted:rgba(255,255,255,.72);--line:rgba(255,255,255,.16);--brand:#179d9f;--on:#182643;--soft:rgba(23,157,159,.22)}
[data-theme=black]{--bg:#1d1d1b;--panel:#2b2b29;--text:#fff;--muted:rgba(255,255,255,.72);--line:rgba(255,255,255,.16);--brand:#179d9f;--on:#1d1d1b;--soft:rgba(23,157,159,.22)}
*{box-sizing:border-box}html,body{margin:0;height:100%;background:var(--bg);color:var(--text);font-family:Poppins,system-ui,-apple-system,"Segoe UI",sans-serif;overflow:hidden;cursor:none}
[dir=rtl] body{font-family:Almarai,system-ui,"Segoe UI",sans-serif}
.u{--u:min(1vw,1vh)}
#app{position:fixed;inset:0;--u:min(1vw,1vh)}
.stage{position:absolute;inset:0;opacity:0;pointer-events:none;transition:opacity .28s}
.stage.on{opacity:1;pointer-events:auto}
.num{direction:ltr;unicode-bidi:isolate;white-space:nowrap}
/* idle */
#idle{display:flex;flex-direction:column;align-items:center;justify-content:center;text-align:center;padding:calc(var(--u)*4)}
#idle .bg{position:absolute;inset:0;background-size:cover;background-position:center;transition:opacity .9s}
#idle .shade{position:absolute;inset:0;background:linear-gradient(to bottom,rgba(0,0,0,0) 45%,rgba(0,0,0,.8))}
#idle .in{position:relative;display:flex;flex-direction:column;align-items:center;gap:calc(var(--u)*1.2)}
#idle .logo{width:calc(var(--u)*26);height:calc(var(--u)*26);object-fit:contain;border-radius:calc(var(--u)*4)}
#idle h1{margin:0;font-weight:300;font-size:calc(var(--u)*6.5)}
#idle p{margin:0;font-size:calc(var(--u)*3.2);color:var(--muted)}
#idle.promo{justify-content:flex-end}
#idle.promo .logo{width:calc(var(--u)*12);height:calc(var(--u)*12)}
#idle.promo h1{font-size:calc(var(--u)*4.2);color:#fff}#idle.promo p{font-size:calc(var(--u)*2.4);color:rgba(255,255,255,.8)}
.qr{position:absolute;inset-inline-end:calc(var(--u)*3);bottom:calc(var(--u)*3);background:#fff;border-radius:calc(var(--u)*1.4);padding:calc(var(--u)*1.2);text-align:center;color:#182643;font-weight:600;font-size:calc(var(--u)*1.7)}
.qr svg{display:block;width:calc(var(--u)*15);height:calc(var(--u)*15);margin-bottom:calc(var(--u)*.8)}
/* selling */
#selling{display:flex;gap:calc(var(--u)*2.4);padding:calc(var(--u)*2.4)}
@media (max-aspect-ratio:21/20){#selling{flex-direction:column}}
.card{background:var(--panel);border:1px solid var(--line);border-radius:calc(var(--u)*1.6)}
#list{flex:62;display:flex;flex-direction:column;min-height:0;min-width:0;overflow:hidden}
#list header{display:flex;justify-content:space-between;padding:calc(var(--u)*2) calc(var(--u)*2.4) calc(var(--u)*1.4);font-size:calc(var(--u)*3);font-weight:300;border-bottom:1px solid var(--line)}
#list header small{font-size:calc(var(--u)*2.2);color:var(--muted);font-weight:400}
#rows{flex:1;overflow:auto;scrollbar-width:none}
.row{display:flex;align-items:center;gap:calc(var(--u)*1.8);padding:calc(var(--u)*1.1) calc(var(--u)*2.4);border-bottom:1px solid var(--line);transition:background .4s}
.row.hi{background:var(--soft)}
.row .pic{flex:none;width:calc(var(--u)*8);height:calc(var(--u)*8);border-radius:calc(var(--u)*1.2);background:var(--line);object-fit:cover}
.row .mid{flex:1;min-width:0}
.row .nm{font-size:calc(var(--u)*2.8);font-weight:600;line-height:1.2;overflow:hidden;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical}
.row .sub{font-size:calc(var(--u)*2.1);color:var(--muted);margin-top:2px}
.row .sub b{color:var(--brand);margin-inline-start:calc(var(--u)*1.2)}
.row .note{font-size:calc(var(--u)*2);font-style:italic;color:var(--muted)}
.row .tot{font-size:calc(var(--u)*3);font-weight:700}
#sum{flex:38;display:flex;flex-direction:column;justify-content:space-between;padding:calc(var(--u)*2.4);min-width:0}
#sum .id{display:flex;align-items:center;gap:calc(var(--u)*1.6)}
#sum .id img{width:calc(var(--u)*7);height:calc(var(--u)*7);object-fit:contain;border-radius:calc(var(--u)*1.2)}
#sum .id span{font-size:calc(var(--u)*2.8);font-weight:300}
.line{display:flex;justify-content:space-between;padding:calc(var(--u)*.6) 0;font-size:calc(var(--u)*2.5);color:var(--muted)}
.line b{color:var(--text);font-weight:600}
.total{background:var(--brand);color:var(--on);border-radius:calc(var(--u)*1.4);padding:calc(var(--u)*2) calc(var(--u)*2.4)}
.total small{display:block;font-size:calc(var(--u)*2.4);opacity:.85;font-weight:600}
.total .num{font-size:calc(var(--u)*7.5);font-weight:800;line-height:1.1}
/* paying + thanks */
#paying,#thanks{display:flex;align-items:center;justify-content:center;text-align:center;padding:calc(var(--u)*3)}
.box{max-width:calc(var(--u)*100);width:100%;padding:calc(var(--u)*4)}
.pill{display:inline-block;background:var(--brand);color:var(--on);border-radius:99px;padding:calc(var(--u)*.9) calc(var(--u)*2.4);font-size:calc(var(--u)*2.6);font-weight:700;margin-bottom:calc(var(--u)*2.4)}
.big small{display:block;font-size:calc(var(--u)*2.6);color:var(--muted)}
.big .num{font-size:calc(var(--u)*9);font-weight:800;line-height:1.15}
.two{display:flex;justify-content:space-around;gap:calc(var(--u)*3);margin-top:calc(var(--u)*2.4)}
.two small{display:block;font-size:calc(var(--u)*2.4);color:var(--muted)}
.two .num{font-size:calc(var(--u)*5);font-weight:800}.two .ch .num{color:var(--brand)}
.whish{margin-top:calc(var(--u)*2.4)}.whish img{width:calc(var(--u)*26);height:calc(var(--u)*26);object-fit:contain;background:#fff;padding:calc(var(--u));border-radius:calc(var(--u)*1.4)}
.whish p{margin:calc(var(--u)*1.2) 0 0;font-size:calc(var(--u)*2.2);color:var(--muted)}.whish .num{font-size:calc(var(--u)*3.6);font-weight:700}
#thanks .wrap{display:flex;align-items:center;gap:calc(var(--u)*8)}
.check{width:calc(var(--u)*16);height:calc(var(--u)*16);border-radius:50%;background:var(--brand);color:var(--on);display:grid;place-items:center;margin:0 auto calc(var(--u)*3);font-size:calc(var(--u)*10);animation:pop .5s}
@keyframes pop{from{transform:scale(.6)}to{transform:scale(1)}}
#thanks h1{margin:0;font-size:calc(var(--u)*8);font-weight:300}#thanks .sh{font-size:calc(var(--u)*3);color:var(--muted);margin-top:calc(var(--u))}
#thanks .chg small{display:block;font-size:calc(var(--u)*2.6);color:var(--muted);margin-top:calc(var(--u)*3)}#thanks .chg .num{font-size:calc(var(--u)*6.5);font-weight:800;color:var(--brand)}
.facts{display:flex;gap:calc(var(--u)*3);justify-content:center;margin-top:calc(var(--u)*2.4)}.facts small{display:block;font-size:calc(var(--u)*2);color:var(--muted)}.facts .num{font-size:calc(var(--u)*3);font-weight:700}
#thanks .qr{position:static}
#pName{margin-top:calc(var(--u)*2.4);font-size:calc(var(--u)*3.2);font-weight:600}
#off{position:fixed;inset:0;display:none;place-items:center;background:var(--bg);color:var(--muted);font-size:20px;z-index:9}
</style></head>
<body><div id="app">
<section class="stage" id="idle"><div class="bg"></div><div class="shade" hidden></div><div class="in"><img class="logo" alt=""><h1></h1><p></p></div><div class="qr" hidden></div></section>
<section class="stage" id="selling"><div class="card" id="list"><header><span id="hItems"></span><small id="hName"></small></header><div id="rows"></div></div>
<div class="card" id="sum"><div class="id"><img alt=""><span></span></div><div id="lines"></div><div class="total"><small id="tLabel"></small><div class="num" id="tVal"></div></div></div></section>
<section class="stage" id="paying"><div class="card box"><span class="pill" id="pPill"></span><div class="big"><small id="pDueL"></small><div class="num" id="pDue"></div></div><div class="two" id="pTwo"></div><div class="whish" id="pWhish" hidden></div><div id="pName"></div></div></section>
<section class="stage" id="thanks"><div class="wrap"><div><div class="check">&#10003;</div><h1 id="kTitle"></h1><div class="sh" id="kSub"></div><div class="chg" id="kChg" hidden><small id="kChgL"></small><div class="num" id="kChgV"></div></div><div class="facts" id="kFacts"></div></div><div class="qr" id="kQr" hidden></div></div></section>
</div><div id="off"></div>
<script nonce="{{NONCE}}">
(function(){
var S={cfg:null,snap:{stage:'idle',lines:[]},thanksOver:false,thanksTimer:null,promo:0,promoTimer:null};
var $=function(i){return document.getElementById(i)};
var T={en:{items:'Your items',subtotal:'Subtotal',discount:'Discount',tax:'Tax',service:'Service charge',total:'Total',due:'Amount due',got:'Received',change:'Change',cash:'Paying cash',card:'Paying by card',whish:'Pay with Whish',hint:'Scan the code or send to',account:'On account',mixed:'Paying in several currencies',thanks:'Thank you',sub:'See you soon',receipt:'Receipt',points:'Loyalty points',review:'Rate your visit',shop:'Order online',welcome:'Welcome',hello:'Hello',off:'Waiting for the till...'},
ar:{items:'المشتريات',subtotal:'المجموع الفرعي',discount:'الخصم',tax:'الضريبة',service:'رسوم الخدمة',total:'الإجمالي',due:'المبلغ المطلوب',got:'المبلغ المدفوع',change:'الباقي',cash:'الدفع نقداً',card:'الدفع بالبطاقة',whish:'الدفع عبر ويش',hint:'امسح الرمز أو أرسل المبلغ إلى الرقم',account:'على الحساب',mixed:'الدفع بعملات متعددة',thanks:'شكراً لزيارتكم',sub:'نراكم قريباً',receipt:'رقم الإيصال',points:'نقاط الولاء',review:'قيّم زيارتك',shop:'اطلب عبر الإنترنت',welcome:'أهلاً وسهلاً',hello:'أهلاً',off:'بانتظار الصندوق...'}};
function L(){return T[S.cfg&&S.cfg.language==='ar'?'ar':'en']}
function esc(s){return String(s==null?'':s).replace(/[&<>"']/g,function(c){return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]})}
function num(s){return '<span class="num">'+esc(s)+'</span>'}
function img(u){return u?'/img/'+u:''}
function whishImg(sn){var q=sn.whishQrBase64;if(q!=null)return q.length<=2800000&&/^[A-Za-z0-9+/]+={0,2}$/.test(q)?'data:image/png;base64,'+q:'';return img(sn.whishQr)}
function show(id){['idle','selling','paying','thanks'].forEach(function(s){$(s).classList.toggle('on',s===id)})}
function applyCfg(){var c=S.cfg;if(!c)return;var ar=c.language==='ar';document.documentElement.lang=ar?'ar':'en';document.documentElement.dir=ar?'rtl':'ltr';document.documentElement.setAttribute('data-theme',c.theme||'light');render()}
function render(){var c=S.cfg;if(!c)return;var l=L(),sn=S.snap,st=sn.stage;if(st==='thanks'&&S.thanksOver)st='idle';show(st);
if(st==='idle')renderIdle(c,l);else if(st==='selling')renderSelling(c,l,sn);else if(st==='paying')renderPaying(c,l,sn);else renderThanks(c,l,sn)}
function name(c){return c.language==='ar'&&c.nameAr?c.nameAr:c.name}
function renderIdle(c,l){var el=$('idle'),promos=(c.promos||[]),has=promos.length>0;el.classList.toggle('promo',has);
var bg=el.querySelector('.bg');bg.style.display=has?'block':'none';el.querySelector('.shade').hidden=!has;if(has)bg.style.backgroundImage='url('+img(promos[S.promo%promos.length])+')';
var lg=el.querySelector('.logo');lg.src=c.logo?img(c.logo):'/img/_app';lg.onerror=function(){lg.style.display='none'};
el.querySelector('h1').textContent=name(c)||'';var w=c.language==='ar'?c.welcomeAr:c.welcomeEn;el.querySelector('p').textContent=(w&&w.trim())||l.welcome;
var q=el.querySelector('.qr');if(c.shopQrSvg){q.hidden=false;q.innerHTML=c.shopQrSvg+esc(l.shop)}else q.hidden=true;
clearInterval(S.promoTimer);if(promos.length>1)S.promoTimer=setInterval(function(){S.promo=(S.promo+1)%promos.length;if(S.snap.stage==='idle'||S.thanksOver)render()},(c.promoSeconds||8)*1000)}
function renderSelling(c,l,sn){$('hItems').textContent=l.items;$('hName').textContent=sn.customer?l.hello+' '+sn.customer:'';
var rows=$('rows'),html='';(sn.lines||[]).forEach(function(r,i){html+='<div class="row'+(i===sn.changed?' hi':'')+'">'+(c.pictures?(r.image?'<img class="pic" alt="" src="'+img(r.image)+'">':'<span class="pic"></span>'):'')+'<div class="mid"><div class="nm">'+esc(r.name)+'</div><div class="sub">'+num(r.qty+' × '+r.unit)+(r.discount?'<b>'+num(r.discount)+'</b>':'')+'</div>'+(r.note?'<div class="note">'+esc(r.note)+'</div>':'')+'</div><div class="tot">'+num(r.total)+'</div></div>'});
rows.innerHTML=html;var hi=rows.querySelector('.hi');if(hi&&sn.changed<(sn.lines||[]).length-1)hi.scrollIntoView({block:'nearest',behavior:'smooth'});else rows.scrollTop=rows.scrollHeight;
var sum=$('sum');var im=sum.querySelector('img');im.src=c.logo?img(c.logo):'/img/_app';sum.querySelector('.id span').textContent=name(c)||'';
var ln='';[['subtotal',sn.subtotal],['discount',sn.discount],['service',sn.service],['tax',sn.tax]].forEach(function(p){if(p[1])ln+='<div class="line"><span>'+esc(l[p[0]])+'</span><b>'+num(p[1])+'</b></div>'});
$('lines').innerHTML=ln;$('tLabel').textContent=l.total;$('tVal').textContent=sn.total||''}
function renderPaying(c,l,sn){var p=sn.payment||'cash';$('pPill').textContent=({cash:l.cash,card:l.card,whish:l.whish,due:l.account,mixed:l.mixed})[p];$('pDueL').textContent=l.due;$('pDue').textContent=sn.total||'';
var two='';if(p==='cash'||p==='mixed'){if(sn.tendered)two+='<div><small>'+esc(l.got)+'</small>'+num(sn.tendered)+'</div>';if(sn.change)two+='<div class="ch"><small>'+esc(l.change)+'</small>'+num(sn.change)+'</div>'}
$('pTwo').innerHTML=two;var w=$('pWhish');if(p==='whish'){w.hidden=false;w.innerHTML=(whishImg(sn)?'<img alt="" src="'+whishImg(sn)+'">':'')+(sn.whishPhone?'<p>'+esc(l.hint)+'</p>'+num(sn.whishPhone):'')}else w.hidden=true;
$('pName').textContent=(p==='due'&&sn.customer)?sn.customer:''}
function renderThanks(c,l,sn){$('kTitle').textContent=l.thanks;$('kSub').textContent=name(c)||l.sub;var ch=$('kChg');if(sn.change){ch.hidden=false;$('kChgL').textContent=l.change;$('kChgV').textContent=sn.change}else ch.hidden=true;
var f='';if(sn.receipt)f+='<div><small>'+esc(l.receipt)+'</small>'+num(sn.receipt)+'</div>';if(sn.points)f+='<div><small>'+esc(l.points)+'</small>'+num(sn.points)+'</div>';$('kFacts').innerHTML=f;
var q=$('kQr');if(sn.reviewQrSvg){q.hidden=false;q.innerHTML=sn.reviewQrSvg+esc(l.review)}else q.hidden=true}
function onSnap(s){var was=S.snap.stage;S.snap=s;if(s.stage==='thanks'&&was!=='thanks'){S.thanksOver=false;clearTimeout(S.thanksTimer);S.thanksTimer=setTimeout(function(){S.thanksOver=true;render()},((S.cfg&&S.cfg.thanksSeconds)||8)*1000)}if(s.stage!=='thanks'){clearTimeout(S.thanksTimer);S.thanksOver=false}render()}
function connect(){var es=new EventSource('/events');$('off').style.display='none';
es.addEventListener('config',function(e){S.cfg=JSON.parse(e.data);applyCfg()});es.addEventListener('snapshot',function(e){onSnap(JSON.parse(e.data))});
es.onerror=function(){$('off').textContent=L().off;$('off').style.display='grid'};es.onopen=function(){$('off').style.display='none'}}
document.addEventListener('click',function(){var d=document.documentElement;if(d.requestFullscreen&&!document.fullscreenElement)d.requestFullscreen().catch(function(){})});
try{if(navigator.wakeLock)navigator.wakeLock.request('screen').catch(function(){})}catch(e){}
document.addEventListener('error',function(e){var t=e.target;if(t&&t.tagName==='IMG')t.style.visibility='hidden'},true);
connect();
})();
</script></body></html>''';
