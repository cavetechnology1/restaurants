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
const {createNativeCatalogApplication}=await import(new URL('src/native-catalog-application.ts',base));
const f=await fixture();
if(product==='restaurants') await f.catalog.publish('admin',{expectedRevision:0,release:{product,name:'Fictional Restaurant',revision:1,capabilities:[{id:'registers',kind:'quantity',unit:'register'}],plans:[{id:'standard',name:'Standard',audience:{kind:'public'},price:{amount:100,currency:'USD',exponent:2},billing:'monthly',features:[],limits:{registers:2}}]}});
const origin='https://cloud.cave.technology', token='t'.repeat(43);
let revoked=false;
const app=createNativeCatalogApplication({database:f.database,namespace:f.root,product,clock:()=>1000,admit:async()=>true,
 verifier:{introspect:async(t,context)=>{
  assert.equal(t,token);assert.deepEqual(context,{clientId:`cave-${product}-native`,audience:origin});
  return {active:!revoked,issuer:'https://accounts.cave.technology',audience:origin,clientId:`cave-${product}-native`,product,subject:'customer',session:'s'.repeat(43),issuedAt:100,expiresAt:5000};
 }}});
const binding={organization:'org',product,instance:'register',subscription:'sub'};
const call=(body,path='/v1/entitlement')=>app.handle({method:'POST',path:`/native/${product}${path}`,headers:{'content-type':'application/json',authorization:`Bearer ${token}`},body:JSON.stringify(body)});
const plans=await call({action:'catalog.plans',organization:binding.organization,product},'/v1/commands');assert.equal(plans.status,200);
const accepted=await call({action:'catalog.accept',...binding,plan:'standard',revision:1},'/v1/commands');assert.equal(accepted.status,200);assert.equal(accepted.body.state,'pending');
const pending=await call(binding);assert.equal(pending.status,200);assert.equal(pending.body.reason,'pending');
f.rows.set(`${f.root}/organizations/org/catalogLifecycle/sub`,{schema:1,state:'active-fake',revision:1,until:9000});
const activeFake=await call(binding);assert.notEqual(activeFake.status,200);
f.rows.set(`${f.root}/organizations/org/catalogLifecycle/sub`,{schema:1,state:'canceled',revision:2,until:9000});
const canceled=await call(binding);assert.equal(canceled.status,200);assert.equal(canceled.body.reason,'canceled');
const wrongShop=await call({...binding,organization:'other'});assert.notEqual(wrongShop.status,200);
revoked=true;
const revokedSession=await call(binding);assert.equal(revokedSession.status,401);
const sourceCommit=execFileSync('git',['-C',resolve(repo),'rev-parse','HEAD'],{encoding:'utf8'}).trim();
writeFileSync(new URL('./cloud_native_status_fixture.json',import.meta.url),JSON.stringify({sourceCommit,identityBoundary:"NativeAccountsBoundary (fake introspection; no live authentication)",binding,plans,accepted,pending,canceled,activeFake,wrongShop,revokedSession},null,2)+'\n');
console.log(`Exported ${product} native pending/canceled fixture; fake active denied. No live calls.`);
