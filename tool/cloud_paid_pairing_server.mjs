/** Actual qualified Cloud v3 export + explicit local SDK/emulator. All Accounts,
 * Whish/KMS replies and plan data are fictional. No OS custody qualification. */
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {createInterface} from 'node:readline';
import {createRequire} from 'node:module';
import {readFileSync,readdirSync} from 'node:fs';
import {resolve,isAbsolute} from 'node:path';
import {pathToFileURL} from 'node:url';
import {execFileSync} from 'node:child_process';
import {createHash,randomUUID} from 'node:crypto';
const cloud=process.argv[2],product=process.argv[3],sdk=process.env.CLOUD_TEST_ADMIN_SDK,host=process.env.CLOUD_TEST_FIRESTORE_HOST;
if(!cloud||!isAbsolute(cloud)||!sdk||!isAbsolute(sdk)||host!=='127.0.0.1:8799'||!['pos','restaurants'].includes(product))throw Error('explicit_cloud_source_sdk_product_and_local8799_required');
assert.equal(process.versions.node,'22.14.0','pinned_node22_14_required');
const packageInfo=JSON.parse(readFileSync(resolve(sdk,'package.json'),'utf8'));
assert.equal(packageInfo.name,'firebase-admin');assert.equal(packageInfo.version,'13.10.0');
const git=(...args)=>execFileSync('git',['-C',cloud,...args],{encoding:'utf8'}).trim();
const sourceCommit=git('rev-parse','HEAD'),sourceStatus=git('status','--porcelain','--untracked-files=normal'),sourceWorktreeClean=sourceStatus==='';
if(process.env.CAVE_CLOUD_PAID_EXPECTED_REVISION&&process.env.CAVE_CLOUD_PAID_EXPECTED_REVISION!==sourceCommit)throw Error('unexpected_cloud_revision');
if(!sourceWorktreeClean&&process.env.CAVE_CLOUD_PAID_PAIRING_ALLOW_DIRTY!=='1')throw Error('clean_cloud_required_for_qualification');
const files=[];
function inventory(dir){for(const item of readdirSync(resolve(cloud,dir),{withFileTypes:true})){const path=dir+'/'+item.name;if(item.isDirectory())inventory(path);else if(item.isFile()&&/\.(ts|mjs|json)$/.test(item.name))files.push(path);}}
for(const root of ['src','adapters','functions','test/fixtures'])inventory(root);
files.push('package.json','package-lock.json','runtime/package.json','runtime/package-lock.json');files.sort();
const digest=()=>createHash('sha256').update(JSON.stringify(files.map(path=>[path,createHash('sha256').update(readFileSync(resolve(cloud,path))).digest('hex')]))).digest('hex');
const sourceDigest=digest();
process.env.FIRESTORE_EMULATOR_HOST=host;
const require=createRequire(resolve(sdk,'package.json')),{Firestore}=require('firebase-admin/firestore');
const rawDatabase=new Firestore({projectId:'cave-cloud-34d0f',host,ssl:false});
let databaseTransactions=0;
const database={projectId:'cave-cloud-34d0f',databaseId:'(default)',doc:path=>rawDatabase.doc(path),runTransaction:fn=>{databaseTransactions++;return rawDatabase.runTransaction(fn);}};
const namespace='cloud_tenant_sets/commercial_qualification_20261119_'+randomUUID().replaceAll('-','').slice(0,16);
const {nativeLicenseReleaseFixture}=await import(pathToFileURL(resolve(cloud,'test/fixtures/native-license-release-fixture.ts')).href);
const fullOffline=process.env.CAVE_TEST_PAID_FULL_OFFLINE==='1';
const fixture=await nativeLicenseReleaseFixture({database,namespace,...(fullOffline?{fullOffline}: {})});
assert.equal((await fixture.bind(product)).statusCode,200);assert.equal((await fixture.bind(product==='pos'?'restaurants':'pos')).statusCode,200);await fixture.settle(product);
assert.equal((await fixture.call('native','owner',{action:'workspace.reconcile',product,organizations:['org'],expectedRevision:null})).statusCode,200);
const actions=[];let lose=null,closed=false;
// All outbound provider/Accounts/KMS transports are injected synthetic functions.
globalThis.fetch=async()=>{throw Error('external_network_forbidden');};
const server=createServer({maxHeaderSize:16384},async(req,res)=>{
 try {
  const chunks=[];let size=0;for await(const chunk of req){size+=chunk.length;if(size>16384)throw Error('test_body_limit');chunks.push(chunk);}
  const rawBody=Buffer.concat(chunks),rawHeaders=[...req.rawHeaders];
  for(let i=0;i<rawHeaders.length;i+=2)if(rawHeaders[i].toLowerCase()==='host')rawHeaders[i+1]=new URL(fixture.config.target.publicOrigin).host;
  let command;try{command=JSON.parse(rawBody.toString('utf8'));}catch{}
  if(command?.action)actions.push({action:command.action,request:command.request??null,product:command.product,instance:command.instance,device:command.device??null});
  const response={statusCode:0,headers:{},body:null,setHeader(k,v){this.headers[k.toLowerCase()]=v;},end(body){this.body=body;}};
  await fixture.nativeHandler({method:req.method,url:req.url,originalUrl:req.url,rawBody,rawHeaders},response);
  if(response.statusCode===200&&command?.action===lose){lose=null;response.statusCode=503;response.body=JSON.stringify({error:'fictional_lost_committed_reply'});}
  res.statusCode=response.statusCode;for(const[k,v]of Object.entries(response.headers))res.setHeader(k,v);res.end(response.body);
 }catch {res.statusCode=500;res.setHeader('content-type','application/json');res.end('{"error":"paid_pairing_fixture_failed"}');}
});
await new Promise((accept,reject)=>{server.once('error',reject);server.listen(0,'127.0.0.1',accept);});
const lines=createInterface({input:process.stdin});let tail=Promise.resolve();
async function control(c){
 switch(c.op){
  case'lose':if(!['license.enroll','license.issue','license.refresh','license.deliver','license.revoke'].includes(c.action))throw Error('invalid_control');lose=c.action;return{};
  case'advance':if(!Number.isSafeInteger(c.now)||c.now<fixture.clock()||c.now>Date.UTC(2027,0,1))throw Error('invalid_clock');fixture.setNow(c.now);return{now:fixture.clock()};
  case'revokeDevice':{
    if(typeof c.device!=='string'||!/^[A-Za-z0-9_-]{43}$/.test(c.device))throw Error('invalid_device');
    const result=await fixture.callLicense('license.revoke',{device:c.device,request:'owned_revoke_'+randomUUID().replaceAll('-',''),expectedRevision:1,acknowledged:true},'owner',product);
    assert.equal(result.statusCode,200);return result.body;
  }
  case'renew':{
    const order='next_'+product;
    const next=await fixture.callLicense('payment.prepareRenewal',{subscription:product+'_paid_sub',previousOrder:'paid_'+product,order,acknowledged:true},'owner',product);
    assert.equal(next.statusCode,200);
    assert.equal((await fixture.callLicense('payment.checkout',{order,acknowledged:true},'owner',product)).statusCode,200);
    assert.equal((await fixture.callLicense('payment.reconcile',{order},'owner',product)).body.paymentState,'settled');
    fixture.setNow(next.body.coverageStart);return {order,now:fixture.clock()};
  }
  case'revokeAccount':fixture.revoke();return{};
  case'stats':{
    const orders=await rawDatabase.collection(namespace+'/paidPurchaseOrders').get();
    const canonical=v=>Array.isArray(v)?v.map(canonical):v&&typeof v==='object'?Object.fromEntries(Object.keys(v).sort().map(k=>[k,canonical(v[k])])):v;
    const purchaseHashes=Object.fromEntries(orders.docs.map(d=>[d.id,createHash('sha256').update(JSON.stringify(canonical(d.data()))).digest('hex')]));
    return{purchaseHashes,purchases:orders.size,databaseTransactions,actions,signs:fixture.signs(),providerCalls:fixture.providerCalls(),issuances:(await rawDatabase.collection(namespace+'/paidNativeLicenseIssuances').get()).size};}
  case'shutdown':{
    assert.equal(git('rev-parse','HEAD'),sourceCommit,'Cloud HEAD changed');assert.equal(git('status','--porcelain','--untracked-files=normal'),sourceStatus,'Cloud worktree changed');assert.equal(digest(),sourceDigest,'Cloud source bytes changed');
    closed=true;server.closeAllConnections();await new Promise(accept=>server.close(accept));await rawDatabase.terminate();lines.close();return{sourceCommit,sourceDigest,sourceWorktreeClean};
  }
  default:throw Error('invalid_control');
 }
}
lines.on('line',line=>{tail=tail.then(async()=>{let c;try{if(line.length>8192)throw Error('control_bound');c=JSON.parse(line);const result=await control(c);process.stdout.write(JSON.stringify({id:c.id,result})+'\n');}catch(error){process.stdout.write(JSON.stringify({id:c?.id??null,error:error.message})+'\n');}});});
process.stdout.write(JSON.stringify({type:'ready',port:server.address().port,fixtureOnly:true,qualifiedNativeExport:true,sourceCommit,sourceDigest,sourceWorktreeClean,sourceStatus,sourceFiles:files.length,nodeVersion:process.versions.node,sdkVersion:packageInfo.version,now:fixture.clock(),namespace,target:fixture.config.target,targetBinding:fixture.config.targetBinding,trust:fixture.trust,tokens:fixture.nativeTokens,scope:fixture.scope(product),order:'paid_'+product})+'\n');
process.on('SIGTERM',async()=>{if(closed)return;server.closeAllConnections();server.close();await rawDatabase.terminate();process.exit(0);});
