// Local fake-only execution of the real tenant application. No listener/SDK/ADC.
import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
import { writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import assert from 'node:assert/strict';
const [repo,product] = process.argv.slice(2);
if (!repo || !['pos','restaurants'].includes(product)) throw Error('Pass Cloud repo and pos/restaurants');
if(execFileSync('git',['-C',resolve(repo),'status','--porcelain','--untracked-files=normal'],{encoding:'utf8'}).trim()) throw Error('Cloud fixture source must be clean committed checkout');
const base=pathToFileURL(resolve(repo)+'/');
const {fixture}=await import(new URL('test/fixtures/accounts-workspace-fixture.ts',base));
const {createTenantCatalogApplication}=await import(new URL('src/tenant-catalog-application.ts',base));
const f=await fixture();
if(product==='restaurants') await f.catalog.publish('admin',{expectedRevision:0,release:{product,name:'Fictional Restaurant',revision:1,capabilities:[{id:'registers',kind:'quantity',unit:'register'}],plans:[{id:'standard',name:'Standard',audience:{kind:'public'},price:{amount:100,currency:'USD',exponent:2},billing:'monthly',features:[],limits:{registers:2}}]}});
const project='demo-cave-cloud',origin='https://cloud.example.test';
const app=createTenantCatalogApplication({database:f.database,namespace:f.root,project,origin,clock:()=>1000,admit:async()=>true,
 auth:{app:{options:{projectId:project}},verifyIdToken:async(token,revoked)=>{assert.equal(token,'fake-customer');assert.equal(revoked,true);return {uid:'customer',iss:`https://securetoken.google.com/${project}`,aud:project,iat:0,exp:5,cave_sid:'s'.repeat(43),cave_epoch:1};}},
 admissions:{read:async()=>({policy:{state:'central-managed',centralUid:'central-customer',epoch:1},session:{productUid:'customer',centralUid:'central-customer',epoch:1,revokedAt:null,expiresAt:5000}})}});
const binding={organization:'org',product,instance:'register',subscription:'sub'};
const call=(body,path='/v1/entitlement')=>app.handle({method:'POST',path,headers:{origin,'content-type':'application/json',authorization:'Bearer fake-customer'},body:JSON.stringify(body)});
assert.equal((await call({action:'catalog.accept',...binding,plan:'standard',revision:1},'/v1/commands')).status,200);
const pending=await call(binding);assert.equal(pending.status,200);assert.equal(pending.body.reason,'pending');
f.rows.set(`${f.root}/organizations/org/catalogLifecycle/sub`,{schema:1,state:'active-fake',revision:1,until:9000});
const activeFake=await call(binding);assert.notEqual(activeFake.status,200);
f.rows.set(`${f.root}/organizations/org/catalogLifecycle/sub`,{schema:1,state:'canceled',revision:2,until:9000});
const canceled=await call(binding);assert.equal(canceled.status,200);assert.equal(canceled.body.reason,'canceled');
const sourceCommit=execFileSync('git',['-C',resolve(repo),'rev-parse','HEAD'],{encoding:'utf8'}).trim();
writeFileSync(new URL('./cloud_native_status_fixture.json',import.meta.url),JSON.stringify({sourceCommit,binding,pending,canceled,activeFake},null,2)+'\n');
console.log(`Exported ${product} native pending/canceled fixture; fake active denied. No live calls.`);
