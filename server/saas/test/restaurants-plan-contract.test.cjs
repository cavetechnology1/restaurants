'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {generateKeyPairSync, createHash, sign} = require('node:crypto');
const {createRestaurantsPlanContract, FREE} = require('../restaurants-plan-contract.cjs');
// Ephemeral synthetic keys only, never written or transmitted.
const key = generateKeyPairSync('rsa', {modulusLength: 2048});
const other = generateKeyPairSync('rsa', {modulusLength: 2048});
const fingerprint = k => createHash('sha256').update(k.export({type:'spki', format:'der'})).digest('hex');
function fixture() {
  let clock = 1000;
  const config = {product:'restaurants', namespace:'restaurants-v1', projectId:'qa-restaurants-only',
    audience:'urn:qa:restaurants', keyId:'restaurants:qa-key',
    publicKey:key.publicKey.export({type:'spki',format:'pem'}), publicKeyFingerprint:fingerprint(key.publicKey),
    otherProductKeyFingerprints:[fingerprint(other.publicKey)]};
  const claim = {projectId:config.projectId, audience:config.audience, kind:'restaurants-plan', keyId:config.keyId,
    entitlementId:'e1', revision:1, planId:'qa-plan', organizationId:'o1', branchId:'b1', registerId:'r1', validFrom:500, expiresAt:2000};
  const active = {projectId:config.projectId, namespace:config.namespace, state:'active', revokedAt:null};
  const rows = new Map([
    ['restaurantsInstallations/i1', {...active, installationId:'i1', organizationId:'o1',branchId:'b1',registerId:'r1'}],
    ['restaurantsOrganizations/o1', {...active, organizationId:'o1'}],
    ['restaurantsBranches/b1', {...active,organizationId:'o1',branchId:'b1'}],
    ['restaurantsRegisters/r1', {...active,organizationId:'o1',branchId:'b1',registerId:'r1',installationId:'i1'}],
    ['restaurantsMemberships/o1/users/u1', {...active,organizationId:'o1',productUid:'u1',allowedRegisterIds:['r1']}],
    ['restaurantsEntitlements/e1', {...active,...claim}],
  ]);
  const reads = [];
  const store = {projectId:config.projectId,namespace:config.namespace,
    readSnapshot: async fn => fn({get:async path => {reads.push(path);return structuredClone(rows.get(path));}})};
  const lease = {projectId:config.projectId,audience:config.audience,kind:'restaurants-session',
    admissionState:'central-managed',productUid:'u1',centralUid:'central-qa',sessionId:'session-qa',admissionRevision:1,expiresAt:1800};
  const catalog = new Map([['qa-plan',{enabled:true,features:['QA_ONLY','QA_ONLY']}]]);
  const options = {enabled:true,config,store,catalog,sessionLease:async () => ({...lease}),now:()=>clock};
  const token = (changes={}, signingKey=key.privateKey, domain='cave-restaurants-plan-v1') => {
    const payload = Buffer.from(JSON.stringify({...claim,...changes})).toString('base64url');
    return `${payload}.${sign('RSA-SHA256', Buffer.from(`${domain}.${payload}`), signingKey).toString('base64url')}`;
  };
  const request = () => ({bearer:'fake-never-sent',installationId:'i1',signedEntitlement:token()});
  return {config,claim,rows,reads,store,lease,catalog,options,token,request,setTime:v=>clock=v};
}
const offline = result => {assert.deepEqual(result,FREE);assert.equal(result.offlineCore,true);};
test('default disabled performs no dependency calls; malformed requests remain offline', async () => {
  const f=fixture(); let calls=0;
  const gate=createRestaurantsPlanContract({...f.options,enabled:undefined,sessionLease:async()=>{calls++;}});
  for(const input of [undefined,null,{},[],42,f.request()]) offline(await gate(input));
  assert.equal(calls,0);assert.equal(f.reads.length,0);
});
test('trusted current scope grants only frozen catalog optional features; no records change',async()=>{
  const f=fixture(), before=structuredClone(f.rows), gate=createRestaurantsPlanContract(f.options);
  f.catalog.get('qa-plan').features.push('LATER');f.config.audience='mutated';
  const result=await gate({...f.request(),role:'owner',features:['UNTRUSTED'],profile:{admin:true}});
  assert.deepEqual(result,{planId:'qa-plan',onlinePlan:true,offlineCore:true,features:['QA_ONLY']});
  assert.ok(Object.isFrozen(result));assert.ok(Object.isFrozen(result.features));assert.deepEqual(f.rows,before);
  assert.equal(f.reads.length,6);assert.ok(f.reads.every(p=>p.startsWith('restaurants')));
});
for(const [field,value] of Object.entries({projectId:'cave-pos',audience:'urn:pos',kind:'pos-plan',keyId:'pos:key',organizationId:'other',branchId:'other',registerId:'other',revision:2,planId:'unknown',expiresAt:1000,validFrom:1001,addons:[]})) {
  test(`signed incompatible claim ${field} is offline`,async()=>{const f=fixture();offline(await createRestaurantsPlanContract(f.options)({...f.request(),signedEntitlement:f.token({[field]:value})}));});
}
test('signature key, domain and envelope cannot be supplied by caller',async()=>{
  const f=fixture(),gate=createRestaurantsPlanContract(f.options);
  for(const signedEntitlement of [f.token({},other.privateKey),f.token({},key.privateKey,'pos-plan'), 'x.y', 'x'.repeat(32769)]) offline(await gate({...f.request(),signedEntitlement}));
  assert.equal(f.reads.length,0);
});
for(const field of ['projectId','audience','kind','admissionState','productUid','expiresAt']) test(`invalid central lease ${field} cannot use local role`,async()=>{
  const f=fixture();f.lease[field]=field==='expiresAt'?999:'wrong';
  offline(await createRestaurantsPlanContract(f.options)({...f.request(),role:'owner',productUid:'u1'}));
});
test('POS membership only is insufficient and never queried',async()=>{
  const f=fixture();const member=f.rows.get('restaurantsMemberships/o1/users/u1');
  f.rows.delete('restaurantsMemberships/o1/users/u1');f.rows.set('posMemberships/o1/users/u1',member);
  offline(await createRestaurantsPlanContract(f.options)(f.request()));assert.ok(f.reads.every(p=>!p.startsWith('pos')));
});
for(const path of ['restaurantsInstallations/i1','restaurantsOrganizations/o1','restaurantsBranches/b1','restaurantsRegisters/r1','restaurantsMemberships/o1/users/u1','restaurantsEntitlements/e1']) test(`revocation at ${path} is checked each call`,async()=>{
  const f=fixture(),gate=createRestaurantsPlanContract(f.options);assert.equal((await gate(f.request())).onlinePlan,true);
  f.rows.get(path).revokedAt=1000;offline(await gate(f.request()));
});
test('revoked or superseded entitlement cannot replay despite valid signature',async()=>{
  const f=fixture(),gate=createRestaurantsPlanContract(f.options);assert.equal((await gate(f.request())).onlinePlan,true);
  f.rows.get('restaurantsEntitlements/e1').revision=2;offline(await gate(f.request()));
});
test('exact register membership required, no wildcard owner privilege',async()=>{
  const f=fixture();f.rows.get('restaurantsMemberships/o1/users/u1').allowedRegisterIds=['*'];
  f.rows.get('restaurantsMemberships/o1/users/u1').role='owner';offline(await createRestaurantsPlanContract(f.options)(f.request()));
});
test('expiry after awaited storage check falls back offline',async()=>{
  const f=fixture(),read=f.store.readSnapshot;
  f.store.readSnapshot=async fn=>{const result=await read(fn);f.setTime(1800);return result;};
  offline(await createRestaurantsPlanContract(f.options)(f.request()));
});
test('dependency failure and nonboolean snapshot result never grant',async()=>{
  for(const broken of [async()=>{throw Error('offline');},async()=>({allowed:true}),async()=>Promise.resolve('true')]) {
    const f=fixture();f.store.readSnapshot=broken;offline(await createRestaurantsPlanContract(f.options)(f.request()));
  }
});
test('key pin, product identity, namespace and no price/addon catalog are mandatory',async()=>{
  for(const mutate of [f=>{f.config.publicKeyFingerprint='0'.repeat(64);},f=>{f.config.otherProductKeyFingerprints=[f.config.publicKeyFingerprint];},f=>{f.config.namespace='pos';},f=>{f.config.product='pos';},f=>{f.store.namespace='pos';},f=>{f.catalog.get('qa-plan').price=1;},f=>{f.catalog.get('qa-plan').addons=[];}]) {
    const f=fixture();mutate(f);offline(await createRestaurantsPlanContract(f.options)(f.request()));
  }
});

for (const change of ['revoked','retired','productUid','centralUid','sessionId','admissionRevision','expiresAt']) test(`admission ${change} during awaited membership read denies grant`, async()=>{
  const f=fixture(); let changed=false, calls=0;
  f.options.sessionLease=async()=>{
    calls++;
    if(changed && change==='revoked') throw Error('revoked');
    const result={...f.lease};
    if(changed) {
      if(change==='retired') result.admissionState='retired';
      else if(change==='admissionRevision') result.admissionRevision=2;
      else if(change==='expiresAt') result.expiresAt=999;
      else result[change]='changed';
    }
    return result;
  };
  const read=f.store.readSnapshot;
  f.store.readSnapshot=async fn=>{const result=await read(fn); await Promise.resolve(); changed=true; return result;};
  offline(await createRestaurantsPlanContract(f.options)(f.request()));
  assert.equal(calls,2);
});
