'use strict';
// Read-only product-side canonical Accounts mirror. No Auth/Firestore SDK init,
// credentials, central Accounts calls, mutation port or entitlement access.
const PROJECTION_VERSION=1;
const NS='restaurants-v1', UID=/^[A-Za-z0-9:_-]{1,128}$/, SID=/^[A-Za-z0-9_-]{43}$/;
const fail=message=>{throw Error(`Restaurants admission store: ${message}`);};
function fields(path) {
  if(path==='caveAuthPolicy/rollout') return ['mode'];
  if(typeof path!=='string') fail('path denied');
  const p=path.split('/');
  if(p.length===2&&p[0]==='accountAdmission'&&UID.test(p[1])) return ['state','centralUid','epoch','deletionAccessOperationId'];
  if(p.length===2&&p[0]==='caveSessions'&&SID.test(p[1])) return ['centralSessionId','productUid','centralUid','epoch','expiresAt','revokedAt'];
  fail('path denied');
}
function project(data,keys) {
  if(!data||![Object.prototype,null].includes(Object.getPrototypeOf(data))) fail('invalid snapshot data');
  const result={};
  for(const key of keys) {
    const d=Object.getOwnPropertyDescriptor(data,key);
    if(!d) continue;
    if(!Object.hasOwn(d,'value')) fail('accessor forbidden');
    // Presence alone is disqualifying in the admission contract. Preserve it
    // without exposing the operation payload or allowing an undefined omission.
    if(key==='deletionAccessOperationId') {result[key]=true;continue;}
    const v=d.value;
    if(v!==null && typeof v!=='boolean' &&
      !(typeof v==='string'&&v.length<=1024) &&
      !(typeof v==='number'&&Number.isSafeInteger(v))) fail('noncanonical field');
    result[key]=v;
  }
  // Ignore unrelated canonical metadata, including cleanupAt SDK Timestamp;
  // no SDK object or reference escapes the projection.
  return Object.freeze(result);
}
function createRestaurantsAdmissionStore({enabled=false,config,firestore}={}) {
  const projectId=config?.projectId;
  if(enabled!==true||config?.product!=='restaurants'||config?.namespace!==NS||
    typeof projectId!=='string'||!UID.test(projectId)||['cave-pos','cave-shops'].includes(projectId)||
    firestore?.projectId!==projectId||typeof firestore?.doc!=='function'||typeof firestore?.runTransaction!=='function') fail('untrusted composition');
  const run=firestore.runTransaction.bind(firestore),doc=firestore.doc.bind(firestore);
  const bound=()=>{if(firestore.projectId!==projectId)fail('project changed');};
  return Object.freeze({projectId,namespace:NS,projectionVersion:PROJECTION_VERSION,async readSnapshot(callback){
    if(typeof callback!=='function')fail('callback required');bound();
    return run(async sdk=>{
      let alive=true,pending=0;
      const live=()=>{if(!alive)fail('retired transaction');bound();};
      const tx=Object.freeze({async get(path){
        live();const keys=fields(path);pending++;
        try{
          const snapshot=await sdk.get(doc(path));live();
          if(snapshot?.exists===false)return undefined;
          if(snapshot?.exists!==true||typeof snapshot.data!=='function')fail('invalid snapshot');
          return project(snapshot.data(),keys);
        }finally{pending--;}
      }});
      try{const result=await callback(tx);live();if(pending)fail('unawaited reads');return result;}
      finally{alive=false;}
    });
  }});
}
module.exports={createRestaurantsAdmissionStore};
