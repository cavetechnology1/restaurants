'use strict';
// Explicit local fixture only. No default project, credential loading or live fallback.
const assert=require('node:assert/strict');
const {createRequire}=require('node:module');
const {randomUUID,generateKeyPairSync,createHash,sign}=require('node:crypto');
const host=process.env.FIRESTORE_EMULATOR_HOST;
if(host!=='127.0.0.1:18091' || !process.env.RESTAURANTS_FIREBASE_ADMIN_PATH)
 throw Error('Explicit Restaurants loopback emulator and installed SDK path required');
const installed=createRequire(require.resolve(process.env.RESTAURANTS_FIREBASE_ADMIN_PATH));
const {Firestore}=installed('@google-cloud/firestore');
const {createRestaurantsFirestoreStore}=require('../restaurants-firestore-store.cjs');
const {createRestaurantsEntitlementLifecycle}=require('../restaurants-entitlement-lifecycle.cjs');
const {createRestaurantsPlanContract,FREE}=require('../restaurants-plan-contract.cjs');
const projectId='demo-restaurants-saas',namespace='restaurants-v1';
const db=new Firestore({projectId,host,ssl:false});
(async()=>{
 const tag=randomUUID().replaceAll('-',''), ids={org:'org_'+tag,branch:'branch_'+tag,register:'register_'+tag,installation:'device_'+tag,user:'user_'+tag,operator:'operator_'+tag};
 const key=generateKeyPairSync('rsa',{modulusLength:2048});
 const other=generateKeyPairSync('rsa',{modulusLength:2048});
 const fingerprint=k=>createHash('sha256').update(k.export({type:'spki',format:'der'})).digest('hex');
 const config={product:'restaurants',namespace,projectId,audience:'urn:demo:restaurants',keyId:'restaurants:ephemeral',publicKey:key.publicKey.export({type:'spki',format:'pem'}),publicKeyFingerprint:fingerprint(key.publicKey),otherProductKeyFingerprints:[fingerprint(other.publicKey)]};
 const active={projectId,namespace,state:'active',revokedAt:null};
 const scope={organizationId:ids.org,branchId:ids.branch,registerId:ids.register};
 const membership={...active,organizationId:ids.org,productUid:ids.user,allowedRegisterIds:[ids.register]};
 const operator={...active,operatorId:ids.operator,capabilities:['manage-test-entitlements'],allowedRegisterIds:[ids.register]};
 const seed=new Map([
  [`restaurantsOrganizations/${ids.org}`,{...active,organizationId:ids.org}],
  [`restaurantsBranches/${ids.branch}`,{...active,organizationId:ids.org,branchId:ids.branch}],
  [`restaurantsRegisters/${ids.register}`,{...active,...scope,installationId:ids.installation}],
  [`restaurantsInstallations/${ids.installation}`,{...active,...scope,installationId:ids.installation}],
  [`restaurantsMemberships/${ids.org}/users/${ids.user}`,membership],
  [`restaurantsLifecycleOperators/${ids.operator}`,operator],
  [`orders/${tag}`,{fixture:true,total:7}],
 ]);
 for(const [p,v] of seed)await db.doc(p).set(v);
 const store=createRestaurantsFirestoreStore({enabled:true,config,firestore:db});
 let clock=Date.now();
 const catalog=new Map([['fixture-plan',{enabled:true,features:['FIXTURE_ONLY']}]]);
 // Fake trusted server caller is fixed here, not taken from a request or local role.
 const approve=async(tx,operationId)=>{
  const a=await tx.get(`restaurantsLifecycleApprovals/${operationId}`);
  const o=await tx.get(`restaurantsLifecycleOperators/${ids.operator}`);
  if(!a || a.operatorId!==ids.operator || o?.operatorId!==ids.operator ||
   o.projectId!==projectId || o.namespace!==namespace || o.state!=='active' || o.revokedAt!==null ||
   !o.capabilities?.includes('manage-test-entitlements') || !o.allowedRegisterIds?.includes(a.registerId))return null;
  const {operatorId,...command}=a;return command;
 };
 const options={enabled:true,config,store,catalog,approve,now:()=>clock,signBytes:bytes=>sign('RSA-SHA256',bytes,key.privateKey)};
 const issue=createRestaurantsEntitlementLifecycle(options);
 const gate=createRestaurantsPlanContract({enabled:true,config,store,catalog,now:()=>clock,
  sessionLease:async()=>({projectId,audience:config.audience,kind:'restaurants-session',admissionState:'central-managed',productUid:ids.user,centralUid:'fake-central',sessionId:'fake-session',admissionRevision:1,expiresAt:clock+60000})});
 const command=async(name,action,expectedRevision,expiresAt=clock+30000)=>{
  const operationId=name+'_'+tag;
  await db.doc(`restaurantsLifecycleApprovals/${operationId}`).set({...active,...scope,operationId,action,expectedRevision,planId:'fixture-plan',validFrom:clock-1000,expiresAt,operatorId:ids.operator});
  return {operationId};
 };
 const request=token=>({bearer:'fake-never-sent',installationId:ids.installation,signedEntitlement:token});
 const a=await command('issue','issue',0);
 const [first,retry]=await Promise.all([issue(a),issue(a)]);
 assert.equal(first.revision,1);assert.deepEqual(retry,first);
 assert.equal((await gate(request(first.signedEntitlement))).onlinePlan,true);
 await db.doc(`restaurantsMemberships/${ids.org}/users/${ids.user}`).set({...membership,allowedRegisterIds:[]});
 assert.deepEqual(await gate(request(first.signedEntitlement)),FREE);
 await db.doc(`restaurantsMemberships/${ids.org}/users/${ids.user}`).set(membership);
 const renew=await command('renew','renew',1,clock+60000);
 const second=await issue(renew);assert.equal(second.revision,2);assert.equal(second.entitlementId,first.entitlementId);
 assert.deepEqual(await issue(a),FREE);assert.deepEqual(await gate(request(first.signedEntitlement)),FREE);
 assert.equal((await gate(request(second.signedEntitlement))).onlinePlan,true);
 await db.doc(`restaurantsLifecycleOperators/${ids.operator}`).set({...operator,state:'revoked',revokedAt:clock});
 assert.deepEqual(await issue(renew),FREE);
 await db.doc(`restaurantsLifecycleOperators/${ids.operator}`).set(operator);
 const failing=await command('rollback','renew',2,clock+90000);
 const faultStore={...store,atomic:fn=>store.atomic(async tx=>{await fn(tx);throw Error('synthetic post-write fault');})};
 assert.deepEqual(await createRestaurantsEntitlementLifecycle({...options,store:faultStore})(failing),FREE);
 assert.equal((await db.doc(`restaurantsEntitlements/${second.entitlementId}`).get()).data().revision,2);
 assert.equal((await db.doc(`restaurantsEntitlementOperations/${failing.operationId}`).get()).exists,false);
 const competingRenew=await command('race-renew','renew',2,clock+120000);
 const competingRevoke=await command('race-revoke','revoke',2);
 const raced=await Promise.all([issue(competingRenew),issue(competingRevoke)]);
 assert.equal(raced.filter(x=>x.revision===3).length,1);assert.equal(raced.filter(x=>x.planId==='free_offline').length,1);
 assert.deepEqual(await gate(request(second.signedEntitlement)),FREE);
 const winner=raced.find(x=>x.revision===3);
 if(winner.state==='active'){
  assert.equal((await gate(request(winner.signedEntitlement))).onlinePlan,true);
  const revoked=await issue(await command('final-revoke','revoke',3));assert.equal(revoked.revision,4);
  assert.deepEqual(await gate(request(winner.signedEntitlement)),FREE);
 }
 await assert.rejects(store.atomic(tx=>tx.set(`orders/${tag}`,{...active,total:99})));
 let escaped;await store.readSnapshot(async tx=>{escaped=tx;await tx.get(`restaurantsOrganizations/${ids.org}`);});
 await assert.rejects(async()=>escaped.get(`restaurantsOrganizations/${ids.org}`));
 assert.deepEqual((await db.doc(`orders/${tag}`).get()).data(),{fixture:true,total:7});
 console.log('PASS Restaurants local emulator: exact retry, renewal, membership/operator revocation, competing commands, rollback, reader round-trip and scope isolation; offline core retained.');
})().then(()=>db.terminate(),async error=>{console.error(error);await db.terminate();process.exitCode=1;});
