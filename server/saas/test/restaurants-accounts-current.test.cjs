'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const {createRestaurantsAccountsCurrent:create}=require('../restaurants-accounts-current.cjs');
function fixture(){
 const config={product:'restaurants',namespace:'restaurants-v1',projectId:'qa-restaurants',audience:'qa:restaurants',clientId:'qa-restaurants-client',accountsAudience:'qa:accounts-current',timeoutMs:100,maxResponseAgeMs:10000};
 const tuple={projectId:config.projectId,audience:config.audience,productUid:'u',centralUid:'cu',sessionId:'s'.repeat(43),centralSessionId:'c'.repeat(43),admissionRevision:2};
 const response={version:1,current:true,projectId:tuple.projectId,productUid:'u',centralUid:'cu',sessionId:tuple.sessionId,centralSessionId:tuple.centralSessionId,epoch:2,checkedAt:1000,expiresAt:2000};
 let clock=1000,calls=0;
 const transport={audience:config.accountsAudience,request:async body=>{calls++;assert.equal(body.sourceIdToken,'synthetic-bearer');assert.equal(body.clientId,'qa-restaurants-client');assert.equal(body.purpose,'product-session-current-v1');assert.ok(Object.isFrozen(body));assert.ok(Object.isFrozen(body.expected));assert.equal(body.expected.epoch,2);return structuredClone(response);}};
 const options={enabled:true,config,transport,now:()=>clock};
 return{options,tuple,response,calls:()=>calls,setTime:n=>clock=n,run:()=>create(options)(tuple,'synthetic-bearer')};
}
test('default disabled requires no transport calls',async()=>{const f=fixture();assert.equal(await create({...f.options,enabled:false})(f.tuple,'synthetic-bearer'),false);assert.equal(f.calls(),0);});
test('exact minimal current response accepted, no cache',async()=>{const f=fixture();const check=create(f.options);assert.deepEqual(await check(f.tuple,'synthetic-bearer'),{current:true,checkedAt:1000,expiresAt:2000});assert.deepEqual(await check(f.tuple,'synthetic-bearer'),{current:true,checkedAt:1000,expiresAt:2000});assert.equal(f.calls(),2);});
test('all tuple mismatches, extra profile fields and truthy current denied',async()=>{for(const patch of [{projectId:'cave-pos'},{productUid:'other'},{centralUid:'other'},{sessionId:'z'.repeat(43)},{centralSessionId:'z'.repeat(43)},{epoch:3},{profile:{}},{current:1},{version:2}]){const f=fixture();Object.assign(f.response,patch);assert.equal(await f.run(),false);}});
test('unsafe stale future or oversized response time denied',async()=>{for(const patch of [{checkedAt:NaN},{checkedAt:1001},{checkedAt:0,expiresAt:20000},{expiresAt:1000},{expiresAt:Infinity},{checkedAt:0,expiresAt:10001}]){const f=fixture();Object.assign(f.response,patch);assert.equal(await f.run(),false);}});
test('fixed config and callback captured; transport audience drift denies',async()=>{const f=fixture();const check=create(f.options);f.options.config.clientId='changed';f.options.transport.request=()=>{throw Error('replacement must not run');};assert.deepEqual(await check(f.tuple,'synthetic-bearer'),{current:true,checkedAt:1000,expiresAt:2000});f.options.transport.audience='other';assert.equal(await check(f.tuple,'synthetic-bearer'),false);});
test('timeout rejects late response without new network work',async()=>{const f=fixture();let finish;f.options.config.timeoutMs=5;f.options.transport.request=()=>new Promise(r=>finish=r);assert.equal(await f.run(),false);finish(f.response);await new Promise(r=>setTimeout(r,5));});
test('exceptions and invalid composition return false',async()=>{const f=fixture();f.options.transport.request=async()=>{throw Error('synthetic');};assert.equal(await f.run(),false);for(const maxResponseAgeMs of [0,10001,NaN])assert.equal(await create({...f.options,config:{...f.options.config,maxResponseAgeMs}})(f.tuple,'synthetic-bearer'),false);});
test('concurrent calls preserve their own original bearer and copied response evidence',async()=>{
 const f=fixture(), seen=[];f.options.transport.request=async body=>{seen.push(body.sourceIdToken);await Promise.resolve();return f.response;};
 const check=create(f.options);const results=await Promise.all([check(f.tuple,'fake-A'),check(f.tuple,'fake-B')]);
 assert.deepEqual(seen,['fake-A','fake-B']);assert.ok(results.every(x=>x.current===true&&Object.isFrozen(x)));
 f.response.expiresAt=999999;assert.equal(results[0].expiresAt,2000);
});
test('zero admission epoch and wrong trusted tuple denied before transport',async()=>{const f=fixture();const check=create(f.options);assert.equal(await check({...f.tuple,admissionRevision:0},'synthetic-bearer'),false);assert.equal(await check({...f.tuple,audience:'other'},'synthetic-bearer'),false);assert.equal(f.calls(),0);});
