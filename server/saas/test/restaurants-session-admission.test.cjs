'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {createRestaurantsSessionAdmission:create}=require('../restaurants-session-admission.cjs');
function fixture(){
 const config={product:'restaurants',namespace:'restaurants-v1',projectId:'qa-restaurants',audience:'qa:restaurants',timeoutMs:100};
 const token={uid:'u',aud:config.projectId,iss:`https://securetoken.google.com/${config.projectId}`,firebase:{sign_in_provider:'custom'},cave_sid:'s'.repeat(43),cave_epoch:2,exp:10};
 const rows=new Map([['caveAuthPolicy/rollout',{mode:'required'}],['accountAdmission/u',{state:'central-managed',centralUid:'cu',epoch:2}],['caveSessions/'+token.cave_sid,{productUid:'u',centralUid:'cu',centralSessionId:'c'.repeat(43),epoch:2,revokedAt:null,expiresAt:9000}]]);
 let clock=1000, calls=0,centralCalls=0; const user={uid:'u',disabled:false};
 const auth={projectId:config.projectId,verifyIdToken:async(b,revoked)=>{assert.equal(b,'fake');assert.equal(revoked,true);calls++;return structuredClone(token);},getUser:async()=>structuredClone(user)};
 const store={projectId:config.projectId,namespace:config.namespace,readSnapshot:async f=>{const copy=structuredClone(rows);return f({get:async p=>structuredClone(copy.get(p))});}};
 const options={enabled:true,config,auth,store,now:()=>clock,verifyCentralCurrent:async tuple=>{centralCalls++;assert.equal(tuple.centralUid,'cu');assert.ok(Object.isFrozen(tuple));return true;}};
 return {options,token,rows,user,setTime:x=>clock=x,calls:()=>calls,centralCalls:()=>centralCalls};
}
test('disabled or missing central port never verifies mirror-only lease',async()=>{const f=fixture();assert.equal(await create({...f.options,enabled:false})('fake'),null);assert.equal(await create({...f.options,verifyCentralCurrent:undefined})('fake'),null);assert.equal(f.calls(),0);});
test('canonical required admission produces exact immutable lease with revoked verification',async()=>{const f=fixture();const result=await create(f.options)('fake');assert.deepEqual(result,{projectId:'qa-restaurants',audience:'qa:restaurants',kind:'restaurants-session',admissionState:'central-managed',productUid:'u',centralUid:'cu',sessionId:'s'.repeat(43),admissionRevision:2,expiresAt:9000});assert.ok(Object.isFrozen(result));assert.equal(f.calls(),2);assert.equal(f.centralCalls(),1);});
test('wrong token project issuer provider epoch or expiry denies',async()=>{for(const field of ['aud','iss','provider','epoch','exp']){const f=fixture();if(field==='provider')f.token.firebase.sign_in_provider='password';else if(field==='epoch')f.token.cave_epoch=0;else f.token[field]=field==='exp'?NaN:'other';assert.equal(await create(f.options)('fake'),null);}});
test('inactive auth and mirror legacy/revocation/deletion deny',async()=>{for(const mode of ['disabled','rollout','admission','epoch','latch','session','central']){const f=fixture();const a=f.rows.get('accountAdmission/u'),s=f.rows.get('caveSessions/'+f.token.cave_sid);if(mode==='disabled')f.user.disabled=true;if(mode==='rollout')f.rows.get('caveAuthPolicy/rollout').mode='pilot';if(mode==='admission')a.state='revoking';if(mode==='epoch')s.epoch=1;if(mode==='latch')a.deletionAccessOperationId='x';if(mode==='session')s.revokedAt=100;if(mode==='central')s.centralUid='other';assert.equal(await create(f.options)('fake'),null);}});
test('central exact true required; retirement and remapping during await rejected',async()=>{for(const mode of ['false','truthy','revoke','epoch','central','expiry','clock']){const f=fixture();f.options.verifyCentralCurrent=async()=>{const a=f.rows.get('accountAdmission/u');if(mode==='false')return false;if(mode==='truthy')return {allowed:true};if(mode==='revoke')a.state='revoking';if(mode==='epoch')a.epoch++;if(mode==='central')a.centralUid='other';if(mode==='expiry')f.setTime(10000);if(mode==='clock')f.setTime(NaN);return true;};assert.equal(await create(f.options)('fake'),null);}});
test('second token verification and final mirror catch late changes',async()=>{for(const mode of ['token','store']){const f=fixture();let n=0;f.options.auth.verifyIdToken=async()=>{n++;if(n===2){if(mode==='token')throw Error('revoked');f.rows.get('accountAdmission/u').deletionAccessOperationId='late';}return structuredClone(f.token);};assert.equal(await create(f.options)('fake'),null);}});
test('explicit timeout bounds hanging port and late allow is ignored',async()=>{const f=fixture();f.options.config.timeoutMs=10;let release;f.options.verifyCentralCurrent=()=>new Promise(r=>release=r);const result=await create(f.options)('fake');assert.equal(result,null);release(true);await new Promise(r=>setTimeout(r,15));assert.equal(f.calls(),1);});
test('bad timeout and dependency project binding deny',async()=>{for(const value of [undefined,0,-1,NaN,1.5,60001]){const f=fixture();f.options.config.timeoutMs=value;assert.equal(await create(f.options)('fake'),null);assert.equal(f.calls(),0);}const f=fixture();f.options.auth.projectId='cave-pos';assert.equal(await create(f.options)('fake'),null);});
test('same mutable verifier object cannot change captured expiry or late disabled status',async()=>{
 for(const mode of ['mutated-expiry','disabled']){
  const f=fixture();let calls=0;
  f.options.auth.verifyIdToken=async()=>{calls++;if(calls===2){if(mode==='disabled')throw Error('auth/user-disabled');f.token.exp=20;}return f.token;};
  assert.equal(await create(f.options)('fake'),null);
 }
});
test('deletion latch presence is terminal even null',async()=>{const f=fixture();f.rows.get('accountAdmission/u').deletionAccessOperationId=null;assert.equal(await create(f.options)('fake'),null);});
