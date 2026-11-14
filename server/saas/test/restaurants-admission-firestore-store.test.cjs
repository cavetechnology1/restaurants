'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {createRestaurantsAdmissionStore}=require('../restaurants-admission-firestore-store.cjs');
const config={product:'restaurants',namespace:'restaurants-v1',projectId:'demo-restaurants-saas'};
const sid='s'.repeat(43);
function fixture(){
 const rows=new Map([['caveAuthPolicy/rollout',{mode:'required'}],['accountAdmission/u',{state:'central-managed',centralUid:'c',epoch:1}],
 [`caveSessions/${sid}`,{centralSessionId:'c'.repeat(43),productUid:'u',centralUid:'c',epoch:1,expiresAt:2000,revokedAt:null,cleanupAt:new Date(),privateUnused:'not exposed'}]]);
 let calls=0;
 const db={projectId:config.projectId,retries:0,doc:path=>({path}),async runTransaction(fn){calls++;for(let i=0;;i++){
 const snapshot=new Map(rows);const result=await fn({async get(ref){const d=snapshot.get(ref.path);return {exists:d!==undefined,data:()=>d};}});if(i>=db.retries)return result;
 }}};
 return {rows,db,calls:()=>calls,store:createRestaurantsAdmissionStore({enabled:true,config,firestore:db})};
}
test('default off and fixed project without SDK work',()=>{
 const f=fixture();assert.equal(f.calls(),0);
 assert.throws(()=>createRestaurantsAdmissionStore({config,firestore:f.db}));
 assert.throws(()=>createRestaurantsAdmissionStore({enabled:true,config:{...config,projectId:'other'},firestore:f.db}));assert.equal(f.calls(),0);
});
test('only three canonical read shapes and no mutation/SDK leakage',async()=>{
 const f=fixture();let timestampCalls=0;
 const timestamp={toMillis(){timestampCalls++;throw Error('must not invoke');},toJSON(){timestampCalls++;throw Error('must not serialize');}};
 f.rows.get(`caveSessions/${sid}`).cleanupAt=timestamp;assert.equal(f.store.projectionVersion,1);
 await f.store.readSnapshot(async tx=>{
 assert.deepEqual(Object.keys(tx),['get']);assert.equal((await tx.get('caveAuthPolicy/rollout')).mode,'required');
 const s=await tx.get(`caveSessions/${sid}`);assert.equal(s.expiresAt,2000);assert.equal(Object.hasOwn(s,'cleanupAt'),false);assert.equal(Object.hasOwn(s,'privateUnused'),false);assert.throws(()=>{s.epoch=7;});assert.equal(timestampCalls,0);
 });
 for(const path of ['caveAuthPolicy/other','accountAdmission/u/x','accountAdmission/..',`caveSessions/${'s'.repeat(42)}`,'restaurantsEntitlements/e','restaurantsLifecycleApprovals/op','users/u'])await assert.rejects(f.store.readSnapshot(tx=>tx.get(path)),/path denied/);
});
test('deletion marker presence is never lost; missing fields remain absent',async()=>{
 const f=fixture();f.rows.set('accountAdmission/u',{state:'central-managed',deletionAccessOperationId:undefined});
 const r=await f.store.readSnapshot(tx=>tx.get('accountAdmission/u'));
 assert.equal(Object.hasOwn(r,'deletionAccessOperationId'),true);assert.equal(Object.hasOwn(r,'epoch'),false);
 assert.equal(await f.store.readSnapshot(tx=>tx.get('accountAdmission/missing')),undefined);
});
test('malformed used field rejected but unused SDK Timestamp ignored',async()=>{
 const f=fixture();f.rows.set('accountAdmission/u',{state:'central-managed',epoch:new Date()});
 await assert.rejects(f.store.readSnapshot(tx=>tx.get('accountAdmission/u')),/noncanonical/);
 f.rows.set('accountAdmission/u',{get epoch(){throw Error('getter invoked');}});
 await assert.rejects(f.store.readSnapshot(tx=>tx.get('accountAdmission/u')),/accessor/);
});
test('coherent reads, retry retirement and late/project-swapped reads fail closed',async()=>{
 const f=fixture();f.db.retries=1;const handles=[];
 await f.store.readSnapshot(async tx=>{if(handles.length)await assert.rejects(handles[0].get('accountAdmission/u'),/retired/);handles.push(tx);
 const before=await tx.get('accountAdmission/u');f.rows.set('accountAdmission/u',{state:'changed'});assert.deepEqual(await tx.get('accountAdmission/u'),before);
 });
 await assert.rejects(handles[1].get('accountAdmission/u'),/retired/);
 await assert.rejects(f.store.readSnapshot(tx=>{f.db.projectId='other';return tx.get('accountAdmission/u');}),/project changed/);
});
