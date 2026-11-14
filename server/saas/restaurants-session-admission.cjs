'use strict';
// Canonical field provenance: Accounts 912a1ff adapters/web/http-gateway.ts,
// server/product-admission.ts and adapters/web/product-services.ts.
// No SDK initialization, exchange, minting, profile writes or HTTP protocol.
// verifyCentralCurrent is an UNIMPLEMENTED trusted server port, not caller input:
// it must independently check current canonical Accounts identity/session and
// retirement for the supplied verified tuple, returning frozen {current:true,checkedAt,expiresAt}. Product
// mirrors alone cannot establish central freshness. A separate source-only adapter
// accepts the original bearer for new-purpose Accounts proof; no live wiring ships.
const id=x=>typeof x==='string'&&/^[A-Za-z0-9:_-]{1,128}$/.test(x);
const sid=x=>typeof x==='string'&&/^[A-Za-z0-9_-]{43}$/.test(x);
const ms=x=>Number.isSafeInteger(x)&&x>=0;
function createRestaurantsSessionAdmission({enabled=false,config,auth,store,
  verifyCentralCurrent,now=Date.now}={}) {
  let c,verify,user,read,central;
  try {
    c=Object.freeze({...config});
    if(enabled!==true||c.product!=='restaurants'||c.namespace!=='restaurants-v1'||
      !id(c.projectId)||['cave-pos','cave-shops'].includes(c.projectId)||
      typeof c.audience!=='string'||!c.audience||c.audience.length>256||
      !Number.isSafeInteger(c.timeoutMs)||c.timeoutMs<1||c.timeoutMs>60000||
      auth?.projectId!==c.projectId||store?.projectId!==c.projectId||
      store?.namespace!=='restaurants-v1'||typeof auth.verifyIdToken!=='function'||
      typeof auth.getUser!=='function'||typeof store.readSnapshot!=='function'||
      typeof verifyCentralCurrent!=='function'||typeof now!=='function') throw Error();
    verify=auth.verifyIdToken.bind(auth);user=auth.getUser.bind(auth);
    read=store.readSnapshot.bind(store);central=verifyCentralCurrent;
  } catch {return async()=>null;}
  return async bearer=>{
    if(typeof bearer!=='string'||!bearer||bearer.length>16384)return null;
    let expired=false,timer;
    const bound=()=>!expired&&auth.projectId===c.projectId&&store.projectId===c.projectId&&store.namespace===c.namespace;
    const work=async()=>{
      try {
        if(!bound())return null;
        const raw=await verify(bearer,true);
        if(!bound()||!raw||raw.aud!==c.projectId||raw.iss!==`https://securetoken.google.com/${c.projectId}`||
          raw.firebase?.sign_in_provider!=='custom'||!id(raw.uid)||!sid(raw.cave_sid)||
          !Number.isSafeInteger(raw.cave_epoch)||raw.cave_epoch<1||
          !Number.isSafeInteger(raw.exp)||!ms(raw.exp*1000))return null;
        const token=Object.freeze({uid:raw.uid,sessionId:raw.cave_sid,epoch:raw.cave_epoch,expiresAt:raw.exp*1000});
        const u=await user(token.uid);
        if(!bound()||u?.uid!==token.uid||u.disabled!==false)return null;
        async function mirror(){
          if(!bound())return null;
          return read(async tx=>{
            if(typeof tx?.get!=='function')return null;
            const policy=await tx.get('caveAuthPolicy/rollout');
            const a=await tx.get(`accountAdmission/${token.uid}`);
            const s=await tx.get(`caveSessions/${token.sessionId}`);
            const at=now();
            if(!bound()||!ms(at)||at>=token.expiresAt||policy?.mode!=='required'||
              !a||a.state!=='central-managed'||!id(a.centralUid)||a.epoch!==token.epoch||
              Object.hasOwn(a,'deletionAccessOperationId')||!s||s.productUid!==token.uid||
              s.centralUid!==a.centralUid||s.epoch!==token.epoch||s.revokedAt!==null||
              !sid(s.centralSessionId)||!ms(s.expiresAt)||s.expiresAt<=at)return null;
            return Object.freeze({projectId:c.projectId,audience:c.audience,productUid:token.uid,
              centralUid:a.centralUid,sessionId:token.sessionId,centralSessionId:s.centralSessionId,
              admissionRevision:token.epoch,expiresAt:Math.min(token.expiresAt,s.expiresAt)});
          });
        }
        const first=await mirror();
        if(!bound()||!first)return null;
        const evidence=structuredClone(await central(first,bearer));
        const observed=now();
        if(!bound()||!evidence||evidence.current!==true||
          Object.keys(evidence).sort().join(',')!=='checkedAt,current,expiresAt'||
          !ms(evidence.checkedAt)||!ms(evidence.expiresAt)||!ms(observed)||
          evidence.checkedAt>observed||evidence.expiresAt<=observed||
          evidence.expiresAt<=evidence.checkedAt||evidence.expiresAt-evidence.checkedAt>10000)return null;
        const centralExpiresAt=evidence.expiresAt;
        const current=await mirror();
        if(!current||!bound()||!['projectId','audience','productUid','centralUid','sessionId','centralSessionId','admissionRevision'].every(k=>current[k]===first[k]))return null;
        // Auth disable/revocation may change while central/store awaits. Verify
        // again with revocation checking, then final coherent mirror check.
        const again=await verify(bearer,true);
        if(!bound()||!again||again.uid!==token.uid||again.cave_sid!==token.sessionId||again.cave_epoch!==token.epoch||
          again.aud!==c.projectId||again.iss!==`https://securetoken.google.com/${c.projectId}`||
          again.firebase?.sign_in_provider!=='custom'||again.exp!==token.expiresAt/1000)return null;
        const final=await mirror();const at=now();
        if(!bound()||!final||!ms(at)||at<observed||at>=centralExpiresAt||at>=first.expiresAt||at>=current.expiresAt||at>=final.expiresAt||
          !['centralUid','centralSessionId','admissionRevision'].every(k=>final[k]===first[k]))return null;
        return Object.freeze({projectId:c.projectId,audience:c.audience,kind:'restaurants-session',
          admissionState:'central-managed',productUid:token.uid,centralUid:final.centralUid,
          sessionId:token.sessionId,admissionRevision:token.epoch,
          expiresAt:Math.min(centralExpiresAt,first.expiresAt,current.expiresAt,final.expiresAt)});
      }catch{return null;}
    };
    // Bounded response, not cancellation of an injected SDK/backchannel. All
    // ports MUST be read-only; late results are ignored and cannot grant a lease.
    try{return await Promise.race([work(),new Promise(resolve=>{timer=setTimeout(()=>{expired=true;resolve(null);},c.timeoutMs);})]);}
    finally{expired=true;clearTimeout(timer);}
  };
}
module.exports={createRestaurantsSessionAdmission};
