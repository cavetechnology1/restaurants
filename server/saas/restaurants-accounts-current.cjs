'use strict';
// Accounts b26e8db product-session-current-v1 source contract adapter.
// No HTTP route, fetch, credential lookup or SDK initialization. The injected
// transport must authenticate the service against its fixed audience and send
// only to the reviewed Accounts endpoint. Metadata alone cannot prove that.
const PURPOSE='product-session-current-v1';
const id=x=>typeof x==='string'&&/^[A-Za-z0-9:_-]{1,128}$/.test(x);
const sid=x=>typeof x==='string'&&/^[A-Za-z0-9_-]{43}$/.test(x);
const ms=x=>Number.isSafeInteger(x)&&x>=0;
const fields=['projectId','productUid','centralUid','sessionId','centralSessionId','epoch'];
function createRestaurantsAccountsCurrent({enabled=false,config,transport,now=Date.now}={}){
 let c,send;
 try{
  c=Object.freeze({...config});
  if(enabled!==true||c.product!=='restaurants'||c.namespace!=='restaurants-v1'||!id(c.projectId)||['cave-pos','cave-shops'].includes(c.projectId)||
   typeof c.audience!=='string'||!c.audience||c.audience.length>256||
   typeof c.clientId!=='string'||! /^[A-Za-z0-9_-]{1,80}$/.test(c.clientId)||
   typeof c.accountsAudience!=='string'||!c.accountsAudience||c.accountsAudience.length>256||
   !Number.isSafeInteger(c.timeoutMs)||c.timeoutMs<1||c.timeoutMs>2000||
   !Number.isSafeInteger(c.maxResponseAgeMs)||c.maxResponseAgeMs<1||c.maxResponseAgeMs>10000||
   transport?.audience!==c.accountsAudience||typeof transport.request!=='function'||typeof now!=='function')throw Error();
  send=transport.request.bind(transport);
 }catch{return async()=>false;}
 return async(tuple,bearer)=>{
  let timer,expired=false;
  try{
   if(!tuple||tuple.projectId!==c.projectId||tuple.audience!==c.audience||
    !id(tuple.productUid)||!id(tuple.centralUid)||!sid(tuple.sessionId)||!sid(tuple.centralSessionId)||
    !Number.isSafeInteger(tuple.admissionRevision)||tuple.admissionRevision<1||
    typeof bearer!=='string'||!bearer||bearer.length>16384||transport.audience!==c.accountsAudience)return false;
   const expected=Object.freeze({projectId:c.projectId,productUid:tuple.productUid,centralUid:tuple.centralUid,
    sessionId:tuple.sessionId,centralSessionId:tuple.centralSessionId,epoch:tuple.admissionRevision});
   const body=Object.freeze({clientId:c.clientId,purpose:PURPOSE,sourceIdToken:bearer,expected});
   const started=now();if(!ms(started))return false;
   const work=async()=>{
    const response=structuredClone(await send(body));
    const at=now();
    if(expired||transport.audience!==c.accountsAudience||!ms(at)||at<started||!response||
     Object.getPrototypeOf(response)!==Object.prototype||
     Object.keys(response).sort().join(',')!==['version','current','checkedAt','expiresAt',...fields].sort().join(',')||
     response.version!==1||response.current!==true||!fields.every(k=>response[k]===expected[k])||
     !ms(response.checkedAt)||!ms(response.expiresAt)||response.checkedAt>at||
     at-response.checkedAt>c.maxResponseAgeMs||response.expiresAt<=at||
     response.expiresAt-response.checkedAt>c.maxResponseAgeMs||response.expiresAt<=response.checkedAt)return false;
    return Object.freeze({current:true,checkedAt:response.checkedAt,expiresAt:response.expiresAt});
   };
   return await Promise.race([work(),new Promise(resolve=>{timer=setTimeout(()=>{expired=true;resolve(false);},c.timeoutMs);})]);
  }catch{return false;}
  finally{expired=true;clearTimeout(timer);}
 };
}
module.exports={createRestaurantsAccountsCurrent};
