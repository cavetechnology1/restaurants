'use strict';
// Product authority composition in an explicit local demo only. Not live Accounts.
const assert=require('node:assert/strict');
const {createRequire}=require('node:module');
const {randomUUID,generateKeyPairSync,createHash,sign}=require('node:crypto');
if(process.env.FIRESTORE_EMULATOR_HOST!=='127.0.0.1:18091'||!process.env.RESTAURANTS_FIREBASE_ADMIN_PATH)throw Error('Explicit Restaurants local emulator required');
const installed=createRequire(require.resolve(process.env.RESTAURANTS_FIREBASE_ADMIN_PATH));
const {Firestore,Timestamp}=installed('@google-cloud/firestore');
const {createRestaurantsFirestoreStore}=require('../restaurants-firestore-store.cjs');
const {createRestaurantsApprovalStore}=require('../restaurants-approval-firestore-store.cjs');
const {createRestaurantsAdmissionStore}=require('../restaurants-admission-firestore-store.cjs');
const {createRestaurantsSessionAdmission}=require('../restaurants-session-admission.cjs');
const {createRestaurantsLifecycleApproval}=require('../restaurants-lifecycle-approval.cjs');
const {createRestaurantsEntitlementLifecycle}=require('../restaurants-entitlement-lifecycle.cjs');
const {createRestaurantsPlanContract,FREE}=require('../restaurants-plan-contract.cjs');
const projectId='demo-restaurants-saas',namespace='restaurants-v1';
const db=new Firestore({projectId,host:'127.0.0.1:18091',ssl:false});
(async()=>{
 const tag=randomUUID().replaceAll('-',''),uid='authority_'+tag,sid=('s'+tag).padEnd(43,'x'),centralSid=('c'+tag).padEnd(43,'y');
 const scope={organizationId:'o_'+tag,branchId:'b_'+tag,registerId:'r_'+tag},installationId='i_'+tag;
 const key=generateKeyPairSync('rsa',{modulusLength:2048}),other=generateKeyPairSync('rsa',{modulusLength:2048});
 const fp=k=>createHash('sha256').update(k.export({type:'spki',format:'der'})).digest('hex');
 const config={product:'restaurants',projectId,namespace,audience:'urn:demo:restaurants',timeoutMs:5000,keyId:'restaurants:authority-test',publicKey:key.publicKey.export({type:'spki',format:'pem'}),publicKeyFingerprint:fp(key.publicKey),otherProductKeyFingerprints:[fp(other.publicKey)]};
 const active={projectId,namespace,state:'active',revokedAt:null};
 const now=Date.now(), admissionPath=`accountAdmission/${uid}`,sessionPath=`caveSessions/${sid}`;
 const admission={state:'central-managed',centralUid:'fake-central',epoch:1};
 const session={productUid:uid,centralUid:'fake-central',centralSessionId:centralSid,epoch:1,revokedAt:null,expiresAt:now+120000,cleanupAt:Timestamp.fromMillis(now+300000)};
 const operatorPath=`restaurantsLifecycleOperators/${uid}`;
 const operator={...active,productUid:uid,centralUid:'fake-central',allowedRegisterIds:[scope.registerId],allowedActions:['issue','renew','revoke']};
 for(const [path,value] of [
  ['caveAuthPolicy/rollout',{mode:'required'}],[admissionPath,admission],[sessionPath,session],
  [`restaurantsOrganizations/${scope.organizationId}`,{...active,organizationId:scope.organizationId}],
  [`restaurantsBranches/${scope.branchId}`,{...active,organizationId:scope.organizationId,branchId:scope.branchId}],
  [`restaurantsRegisters/${scope.registerId}`,{...active,...scope,installationId}],
  [`restaurantsInstallations/${installationId}`,{...active,...scope,installationId}],
  [`restaurantsMemberships/${scope.organizationId}/users/${uid}`,{...active,organizationId:scope.organizationId,productUid:uid,allowedRegisterIds:[scope.registerId]}],
  [operatorPath,operator],[`orders/${uid}`,{fixture:true,total:11}],
 ])await db.doc(path).set(value);
 const mirror=createRestaurantsAdmissionStore({enabled:true,config,firestore:db});
 const store=createRestaurantsFirestoreStore({enabled:true,config,firestore:db});
 const approvals=createRestaurantsApprovalStore({enabled:true,config,firestore:db});
 // Both verifier and independent central-current authority remain explicit fakes.
 const token={uid,aud:projectId,iss:`https://securetoken.google.com/${projectId}`,firebase:{sign_in_provider:'custom'},cave_sid:sid,cave_epoch:1,exp:Math.floor((now+120000)/1000)};
 let authRevoked=false,centralCurrent=true,raceRetire=false;
 const auth={projectId,verifyIdToken:async(_bearer,checkRevoked)=>{assert.equal(checkRevoked,true);if(authRevoked)throw Error('fake revoked');return {...token};},getUser:async()=>({uid,disabled:false})};
 const lease=createRestaurantsSessionAdmission({enabled:true,config,auth,store:mirror,now:()=>now,verifyCentralCurrent:async (verified,bearer)=>{
  assert.equal(bearer,'fake');
  assert.equal(verified.centralSessionId,centralSid);
  if(raceRetire){raceRetire=false;await db.doc(admissionPath).set({...admission,state:'revoking',epoch:2});}
  return centralCurrent ? {current:true,checkedAt:now,expiresAt:now+10000} : false;
 }});
 assert.equal((await lease('fake')).productUid,uid);
 assert.equal(await createRestaurantsSessionAdmission({enabled:true,config,auth,store:mirror})('fake'),null);
 const policy={planIds:['fixture-plan'],maxWindowMs:120000};
 const workflow=createRestaurantsLifecycleApproval({enabled:true,config,store:approvals,admission:()=>lease('fake'),policy,now:()=>now});
 const catalog=new Map([['fixture-plan',{enabled:true,features:['FIXTURE_ONLY']}]]);
 const issue=createRestaurantsEntitlementLifecycle({enabled:true,config,store,catalog,approve:workflow.approve,now:()=>now,signBytes:b=>sign('RSA-SHA256',b,key.privateKey)});
 const gate=createRestaurantsPlanContract({enabled:true,config,store,catalog,sessionLease:lease,now:()=>now});
 const operationId='authority-op_'+tag,proposalId='authority-proposal_'+tag;
 const command={...active,...scope,operationId,action:'issue',planId:'fixture-plan',expectedRevision:0,validFrom:now-1000,expiresAt:now+60000};
 const proposal={...active,proposalId,command};
 await db.doc(`restaurantsLifecycleProposals/${proposalId}`).set(proposal);
 const request={operationId,proposalId};
 const [a,b]=await Promise.all([workflow.create(request),workflow.create(request)]);assert.ok(a);assert.deepEqual(a,b);
 const issued=await issue({operationId});assert.equal(issued.revision,1);
 assert.equal((await gate({bearer:'fake',installationId,signedEntitlement:issued.signedEntitlement})).onlinePlan,true);
 await db.doc(operatorPath).set({...operator,state:'revoked',revokedAt:now});
 assert.equal(await workflow.create(request),null);assert.deepEqual(await issue({operationId}),FREE);
 await db.doc(operatorPath).set(operator);
 await db.doc(`restaurantsLifecycleProposals/${proposalId}`).set({...proposal,state:'revoked',revokedAt:now});
 assert.deepEqual(await issue({operationId}),FREE);
 await db.doc(`restaurantsLifecycleProposals/${proposalId}`).set(proposal);
 const auditPath=`restaurantsLifecycleApprovalAudits/${operationId}`,audit=(await db.doc(auditPath).get()).data();
 await db.doc(auditPath).set({...audit,commandHash:'corrupt'});assert.deepEqual(await issue({operationId}),FREE);await db.doc(auditPath).set(audit);
 raceRetire=true;assert.equal(await lease('fake'),null);
 assert.deepEqual(await gate({bearer:'fake',installationId,signedEntitlement:issued.signedEntitlement}),FREE);
 await db.doc(admissionPath).set({...admission,deletionAccessOperationId:null});assert.equal(await lease('fake'),null);
 await db.doc(admissionPath).set(admission);centralCurrent=false;assert.equal(await lease('fake'),null);centralCurrent=true;
 authRevoked=true;assert.equal(await workflow.create(request),null);authRevoked=false;
 assert.deepEqual((await db.doc(`orders/${uid}`).get()).data(),{fixture:true,total:11});
 await assert.rejects(mirror.readSnapshot(tx=>tx.get(`restaurantsEntitlements/${issued.entitlementId}`)));
 console.log('PASS Restaurants authority emulator: canonical product mirror + mandatory fake central check, trusted create-only approval/audit, exact replay, issuance/reader round-trip, operator/proposal/audit rejection and retirement race; business untouched. Real authentication remains unqualified.');
})().then(()=>db.terminate(),async error=>{console.error(error);await db.terminate();process.exitCode=1;});
