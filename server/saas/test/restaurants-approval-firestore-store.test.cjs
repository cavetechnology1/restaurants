'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {createRestaurantsApprovalStore} = require('../restaurants-approval-firestore-store.cjs');
const config = {product:'restaurants',projectId:'demo-restaurants-saas',namespace:'restaurants-v1'};
const row = value => ({projectId:config.projectId,namespace:config.namespace,value});
function fixture() {
  const rows = new Map([['restaurantsLifecycleProposals/p',row(1)]]), calls=[];
  const db={projectId:config.projectId,retries:0,
    doc(path){calls.push(['doc',path]);return {path};},
    async runTransaction(fn){
      for(let i=0;;i++) {
        const snapshot=structuredClone(rows), staged=new Map();
        const result=await fn({
          async get(ref){ const data=snapshot.get(ref.path);return {exists:data!==undefined,data:()=>data};},
          create(ref,data){if(staged.has(ref.path)) throw Error('duplicate create');staged.set(ref.path,structuredClone(data));},
        });
        if(i<db.retries) continue;
        // Commit preconditions checked together, then all rows installed without
        // an await. Models create conflict/atomicity, not emulator qualification.
        for(const path of staged.keys()) if(rows.has(path)) throw Error('already exists');
        for(const [path,data] of staged) rows.set(path,data);
        return result;
      }
    },
  };
  const store=createRestaurantsApprovalStore({enabled:true,config,firestore:db});
  return {db,rows,calls,store};
}
test('default off, project bound, and no SDK initialization side effects',()=>{
  const f=fixture();assert.equal(f.calls.length,0);
  assert.throws(()=>createRestaurantsApprovalStore({config,firestore:f.db}));
  assert.throws(()=>createRestaurantsApprovalStore({enabled:true,config:{...config,projectId:'other'},firestore:f.db}));
  assert.equal(f.calls.length,0);
});
test('only approved reads and create-only approval/audit writes; no entitlement port',async()=>{
  const f=fixture();
  await f.store.atomic(async tx=>{
    assert.deepEqual(Object.keys(tx),['get','create']);
    for(const path of ['restaurantsLifecycleProposals/p','restaurantsLifecycleOperators/u','restaurantsLifecycleApprovals/op','restaurantsLifecycleApprovalAudits/op','restaurantsOrganizations/o','restaurantsBranches/b','restaurantsRegisters/r']) await tx.get(path);
    tx.create('restaurantsLifecycleApprovals/op',row(1));tx.create('restaurantsLifecycleApprovalAudits/op',row(2));
  });
  for(const path of ['restaurantsEntitlements/e','restaurantsEntitlementOperations/op','restaurantsLifecycleProposals/new','restaurantsLifecycleOperators/new','restaurantsOrganizations/new','restaurantsMemberships/o/users/u','restaurantsLifecycleApprovals/a/b','restaurantsLifecycleApprovals/..']) {
    await assert.rejects(f.store.atomic(tx=>tx.create(path,row(1))));
  }
  await assert.rejects(f.store.atomic(tx=>tx.get('restaurantsEntitlements/e')));
});
test('concurrent duplicate create has one winner and cannot partially append audit',async()=>{
  const f=fixture();
  const results=await Promise.allSettled(Array.from({length:8},(_,i)=>f.store.atomic(async tx=>{
    await tx.get('restaurantsLifecycleApprovals/shared');
    tx.create('restaurantsLifecycleApprovals/shared',row(i));
    tx.create(`restaurantsLifecycleApprovalAudits/a${i}`,row(i));
  })));
  assert.equal(results.filter(r=>r.status==='fulfilled').length,1);
  assert.equal([...f.rows.keys()].filter(p=>p.startsWith('restaurantsLifecycleApprovalAudits/')).length,1);
  await assert.rejects(f.store.atomic(tx=>tx.create('restaurantsLifecycleApprovals/shared',row(99))),/exists/);
});
test('callback errors rollback both creates and reads after create forbidden',async()=>{
  const f=fixture();
  await assert.rejects(f.store.atomic(tx=>{tx.create('restaurantsLifecycleApprovals/op',row(1));tx.create('restaurantsLifecycleApprovalAudits/op',row(2));throw Error('fail');}));
  assert.equal(f.rows.size,1);
  await assert.rejects(f.store.atomic(async tx=>{tx.create('restaurantsLifecycleApprovals/op',row(1));await tx.get('restaurantsLifecycleProposals/p');}),/reads must/);
  assert.equal(f.rows.size,1);
});
test('retry handles expire and copied snapshots cannot mutate SDK data',async()=>{
  const f=fixture();f.db.retries=1;const handles=[];
  await f.store.atomic(async tx=>{
    if(handles.length) assert.throws(()=>handles[0].create('restaurantsLifecycleApprovals/old',row(9)),/retired/);
    handles.push(tx);const data=await tx.get('restaurantsLifecycleProposals/p');
    assert.throws(()=>{data.value=88;});tx.create('restaurantsLifecycleApprovals/op',row(handles.length));
  });
  assert.equal(f.rows.get('restaurantsLifecycleApprovals/op').value,2);
  await assert.rejects(handles[1].get('restaurantsLifecycleProposals/p'),/retired/);
});
test('foreign data, SDK transforms, unawaited reads and SDK without create rejected',async()=>{
  const f=fixture();
  for(const data of [{...row(1),namespace:'pos-v1'},row(new Date()),row(Infinity)]) await assert.rejects(f.store.atomic(tx=>tx.create('restaurantsLifecycleApprovals/op',data)));
  let pending;
  await assert.rejects(f.store.atomic(tx=>{pending=tx.get('restaurantsLifecycleProposals/p');pending.catch(()=>{});tx.create('restaurantsLifecycleApprovals/op',row(1));}),/await all reads/);
  await pending.catch(()=>{});
  const bad={projectId:config.projectId,doc(){},runTransaction:fn=>fn({get(){},set(){}})};
  await assert.rejects(createRestaurantsApprovalStore({enabled:true,config,firestore:bad}).atomic(()=>{}),/create transaction/);
  assert.equal(f.rows.size,1);
});
