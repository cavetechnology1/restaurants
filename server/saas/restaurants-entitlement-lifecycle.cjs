'use strict';
const {createPublicKey, createHash, verify} = require('node:crypto');
const {FREE} = require('./restaurants-plan-contract.cjs');
const NS = 'restaurants-v1', DOMAIN = 'cave-restaurants-plan-v1';
const id = x => typeof x === 'string' && /^[A-Za-z0-9:_-]{1,128}$/.test(x);
const time = x => Number.isSafeInteger(x) && x >= 0;
const hash = x => createHash('sha256').update(x).digest('hex');
const fail = () => { throw new Error('Restaurants lifecycle rejected'); };
/** Source-only. atomic must serialize conflicting reads/writes and roll back on
 * error. approve(tx, operationId) must read backend-owned authorization through
 * THIS transaction, including authenticated principal, register-scoped authority and current
 * operator/approval revocation. The capability must be bound to the authenticated
 * server caller: knowledge of an operation ID grants NOTHING. Never HTTP
 * or a pre-transaction cached decision. signBytes must be synchronous/pure,
 * locally bound, safe for transaction retry, with no external side effects.
 * These are trusted ports, not request data. No membership provisioning here.
 */
function createRestaurantsEntitlementLifecycle({enabled=false, config, store,
  approve, signBytes, catalog, now=Date.now}={}) {
  let c, key, plans, atomic;
  try {
    c = Object.freeze({...config});
    if (enabled !== true || c.product !== 'restaurants' || c.namespace !== NS ||
      !id(c.projectId) || ['cave-pos','cave-shops'].includes(c.projectId) ||
      typeof c.audience !== 'string' || !c.audience || c.audience.length > 256 ||
      !id(c.keyId) || !c.keyId.startsWith('restaurants:') ||
      !/^[a-f0-9]{64}$/.test(c.publicKeyFingerprint) ||
      !Array.isArray(c.otherProductKeyFingerprints) || !c.otherProductKeyFingerprints.length ||
      !c.otherProductKeyFingerprints.every(x=>typeof x==='string' && /^[a-f0-9]{64}$/.test(x)) ||
      c.otherProductKeyFingerprints.includes(c.publicKeyFingerprint) ||
      store?.projectId !== c.projectId || store?.namespace !== NS ||
      typeof store.atomic !== 'function' || typeof approve !== 'function' ||
      typeof signBytes !== 'function' || typeof now !== 'function' || !(catalog instanceof Map)) fail();
    key=createPublicKey(c.publicKey);
    if(key.asymmetricKeyType!=='rsa' || key.asymmetricKeyDetails.modulusLength<2048 ||
      hash(key.export({type:'spki',format:'der'}))!==c.publicKeyFingerprint) fail();
    plans=new Set();
    for(const [name,p] of catalog) {
      if(id(name) && name!=='free_offline' && p?.enabled===true &&
        Object.keys(p).every(k=>['enabled','features'].includes(k)) &&
        Array.isArray(p.features) && p.features.every(x=>typeof x==='string' && /^[A-Z0-9_]{1,64}$/.test(x))) plans.add(name);
    }
    atomic=store.atomic.bind(store);
  } catch (_) { return async()=>FREE; }
  const active = r => r && r.projectId===c.projectId && r.namespace===NS && r.state==='active' && r.revokedAt===null;
  return async request => {
    if(!request || Object.getPrototypeOf(request)!==Object.prototype ||
      Object.keys(request).length!==1 || !Object.hasOwn(request,'operationId') || !id(request.operationId)) return FREE;
    const operationId=request.operationId;
    try {
      return await atomic(async tx => {
        if(typeof tx?.get!=='function' || typeof tx?.set!=='function') fail();
        // Approval must remain current even for exact retry. Returning a stored
        // token never restores a superseded/revoked entitlement in the reader.
        const a=await approve(tx,operationId);
        const allowed=['operationId','action','projectId','namespace','organizationId','branchId','registerId','planId','expectedRevision','validFrom','expiresAt','state','revokedAt'];
        if(!active(a) || Object.keys(a).some(k=>!allowed.includes(k)) || a.operationId!==operationId ||
          !['issue','renew','revoke'].includes(a.action) ||
          !['organizationId','branchId','registerId'].every(k=>id(a[k])) ||
          !Number.isSafeInteger(a.expectedRevision) || a.expectedRevision<0) fail();
        const command=JSON.stringify(Object.fromEntries(allowed.map(k=>[k,a[k]??null])));
        const operationPath=`restaurantsEntitlementOperations/${operationId}`;
        const previous=await tx.get(operationPath);
        const entitlementId=`restaurants:${hash(JSON.stringify([c.projectId,a.organizationId,a.branchId,a.registerId]))}`;
        const path=`restaurantsEntitlements/${entitlementId}`;
        const row=await tx.get(path);
        const org=await tx.get(`restaurantsOrganizations/${a.organizationId}`);
        const branch=await tx.get(`restaurantsBranches/${a.branchId}`);
        const register=await tx.get(`restaurantsRegisters/${a.registerId}`);
        if(!active(org)||org.organizationId!==a.organizationId || !active(branch)||branch.organizationId!==a.organizationId||branch.branchId!==a.branchId ||
          !active(register)||register.organizationId!==a.organizationId||register.branchId!==a.branchId||register.registerId!==a.registerId) fail();
        if(previous) {
          const result=previous.result;
          if(previous.projectId!==c.projectId || previous.namespace!==NS || previous.commandHash!==hash(command) ||
            !result || result.offlineCore!==true || result.entitlementId!==entitlementId ||
            result.revision!==a.expectedRevision+1 || !row || row.entitlementId!==entitlementId ||
            row.projectId!==c.projectId || row.namespace!==NS || row.revision!==result.revision ||
            row.state!==result.state || row.organizationId!==a.organizationId ||
            row.branchId!==a.branchId || row.registerId!==a.registerId) fail();
          const at=now(); if(!time(at)) fail();
          if(a.action==='revoke') {
            if(result.signedEntitlement!==null || row.state!=='revoked' || !time(row.revokedAt)) fail();
          } else {
            if(!active(row) || !plans.has(a.planId) || !time(a.validFrom) || !time(a.expiresAt) ||
              at<a.validFrom || at>=a.expiresAt || typeof result.signedEntitlement!=='string' ||
              result.signedEntitlement.length>32768) fail();
            const parts=result.signedEntitlement.split('.');
            if(parts.length!==2 || !parts.every(p=>/^[A-Za-z0-9_-]+$/.test(p)) ||
              !verify('RSA-SHA256',Buffer.from(`${DOMAIN}.${parts[0]}`),key,Buffer.from(parts[1],'base64url'))) fail();
            const claim=JSON.parse(Buffer.from(parts[0],'base64url').toString('utf8'));
            const expected={projectId:c.projectId,audience:c.audience,kind:'restaurants-plan',keyId:c.keyId,
              entitlementId,revision:a.expectedRevision+1,planId:a.planId,organizationId:a.organizationId,
              branchId:a.branchId,registerId:a.registerId,validFrom:a.validFrom,expiresAt:a.expiresAt};
            if(!claim || Object.keys(claim).length!==Object.keys(expected).length ||
              !Object.entries(expected).every(([k,v])=>claim[k]===v && row[k]===v)) fail();
          }
          return structuredClone(result);
        }
        const revision=row?.revision ?? 0;
        if(revision!==a.expectedRevision || !Number.isSafeInteger(revision) || revision<0 || revision>=Number.MAX_SAFE_INTEGER ||
          (row && (row.projectId!==c.projectId || row.namespace!==NS || row.entitlementId!==entitlementId ||
            row.organizationId!==a.organizationId||row.branchId!==a.branchId||row.registerId!==a.registerId)) ||
          (a.action==='issue' ? row!==undefined && row!==null : !row)) fail();
        const at=now(); if(!time(at)) fail();
        let next, signedEntitlement=null;
        if(a.action==='revoke') {
          if(!active(row)) fail();
          next={...row,revision:revision+1,state:'revoked',revokedAt:at};
        } else {
          if((row && !active(row)) || !plans.has(a.planId) || !time(a.validFrom)||!time(a.expiresAt)||a.expiresAt<=a.validFrom || a.expiresAt<=at ||
            (row && (a.expiresAt<=row.expiresAt || a.validFrom<row.validFrom))) fail();
          const claim={projectId:c.projectId,audience:c.audience,kind:'restaurants-plan',keyId:c.keyId,
            entitlementId,revision:revision+1,planId:a.planId,organizationId:a.organizationId,branchId:a.branchId,registerId:a.registerId,
            validFrom:a.validFrom,expiresAt:a.expiresAt};
          const payload=Buffer.from(JSON.stringify(claim)).toString('base64url');
          const bytes=Buffer.from(`${DOMAIN}.${payload}`);
          const signature=signBytes(Buffer.from(bytes));
          if(!Buffer.isBuffer(signature) || signature.length>1024 || !verify('RSA-SHA256',bytes,key,signature)) fail();
          signedEntitlement=`${payload}.${signature.toString('base64url')}`;
          next={...claim,namespace:NS,state:'active',revokedAt:null};
        }
        const result={offlineCore:true,entitlementId,revision:next.revision,state:next.state,signedEntitlement};
        await tx.set(path,next);
        await tx.set(operationPath,{projectId:c.projectId,namespace:NS,commandHash:hash(command),result});
        return result;
      });
    } catch (_) { return FREE; }
  };
}
module.exports={createRestaurantsEntitlementLifecycle};
