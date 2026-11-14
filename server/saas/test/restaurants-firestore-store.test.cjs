'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const {createRestaurantsFirestoreStore} = require('../restaurants-firestore-store.cjs');
const config = {product:'restaurants',projectId:'demo-restaurants-saas',namespace:'restaurants-v1'};
const row = x => ({projectId:config.projectId, namespace:config.namespace, value:x});
function fixture() {
  const rows = new Map([['restaurantsOrganizations/o1',row(1)]]);
  const calls = [];
  const db = {projectId:config.projectId, retries:0,
    doc(path) { calls.push(['doc',path]);return Object.freeze({path}); },
    async runTransaction(callback) {
      calls.push(['transaction']);
      for(let attempt=0;;attempt++) {
        const before = structuredClone(rows), writes = new Map();
        const result = await callback({
          async get(ref) { calls.push(['get',ref.path]);const data=before.get(ref.path);return {exists:data!==undefined,data:()=>data}; },
          set(ref,data) { calls.push(['set',ref.path]);writes.set(ref.path,structuredClone(data)); },
        });
        if(attempt < db.retries) continue;
        for(const [path,data] of writes) rows.set(path,data);
        return result;
      }
    },
  };
  return {db,rows,calls,store:createRestaurantsFirestoreStore({enabled:true,config,firestore:db})};
}
test('default disabled and mismatched trusted project rejected without SDK calls',()=>{
  const f=fixture();assert.equal(f.calls.length,0);
  assert.throws(()=>createRestaurantsFirestoreStore({config,firestore:f.db}));
  assert.throws(()=>createRestaurantsFirestoreStore({enabled:true,config:{...config,projectId:'cave-pos'},firestore:f.db}));
  assert.throws(()=>createRestaurantsFirestoreStore({enabled:true,config:{...config,projectId:'other'},firestore:f.db}));
  assert.equal(f.calls.length,0);
});
test('reader coherent cloned data and no raw SDK references or write capability',async()=>{
  const f=fixture();let handle;
  const result=await f.store.readSnapshot(async tx=>{
    handle=tx;assert.deepEqual(Object.keys(tx),['get']);
    const first=await tx.get('restaurantsOrganizations/o1');
    f.rows.set('restaurantsOrganizations/o1',row(2));
    assert.equal((await tx.get('restaurantsOrganizations/o1')).value,1);
    assert.equal(await tx.get('restaurantsRegisters/missing'),undefined);
    assert.throws(()=>{first.value=99;}); return first;
  });
  assert.equal(result.value,1);await assert.rejects(handle.get('restaurantsOrganizations/o1'),/retired/);
});
test('strict path allowlist rejects traversal, foreign namespaces and restricted writes',async()=>{
  const f=fixture();
  for(const path of ['users/u','restaurantsOrganizations/o/x','restaurantsOrganizations/../o','restaurantsOrganizations/a%2Fb','restaurantsMemberships/o/admin/u','restaurantsOrganizations/','restaurantsOrganizations/a.b']) {
    await assert.rejects(f.store.readSnapshot(tx=>tx.get(path)));
  }
  for(const path of ['restaurantsLifecycleApprovalAudits/op','restaurantsLifecycleProposals/proposal','restaurantsLifecycleOperators/admin','restaurantsLifecycleApprovals/op','restaurantsMemberships/o/users/u','restaurantsOrganizations/o']) {
    await assert.rejects(f.store.atomic(tx=>tx.set(path,row(3))));
  }
  await f.store.readSnapshot(async tx=>{
    await tx.get('restaurantsLifecycleApprovalAudits/op'); await tx.get('restaurantsLifecycleProposals/proposal'); await tx.get('restaurantsLifecycleApprovals/op'); await tx.get('restaurantsLifecycleOperators/operator'); await tx.get('restaurantsMemberships/o/users/u');
  });
  assert.equal(f.calls.filter(c=>c[0]==='set').length,0);
});
test('atomic writes replace and rollback on failure; reads-after-write forbidden',async()=>{
  const f=fixture();
  await assert.rejects(f.store.atomic(async tx=>{await tx.get('restaurantsOrganizations/o1');tx.set('restaurantsEntitlements/e',row(3));throw Error('rollback');}));
  assert.equal(f.rows.has('restaurantsEntitlements/e'),false);
  await assert.rejects(f.store.atomic(async tx=>{tx.set('restaurantsEntitlements/e',row(3));await tx.get('restaurantsOrganizations/o1');}),/reads must/);
  assert.equal(f.rows.has('restaurantsEntitlements/e'),false);
  await f.store.atomic(async tx=>{await tx.get('restaurantsOrganizations/o1');tx.set('restaurantsEntitlements/e',row(3));tx.set('restaurantsEntitlementOperations/op',row(4));});
  assert.equal(f.rows.get('restaurantsEntitlements/e').value,3);
});
test('transaction retries retire old handles; caller cannot schedule later writes',async()=>{
  const f=fixture();f.db.retries=1;const handles=[];
  await f.store.atomic(async tx=>{if(handles.length) assert.throws(()=>handles[0].set('restaurantsEntitlements/e',row(9)),/retired/);handles.push(tx);tx.set('restaurantsEntitlements/e',row(handles.length));});
  assert.equal(f.rows.get('restaurantsEntitlements/e').value,2);
  assert.throws(()=>handles[1].set('restaurantsEntitlements/e',row(9)),/retired/);
});
test('reject SDK sentinels, foreign rows, oversized data, accessors and unsafe numbers',async()=>{
  const f=fixture();
  for(const data of [{...row(1),projectId:'foreign'}, {...row(1),value:new Date()},row(NaN),row(1.1),row('x'.repeat(131073)),{...row(1),get bad(){throw Error('getter ran');}}]) {
    await assert.rejects(f.store.atomic(tx=>tx.set('restaurantsEntitlements/e',data)));
  }
  f.rows.set('restaurantsOrganizations/o1',row(new Date()));
  await assert.rejects(f.store.readSnapshot(tx=>tx.get('restaurantsOrganizations/o1')),/SDK objects/);
});
test('in-flight reads must be awaited and target mutation fails closed',async()=>{
  const f=fixture();let pending;
  await assert.rejects(f.store.atomic(tx=>{pending=tx.get('restaurantsOrganizations/o1');pending.catch(()=>{});tx.set('restaurantsEntitlements/e',row(1));}),/await all reads/);
  await pending.catch(()=>{});
  await assert.rejects(f.store.readSnapshot(async tx=>{f.db.projectId='other';return tx.get('restaurantsOrganizations/o1');}),/project changed/);
  assert.equal(f.rows.has('restaurantsEntitlements/e'),false);
});
