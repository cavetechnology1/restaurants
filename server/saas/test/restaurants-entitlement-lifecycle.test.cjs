'use strict';
const test=require('node:test'), assert=require('node:assert/strict');
const {generateKeyPairSync,createHash,sign}=require('node:crypto');
const {createRestaurantsEntitlementLifecycle:create}=require('../restaurants-entitlement-lifecycle.cjs');
const {createRestaurantsPlanContract,FREE}=require('../restaurants-plan-contract.cjs');
const key=generateKeyPairSync('rsa',{modulusLength:2048});
const fp=createHash('sha256').update(key.publicKey.export({type:'spki',format:'der'})).digest('hex');
function fixture(){
 const config={product:'restaurants',namespace:'restaurants-v1',projectId:'qa-restaurants',audience:'qa:restaurants',keyId:'restaurants:qa',publicKey:key.publicKey.export({type:'spki',format:'pem'}),publicKeyFingerprint:fp,otherProductKeyFingerprints:['0'.repeat(64)]};
 const active={projectId:config.projectId,namespace:config.namespace,state:'active',revokedAt:null};
 let rows=new Map([
 ['restaurantsOrganizations/o',{...active,organizationId:'o'}],
 ['restaurantsBranches/b',{...active,organizationId:'o',branchId:'b'}],
 ['restaurantsRegisters/r',{...active,organizationId:'o',branchId:'b',registerId:'r',installationId:'i'}],
 ['restaurantsInstallations/i',{...active,organizationId:'o',branchId:'b',registerId:'r',installationId:'i'}],
 ['restaurantsMemberships/o/users/u',{...active,organizationId:'o',productUid:'u',allowedRegisterIds:['r']}]
 ]), tail=Promise.resolve(),clock=1000, authorized=true, failCommit=false;
 const store={projectId:config.projectId,namespace:config.namespace,readSnapshot:async fn=>{const snapshot=structuredClone(rows);return fn({get:async p=>structuredClone(snapshot.get(p))});},atomic(fn){
  const run=tail.then(async()=>{const copy=structuredClone(rows);const out=await fn({get:async p=>structuredClone(copy.get(p)),set:async(p,v)=>copy.set(p,structuredClone(v))}); if(failCommit)throw Error('commit failed');rows=copy;return out;});tail=run.catch(()=>{});return run;
 }};
 const approvals=new Map();
 const command=(op,action='issue',expectedRevision=0,expiresAt=2000)=>{const a={...active,operationId:op,action,expectedRevision,organizationId:'o',branchId:'b',registerId:'r',planId:'test',validFrom:500,expiresAt};approvals.set(op,a);return a;};
 const catalog=new Map([['test',{enabled:true,features:['TEST_ONLY']}]]);
 const options={enabled:true,config,store,catalog,now:()=>clock,approve:async(_tx,id)=>authorized?structuredClone(approvals.get(id)):null,signBytes:bytes=>sign('RSA-SHA256',bytes,key.privateKey)};
 const issue=create(options);
 const gate=createRestaurantsPlanContract({...options,sessionLease:async()=>({projectId:config.projectId,audience:config.audience,kind:'restaurants-session',admissionState:'central-managed',productUid:'u',centralUid:'cu',sessionId:'s',admissionRevision:1,expiresAt:9000})});
 return {issue,gate,options,command,approvals,rows:()=>rows,setTime:n=>clock=n,revokeActor:()=>authorized=false,failCommit:()=>failCommit=true};
}
test('disabled and untrusted request scope never writes',async()=>{const f=fixture();f.command('a');assert.deepEqual(await create({...f.options,enabled:false})({operationId:'a'}),FREE);assert.deepEqual(await f.issue({operationId:'a',role:'owner'}),FREE);assert.equal(f.rows().size,5);});
test('issue round trips reader; exact retry does not extend or revise',async()=>{const f=fixture();f.command('a');const a=await f.issue({operationId:'a'});assert.equal(a.revision,1);f.setTime(1100);assert.deepEqual(await f.issue({operationId:'a'}),a);assert.equal((await f.gate({bearer:'fake',installationId:'i',signedEntitlement:a.signedEntitlement})).onlinePlan,true);assert.equal(f.rows().size,7);});
test('renew stable ID, reject superseded retries and revoke current grant',async()=>{const f=fixture();f.command('a');const a=await f.issue({operationId:'a'});f.command('b','renew',1,3000);const b=await f.issue({operationId:'b'});assert.equal(b.entitlementId,a.entitlementId);assert.equal(b.revision,2);assert.deepEqual(await f.issue({operationId:'a'}),FREE);assert.deepEqual(await f.gate({bearer:'fake',installationId:'i',signedEntitlement:a.signedEntitlement}),FREE);f.command('c','revoke',2);const c=await f.issue({operationId:'c'});assert.equal(c.revision,3);assert.equal(c.signedEntitlement,null);assert.deepEqual(await f.issue({operationId:'b'}),FREE);assert.deepEqual(await f.gate({bearer:'fake',installationId:'i',signedEntitlement:b.signedEntitlement}),FREE);f.command('d','renew',3,4000);assert.deepEqual(await f.issue({operationId:'d'}),FREE);});
test('same-key races return identical result; competing renew/revoke only one commits',async()=>{const f=fixture();f.command('a');const [a,b]=await Promise.all([f.issue({operationId:'a'}),f.issue({operationId:'a'})]);assert.deepEqual(a,b);f.command('b','renew',1,3000);f.command('c','revoke',1);const out=await Promise.all([f.issue({operationId:'b'}),f.issue({operationId:'c'})]);assert.equal(out.filter(x=>x.revision===2).length,1);assert.equal(out.filter(x=>x===FREE).length,1);});
test('operation collision and revoked caller never return previous token',async()=>{const f=fixture();const a=f.command('a');await f.issue({operationId:'a'});a.expiresAt=4000;assert.deepEqual(await f.issue({operationId:'a'}),FREE);a.expiresAt=2000;f.revokeActor();assert.deepEqual(await f.issue({operationId:'a'}),FREE);});
test('invalid signer and commit failures roll back all writes',async()=>{for(const mode of ['sign','commit']){const f=fixture();f.command('a');const before=structuredClone(f.rows());if(mode==='commit')f.failCommit();const issuer=mode==='sign'?create({...f.options,signBytes:()=>Buffer.from('wrong')}):f.issue;assert.deepEqual(await issuer({operationId:'a'}),FREE);assert.deepEqual(f.rows(),before);}});
test('inactive register, raw price approval, and invalid catalog fail closed',async()=>{for(const mode of ['register','price','catalog']){const f=fixture();const a=f.command('a');if(mode==='register')f.rows().get('restaurantsRegisters/r').state='revoked';if(mode==='price')a.price=1;const issue=mode==='catalog'?create({...f.options,catalog:new Map([['test',{enabled:true,features:[],price:1}]])}):f.issue;assert.deepEqual(await issue({operationId:'a'}),FREE);assert.equal(f.rows().size,5);}});
test('expired exact retry does not return grant',async()=>{const f=fixture();f.command('a');await f.issue({operationId:'a'});f.setTime(2000);assert.deepEqual(await f.issue({operationId:'a'}),FREE);});
test('trusted transaction approval binds authenticated operator, not operation possession',async()=>{
 const f=fixture(), command=f.command('a');
 f.rows().set('restaurantsLifecycleApprovals/a',{...command});
 f.rows().set('restaurantsLifecycleOperators/operator',{active:true,allowedRegisterIds:['r']});
 const bound=operator=>create({...f.options,approve:async(tx,operationId)=>{
  const actor=await tx.get(`restaurantsLifecycleOperators/${operator}`);
  const approval=await tx.get(`restaurantsLifecycleApprovals/${operationId}`);
  if(actor?.active!==true || !actor.allowedRegisterIds.includes(approval?.registerId)) return null;
  return approval;
 }});
 assert.deepEqual(await bound('intruder')({operationId:'a'}),FREE);
 const issued=await bound('operator')({operationId:'a'});assert.equal(issued.revision,1);
 f.rows().get('restaurantsLifecycleOperators/operator').active=false;
 assert.deepEqual(await bound('operator')({operationId:'a'}),FREE);
});
test('scope retirement blocks retry and renewal without restoring membership',async()=>{
 const f=fixture();f.command('a');await f.issue({operationId:'a'});
 f.rows().get('restaurantsRegisters/r').revokedAt=1001;
 assert.deepEqual(await f.issue({operationId:'a'}),FREE);
 f.command('b','renew',1,3000);assert.deepEqual(await f.issue({operationId:'b'}),FREE);
 assert.equal([...f.rows().keys()].filter(x=>x.startsWith('restaurantsEntitlementOperations/')).length,1);
});
test('replay rejects modified receipt, same-revision row, invalid clock and inherited selector',async()=>{
 for(const mode of ['namespace','signature','plan','audience','expiry','nan','before','inherited']){
  const f=fixture();f.command('a');const original=await f.issue({operationId:'a'});
  const receipt=f.rows().get('restaurantsEntitlementOperations/a');
  const row=f.rows().get(`restaurantsEntitlements/${original.entitlementId}`);
  if(mode==='namespace')receipt.namespace='pos';
  if(mode==='signature')receipt.result.signedEntitlement+='bad';
  if(mode==='plan')row.planId='other';
  if(mode==='audience')row.audience='pos';
  if(mode==='expiry')row.expiresAt++;
  if(mode==='nan')f.setTime(NaN);
  if(mode==='before')f.setTime(499);
  const request=mode==='inherited'?Object.assign(Object.create({operationId:'a'}),{junk:1}):{operationId:'a'};
  assert.deepEqual(await f.issue(request),FREE,mode);
 }
});
