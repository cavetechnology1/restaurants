'use strict';
const {createHash}=require('node:crypto');
const NS='restaurants-v1';
const id=x=>typeof x==='string'&&/^[A-Za-z0-9:_-]{1,128}$/.test(x);
const time=x=>Number.isSafeInteger(x)&&x>=0;
const fail=()=>{throw Error('Restaurants approval rejected');};
const canonical=x=>x && typeof x==='object' && !Array.isArray(x) ? Object.fromEntries(Object.keys(x).sort().map(k=>[k,canonical(x[k])])) : x;
const hash=x=>createHash('sha256').update(JSON.stringify(canonical(x))).digest('hex');
const principalKeys=['productUid','centralUid','sessionId','admissionRevision'];
const samePrincipal=(a,b)=>!!a && Object.keys(a).length===principalKeys.length && principalKeys.every(k=>Object.hasOwn(a,k)&&a[k]===b[k]);
const fields=['operationId','action','projectId','namespace','organizationId','branchId','registerId','planId','expectedRevision','validFrom','expiresAt','state','revokedAt'];
/** Trusted admission() is bound to an authenticated server caller, never a
 * caller-built principal. Store transactions must conflict on authorization
 * reads and offer create-only writes. Central admission and product storage
 * are separate authorities: rechecking closes observed changes, not a global
 * atomic revocation guarantee. No operator/proposal enrollment is exposed.
 */
