'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {createRestaurantsLifecycleApproval:create}=require('../restaurants-lifecycle-approval.cjs');
function fixture(){
 const config={product:'restaurants',projectId:'qa-restaurants',namespace:'restaurants-v1',audience:'qa:restaurants'};
 const active={projectId:config.projectId,namespace:config.namespace,state:'active',revokedAt:null};
 const command={...active,operationId:'op',action:'issue',organizationId:'o',branchId:'b',registerId:'r',planId:'test',expectedRevision:0,validFrom:500,expiresAt:2000};
 let rows=new Map([
 ['restaurantsLifecycleProposals/p',{...active,proposalId:'p',command}],
 ['restaurantsLifecycleOperators/u',{...active,productUid:'u',centralUid:'cu',allowedRegisterIds:['r'],allowedActions:['issue','renew','revoke']}],
 ['restaurantsOrganizations/o',{...active,organizationId:'o'}],
 ['restaurantsBranches/b',{...active,organizationId:'o',branchId:'b'}],
 ['restaurantsRegisters/r',{...active,organizationId:'o',branchId:'b',registerId:'r'}]]);
 let tail=Promise.resolve(),failCommit=false;
 const store={projectId:config.projectId,namespace:config.namespace,atomic(fn){const run=tail.then(async()=>{const copy=structuredClone(rows);const result=await fn({get:async p=>structuredClone(copy.get(p)),create:async(p,v)=>{assert.ok(!copy.has(p));copy.set(p,structuredClone(v));}});if(failCommit)throw Error('fail');rows=copy;return result;});tail=run.catch(()=>{});return run;}};
 const lease={projectId:config.projectId,audience:config.audience,kind:'restaurants-session',admissionState:'central-managed',productUid:'u',centralUid:'cu',sessionId:'s',admissionRevision:1,expiresAt:9000};
 const options={enabled:true,config,store,policy:{planIds:['test'],maxWindowMs:3000},admission:async()=>({...lease}),now:()=>1000};
 const api=create(options),request={operationId:'op',proposalId:'p'};
 return{api,options,request,lease,rows:()=>rows,failCommit:()=>failCommit=true,resolve:()=>store.atomic(tx=>api.approve(tx,'op'))};
}
test('create only approval and audit, exact retry, resolver returns frozen backend command',async()=>{const f=fixture();const before=structuredClone(f.rows());const a=await f.api.create(f.request);assert.ok(a);assert.deepEqual(await f.api.create(f.request),a);assert.equal(f.rows().size,7);for(const [k,v]of before)assert.deepEqual(f.rows().get(k),v);assert.equal((await f.resolve()).registerId,'r');});
test('default disabled, injected request scope and local owner without operator grant denied',async()=>{const f=fixture();assert.equal(await create({...f.options,enabled:false}).create(f.request),null);assert.equal(await f.api.create({...f.request,role:'owner'}),null);f.rows().delete('restaurantsLifecycleOperators/u');assert.equal(await f.api.create(f.request),null);assert.equal(f.rows().size,4);});
test('concurrent same operation creates one approval and audit',async()=>{const f=fixture();const [a,b]=await Promise.all([f.api.create(f.request),f.api.create(f.request)]);assert.ok(a);assert.deepEqual(a,b);assert.equal(f.rows().size,7);});
test('revoked operator, proposal, approval and foreign hierarchy prevent resolution',async()=>{for(const path of ['restaurantsLifecycleOperators/u','restaurantsLifecycleProposals/p','restaurantsLifecycleApprovals/op','restaurantsRegisters/r']){const f=fixture();await f.api.create(f.request);f.rows().get(path).revokedAt=1000;assert.equal(await f.resolve(),null,path);}});
test('changed authoritative proposal cannot replace immutable approval',async()=>{const f=fixture();await f.api.create(f.request);f.rows().get('restaurantsLifecycleProposals/p').command.expiresAt=2500;assert.equal(await f.api.create(f.request),null);assert.equal(await f.resolve(),null);assert.equal(f.rows().get('restaurantsLifecycleApprovals/op').command.expiresAt,2000);});
test('identity change and admission expiry during awaits block writes and resolver',async()=>{for(const mode of ['identity','expiry']){const f=fixture();let calls=0;const api=create({...f.options,admission:async()=>({...f.lease,...(++calls%2===0?(mode==='identity'?{productUid:'other'}:{expiresAt:1000}):{})})});assert.equal(await api.create(f.request),null);assert.equal(f.rows().size,5);await f.api.create(f.request);assert.equal(await f.options.store.atomic(tx=>api.approve(tx,'op')),null);}});
test('explicit policy windows and plans reject unauthorized duration without defaults',async()=>{for(const change of [{expiresAt:9000},{planId:'premium'},{price:1}]){const f=fixture();Object.assign(f.rows().get('restaurantsLifecycleProposals/p').command,change);assert.equal(await f.api.create(f.request),null);assert.equal(f.rows().size,5);}});
test('atomic commit failure leaves neither approval nor audit',async()=>{const f=fixture();f.failCommit();assert.equal(await f.api.create(f.request),null);assert.equal(f.rows().size,5);});
test('known operation ID does not authorize another admitted principal',async()=>{const f=fixture();await f.api.create(f.request);f.lease.productUid='other';assert.equal(await f.resolve(),null);assert.equal(await f.api.create(f.request),null);});
test('reordered Firestore maps preserve exact retry and resolution',async()=>{
 const f=fixture();const a=await f.api.create(f.request);
 function reorder(x){return x&&typeof x==='object'&&!Array.isArray(x)?Object.fromEntries(Object.entries(x).reverse().map(([k,v])=>[k,reorder(v)])):x;}
 for(const [k,v] of f.rows())f.rows().set(k,reorder(v));
 assert.deepEqual(await f.api.create(f.request),a);assert.equal((await f.resolve()).operationId,'op');
});
test('missing or mismatched immutable audit prevents retry and lifecycle authorization',async()=>{
 for(const mode of ['missing','operation','proposal','principal','hash','time']){
  const f=fixture();await f.api.create(f.request);const audit=f.rows().get('restaurantsLifecycleApprovalAudits/op');
  if(mode==='missing')f.rows().delete('restaurantsLifecycleApprovalAudits/op');
  if(mode==='operation')audit.operationId='other';if(mode==='proposal')audit.proposalId='other';
  if(mode==='principal')audit.principal.productUid='other';if(mode==='hash')audit.commandHash='bad';if(mode==='time')audit.createdAt=NaN;
  assert.equal(await f.resolve(),null,mode);assert.equal(await f.api.create(f.request),null,mode);
 }
});
