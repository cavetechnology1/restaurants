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
const deferred = () => { let resolve; const promise = new Promise(r => { resolve = r; }); return {promise, resolve}; };
const flush = async () => { for(let n=0;n<60;n++) await Promise.resolve(); };
for (const stage of ['initial lease','snapshot callback','snapshot result','row read','final lease']) {
  test(`total deadline at ${stage}; late work never grants or starts later ports`, async t => {
    t.mock.timers.enable({apis:['setTimeout']});
    const f=fixture(), hold=deferred();
    f.config.timeoutMs=1000;
    let leases=0, snapshots=0, gets=0, callback;
    f.options.sessionLease=async()=> { leases++; if(stage==='initial lease' || stage==='final lease' && leases===2) await hold.promise; return {...f.lease}; };
    f.store.readSnapshot=async fn=> {
      snapshots++; callback=fn;
      if(stage==='snapshot callback') await hold.promise;
      const result=await fn({get:async path=> { gets++; if(stage==='row read') await hold.promise; return structuredClone(f.rows.get(path)); }});
      if(stage==='snapshot result') await hold.promise;
      return result;
    };
    const pending=createRestaurantsPlanContract(f.options)(f.request());
    await flush();
    const before={leases,snapshots,gets};
    assert.equal(leases,stage==='final lease'?2:1);
    t.mock.timers.tick(1000);
    offline(await pending);
    hold.resolve(); await flush();
    assert.deepEqual({leases,snapshots,gets},before);
    if(callback) await assert.rejects(callback({get:()=>{throw new Error('late read must not start');}}), /deadline/);
    offline(await pending);
  });
}
test('deadline budget is shared across initial lease and storage', async t=>{
  t.mock.timers.enable({apis:['setTimeout']});
  const f=fixture(), first=deferred(), second=deferred(); let leases=0, snapshots=0;
  f.config.timeoutMs=1000;
  f.options.sessionLease=async()=>{leases++;await first.promise;return {...f.lease};};
  f.store.readSnapshot=async()=>{snapshots++;return second.promise;};
  const pending=createRestaurantsPlanContract(f.options)(f.request()); await flush();
  t.mock.timers.tick(600);first.resolve();await flush(); assert.equal(snapshots,1);
  t.mock.timers.tick(400);offline(await pending);
  second.resolve(true);await flush();assert.equal(leases,1);
});
test('default is fifteen seconds and captured timeout resists mutation', async t=>{
  t.mock.timers.enable({apis:['setTimeout']});
  const f=fixture(), hold=deferred();let complete=false;
  f.options.sessionLease=()=>hold.promise;
  const gate=createRestaurantsPlanContract(f.options);f.config.timeoutMs=1;
  const pending=gate(f.request()).then(v=>{complete=true;return v;});await flush();
  t.mock.timers.tick(14999);await flush();assert.equal(complete,false);
  t.mock.timers.tick(1);offline(await pending);hold.resolve(f.lease);await flush();assert.equal(f.reads.length,0);
});
for (const timeoutMs of [0,-1,15001,0.5,NaN,Infinity,'100',null]) {
  test(`invalid trusted timeout ${String(timeoutMs)} fails offline without ports`,async()=>{
    const f=fixture();f.config.timeoutMs=timeoutMs;let calls=0;
    f.options.sessionLease=async()=>{calls++;return f.lease;};
    offline(await createRestaurantsPlanContract(f.options)(f.request()));
    assert.equal(calls,0);assert.equal(f.reads.length,0);
  });
}
test('successful result clears deadline and subsequent requests use independent budgets',async t=>{
  t.mock.timers.enable({apis:['setTimeout']});const f=fixture();f.config.timeoutMs=1000;
  const gate=createRestaurantsPlanContract(f.options);
  const first=await gate(f.request());assert.equal(first.onlinePlan,true);
  t.mock.timers.tick(10000);
  assert.equal((await gate(f.request())).onlinePlan,true);
  assert.equal(first.offlineCore,true);
});
test('success clears its timer and retires retained snapshot callback',async t=>{
  t.mock.timers.enable({apis:['setTimeout']});
  const f=fixture();let callback,lateReads=0;
  const original=f.store.readSnapshot;
  f.store.readSnapshot=async fn=>{callback=fn;return original(fn);};
  const set=global.setTimeout,clear=global.clearTimeout,created=[],cleared=[];
  global.setTimeout=(...args)=>{const handle=set(...args);created.push(handle);return handle;};
  global.clearTimeout=handle=>{cleared.push(handle);return clear(handle);};
  try {
    assert.equal((await createRestaurantsPlanContract(f.options)(f.request())).onlinePlan,true);
    assert.equal(created.length,1);assert.deepEqual(cleared,created);
    await assert.rejects(callback({get:async()=>{lateReads++;}}),/deadline/);
    assert.equal(lateReads,0);
  } finally { global.setTimeout=set;global.clearTimeout=clear; }
});