function createRestaurantsLifecycleApproval({enabled=false,config,store,admission,
 policy,now=Date.now}={}) {
 let c,plans,maxWindow;
 try {
  c=Object.freeze({...config});plans=new Set(policy?.planIds);maxWindow=policy?.maxWindowMs;
  if(enabled!==true||c.product!=='restaurants'||c.namespace!==NS||!id(c.projectId)||['cave-pos','cave-shops'].includes(c.projectId)||
    typeof c.audience!=='string'||!c.audience||c.audience.length>256||typeof admission!=='function'||typeof now!=='function'||
    store?.projectId!==c.projectId||store?.namespace!==NS||typeof store.atomic!=='function'||
    !Array.isArray(policy?.planIds)||!plans.size||![...plans].every(x=>id(x)&&x!=='free_offline')||
    !Number.isSafeInteger(maxWindow)||maxWindow<=0||Object.keys(policy).some(k=>!['planIds','maxWindowMs'].includes(k)))fail();
 }catch(_){return Object.freeze({create:async()=>null,approve:async()=>null});}
 const active=r=>r&&r.projectId===c.projectId&&r.namespace===NS&&r.state==='active'&&r.revokedAt===null;
 function principal(p){
  const at=now();if(!p||p.projectId!==c.projectId||p.audience!==c.audience||p.kind!=='restaurants-session'||p.admissionState!=='central-managed'||
    !['productUid','centralUid','sessionId'].every(k=>id(p[k]))||!Number.isSafeInteger(p.admissionRevision)||p.admissionRevision<1||!time(p.expiresAt)||!time(at)||p.expiresAt<=at)fail();
  return Object.freeze({productUid:p.productUid,centralUid:p.centralUid,sessionId:p.sessionId,admissionRevision:p.admissionRevision});
 }
 async function finalAdmission(p){if(!samePrincipal(principal(await admission()),p))fail();}
 async function authorize(tx,p,proposalId,operationId){
  const proposal=await tx.get(`restaurantsLifecycleProposals/${proposalId}`);
  const operator=await tx.get(`restaurantsLifecycleOperators/${p.productUid}`);
  if(!active(proposal)||proposal.proposalId!==proposalId||!active(operator)||operator.productUid!==p.productUid||operator.centralUid!==p.centralUid||
    !Array.isArray(operator.allowedRegisterIds)||!operator.allowedRegisterIds.every(id)||
    !Array.isArray(operator.allowedActions)||!operator.allowedActions.every(x=>['issue','renew','revoke'].includes(x)))fail();
  const raw=proposal.command;
  if(!raw||Object.getPrototypeOf(raw)!==Object.prototype||Object.keys(raw).some(k=>!fields.includes(k))||
    !active(raw)||raw.operationId!==operationId||!operator.allowedActions.includes(raw.action)||!operator.allowedRegisterIds.includes(raw.registerId)||
    !['organizationId','branchId','registerId'].every(k=>id(raw[k]))||!Number.isSafeInteger(raw.expectedRevision)||raw.expectedRevision<0)fail();
  if(raw.action!=='revoke'&&(!plans.has(raw.planId)||!time(raw.validFrom)||!time(raw.expiresAt)||raw.expiresAt<=raw.validFrom||
    raw.expiresAt-raw.validFrom>maxWindow||raw.expiresAt<=now()))fail();
  const org=await tx.get(`restaurantsOrganizations/${raw.organizationId}`),branch=await tx.get(`restaurantsBranches/${raw.branchId}`),register=await tx.get(`restaurantsRegisters/${raw.registerId}`);
  if(!active(org)||org.organizationId!==raw.organizationId||!active(branch)||branch.branchId!==raw.branchId||branch.organizationId!==raw.organizationId||
    !active(register)||register.registerId!==raw.registerId||register.branchId!==raw.branchId||register.organizationId!==raw.organizationId)fail();
  return Object.fromEntries(fields.filter(k=>Object.hasOwn(raw,k)).map(k=>[k,raw[k]]));
 }
 async function create(request){try{
  if(!request||Object.getPrototypeOf(request)!==Object.prototype||Object.keys(request).sort().join(',')!=='operationId,proposalId'||!id(request.operationId)||!id(request.proposalId))fail();
  const {operationId,proposalId}=request;
  return await store.atomic(async tx=>{
   const p=principal(await admission());
   const command=await authorize(tx,p,proposalId,operationId);
   const path=`restaurantsLifecycleApprovals/${operationId}`,auditPath=`restaurantsLifecycleApprovalAudits/${operationId}`;
   const previous=await tx.get(path),audit=await tx.get(auditPath);
   await finalAdmission(p);
   if(previous||audit){
    if(!active(previous)||!active(audit)||previous.operationId!==operationId||previous.proposalId!==proposalId||!samePrincipal(previous.principal,p)||
      hash(previous.command)!==hash(command)||audit.commandHash!==hash(command)||audit.operationId!==operationId||audit.proposalId!==proposalId||!time(audit.createdAt)||
      !samePrincipal(audit.principal,p))fail();
    return {operationId,proposalId,commandHash:hash(command)};
   }
   if(typeof tx.create!=='function')fail();
   const createdAt=now();if(!time(createdAt))fail();
   const common={projectId:c.projectId,namespace:NS,state:'active',revokedAt:null,operationId,proposalId,principal:p};
   await tx.create(path,{...common,command});
   await tx.create(auditPath,{...common,commandHash:hash(command),createdAt});
   return {operationId,proposalId,commandHash:hash(command)};
  });
 }catch(_){return null;}}
 async function approve(tx,operationId){try{
  if(!id(operationId)||typeof tx?.get!=='function')fail();
  const p=principal(await admission());
  const row=await tx.get(`restaurantsLifecycleApprovals/${operationId}`);
  if(!active(row)||row.operationId!==operationId||!id(row.proposalId)||!samePrincipal(row.principal,p))fail();
  const command=await authorize(tx,p,row.proposalId,operationId);
  const audit=await tx.get(`restaurantsLifecycleApprovalAudits/${operationId}`);
  if(hash(command)!==hash(row.command)||!active(audit)||audit.operationId!==operationId||
    audit.proposalId!==row.proposalId||!samePrincipal(audit.principal,p)||!time(audit.createdAt)||audit.commandHash!==hash(command))fail();
  await finalAdmission(p);
  return command;
 }catch(_){return null;}}
 return Object.freeze({create,approve});
}
module.exports={createRestaurantsLifecycleApproval};
