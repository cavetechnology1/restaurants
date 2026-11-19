/** Owned loopback pairing harness. Actual Cloud source + emulator persistence;
 * Accounts and Whish replies are synthetic, never provider/payment evidence. */
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {createInterface} from 'node:readline';
import {createRequire} from 'node:module';
import {readFileSync} from 'node:fs';
import {resolve,isAbsolute} from 'node:path';
import {pathToFileURL} from 'node:url';
import {execFileSync} from 'node:child_process';
import {createHash,randomUUID} from 'node:crypto';

const cloud=process.argv[2],primaryProduct=process.argv[3],sdk=process.env.CLOUD_TEST_ADMIN_SDK,host=process.env.CLOUD_TEST_FIRESTORE_HOST;
if(!['pos','restaurants'].includes(primaryProduct))throw Error('explicit_pairing_product_required');
const foreignProduct=primaryProduct==='pos'?'restaurants':'pos';
if(!cloud||!isAbsolute(cloud)||!sdk||!isAbsolute(sdk)||host!=='127.0.0.1:8799')throw Error('explicit_cloud_source_sdk_and_loopback_required');
const manifest=JSON.parse(readFileSync(resolve(sdk,'package.json'),'utf8'));
if(manifest.name!=='firebase-admin'||manifest.version!=='13.10.0')throw Error('reviewed_installed_sdk_required');
const sourceCommit=execFileSync('git',['-C',cloud,'rev-parse','HEAD'],{encoding:'utf8'}).trim();
const tracked=['src/native-catalog-application.ts','src/native-workspace.ts','src/native-commercial-commands.ts','src/product-catalog.ts','src/subscription-management.ts','src/paid-purchase-retention.ts','src/payment-management.ts','src/payment-settlement.ts','adapters/native-runtime.mjs','adapters/commercial-service-factory.mjs','adapters/commercial-runtime.mjs','adapters/whish-provider.mjs','adapters/whish-settlement-verifier.mjs','adapters/native-functions.mjs','functions/native-entry.mjs','adapters/commercial-release-runtime.mjs','adapters/commercial-release-config.mjs','adapters/commercial-admission.mjs','test/fixtures/commercial-release-fixture.ts'];
const digest=()=>createHash('sha256').update(JSON.stringify(tracked.map(name=>[name,createHash('sha256').update(readFileSync(resolve(cloud,name))).digest('hex')]))).digest('hex');
const sourceDigest=digest();
const sourceWorktreeClean=execFileSync('git',['-C',cloud,'status','--porcelain','--untracked-files=normal'],{encoding:'utf8'}).trim()==='';
if(!sourceWorktreeClean)throw Error('clean_cloud_source_required_'+sourceCommit+'_'+sourceDigest);
const load=path=>import(pathToFileURL(resolve(cloud,path)).href);
const [{createCommercialReleaseRuntime},{commercialTargetBinding},{createNativeExport},{whishCredentialBinding},{ProductCatalog},{BillingPolicies}]=await Promise.all([
 load('adapters/commercial-release-runtime.mjs'),load('adapters/commercial-release-config.mjs'),load('functions/native-entry.mjs'),load('adapters/whish-provider.mjs'),load('src/product-catalog.ts'),load('src/billing-policy.ts'),
]);
process.env.FIRESTORE_EMULATOR_HOST=host;
const require=createRequire(resolve(sdk,'package.json')),{Firestore}=require('firebase-admin/firestore');
const database=new Firestore({projectId:'cave-cloud-34d0f',host,ssl:false});
const namespace='cloud_tenant_sets/commercial_qualification_20261119_'+randomUUID().replaceAll('-','').slice(0,16);
const target={schema:1,project:'cave-cloud-34d0f',database:'(default)',namespace,publicOrigin:'https://cloud.cave.technology',accountsOrigin:'https://accounts.cave.technology',accountsAudience:'https://api-lxyx45ck5a-uc.a.run.app',protocol:'cave-cloud-commercial-v1'};
const targetBinding=commercialTargetBinding(target);
let sdkLoads=0;
let now=Date.UTC(2026,0,31,10),revoked=false,loseAction=null,unknownNext=false,creates=0,lookups=0;
const actions=[],externalStatuses=new Map(),created=new Set();
const tokens={owner:'o'.repeat(43),viewer:'v'.repeat(43),outsider:'f'.repeat(43),admin:'a'.repeat(43)};
const identity={actor:async auth=>{if(!Object.hasOwn(tokens,auth))throw Error('unauthenticated');return{subject:auth};}};
await database.runTransaction(async tx=>{
 tx.create(database.doc(namespace+'/authorities/current'),{schema:1,admins:['admin']});
 tx.create(database.doc(namespace+'/organizations/org'),{schema:2,organization:'org',name:'Synthetic pairing organization',revision:0,members:{owner:'owner',viewer:'viewer'},invitations:{}});
 tx.create(database.doc(namespace+'/organizations/foreign'),{schema:2,organization:'foreign',name:'Other synthetic organization',revision:0,members:{outsider:'owner'},invitations:{}});
});
const catalog=new ProductCatalog(database,identity,namespace,{indexSubscriptions:true}),policies=new BillingPolicies({sdk:database,identity,namespace});
for(const product of ['pos','restaurants']){
 await catalog.publish('admin',{expectedRevision:0,release:{product,name:'Synthetic '+product,revision:1,capabilities:[{id:'online_reports',kind:'feature',unit:null},{id:'cloud_installations',kind:'quantity',unit:'installation'}],plans:[{id:'standard',name:'Synthetic Standard',audience:{kind:'public'},price:{amount:1234,currency:'USD',exponent:2},billing:'monthly',features:['online_reports'],limits:{cloud_installations:2}}]}});
 await policies.save('admin',{acknowledged:true,expectedRevision:0,policy:{product,revision:1,checkoutMinutes:30,oneTimeDays:null}});
}
const merchant='pairing_'+randomUUID().replaceAll('-',''),environment='production';
const credentials={channel:'synthetic-pairing-channel',secret:'synthetic-pairing-secret',websiteUrl:'cloud.cave.technology'};
const contract={schema:1,provider:'whish',environment,merchant,revision:'synthetic_pairing_contract',credentialBinding:whishCredentialBinding({environment,merchant,...credentials}),authentication:'merchant-channel-secret-over-https',creationBinding:'accepted-exact-request',referenceBinding:'immutable-merchant-external-id-currency',settledMeaning:'successful-collection-is-settled',currencyExponents:{USD:2}};
const contractRef=database.doc(namespace+'/whishMerchantContracts/'+merchant);
await contractRef.create(contract);
const releaseConfig={schema:1,enabled:true,profile:'qualification',target,targetBinding,
 initialScope:{organization:'org',product:primaryProduct},
 admission:{policyId:'fictional_pairing_v1',windowMs:60000,principalLimit:500,operationLimit:250,globalLimit:10000,maxOutstanding:4},
 provider:{enabled:true,environment,merchant,credentialsVersion:'projects/cave-cloud-34d0f/secrets/fictional_pairing/versions/1',websiteUrl:credentials.websiteUrl,credentialBinding:contract.credentialBinding,merchantContractDocument:'whishMerchantContracts/'+merchant,currencyExponents:{USD:2},checkoutOrigins:['https://pay.whish.money'],callbacks:{successCallbackUrl:target.publicOrigin+'/payments/whish/callback/success',failureCallbackUrl:target.publicOrigin+'/payments/whish/callback/failure',successRedirectUrl:target.publicOrigin+'/payments/whish/return/success',failureRedirectUrl:target.publicOrigin+'/payments/whish/return/failure'}}};
const releaseBinding=createCommercialReleaseRuntime({config:releaseConfig,clock:()=>now,assertConfiguration:()=>true,credentials:async()=>credentials,providerFetch:async(url,options)=>{
 assert.equal(options.method,'POST');assert.equal(options.headers.channel,credentials.channel);assert.equal(options.headers.secret,credentials.secret);
 const body=JSON.parse(options.body),external=String(body.externalId);
 if(url==='https://api.whish.money/itel-service/api/payment/whish'){
  creates++;assert.equal(created.has(external),false,'duplicate provider dispatch');created.add(external);externalStatuses.set(external,'pending');
  if(unknownNext){unknownNext=false;throw Error('synthetic_provider_reply_lost');}
  return Response.json({status:true,data:{collectUrl:'https://pay.whish.money/checkout/synthetic_'+external}});
 }
 assert.equal(url,'https://api.whish.money/itel-service/api/payment/collect/status');lookups++;
 return Response.json({status:created.has(external),data:{collectStatus:externalStatuses.get(external)??'pending'}});
}});
const factory=args=>releaseBinding.commercial.createServices(args);
const global=factory({database,identity,namespace,clock:()=>now});
for(const [organization,actor,instance,subscription,order,product]of[
 ['org','owner','other_install','other_subscription','other_order',primaryProduct],
 ['foreign','outsider','foreign_install','foreign_subscription','foreign_order',primaryProduct],
 ['org','owner','other_product_install','other_product_subscription','other_product_order',foreignProduct],
]){
 await catalog.accept(actor,{organization,product,instance,subscription,plan:'standard',revision:1});
 await global.payments.prepare(actor,{organization,subscription,order,acknowledged:true});
}
// Only the SDK/emulator is real. Workload token creation, Accounts grant
// introspection and provider replies are injected fictional dependencies.
const sdkAdapter={initializeApp:options=>({options}),applicationDefault:()=>({fictional:true}),getFirestore:()=>database,
 GoogleAuth:class{async getIdTokenClient(audience){assert.equal(audience,target.accountsAudience);return{idTokenProvider:{fetchIdToken:async()=> 'synthetic.workload.token'}};}}};
const native=createNativeExport({releaseBinding,onRequest:(_options,handler)=>handler,loadSdk:async()=>{sdkLoads++;return sdkAdapter;},clock:()=>now,
 environment:{CAVE_CLOUD_NATIVE_ENABLED:'true',K_SERVICE:'cloudnative',K_REVISION:'fictional-pairing'},
 fetch:async(url,options)=>{
  assert.equal(url,target.accountsOrigin+'/api/internal/native-cloud/session-admission-v1');assert.equal(options.headers.Authorization,'Bearer synthetic.workload.token');
  const input=JSON.parse(options.body),subject=Object.keys(tokens).find(key=>tokens[key]===input.token);
  const product=input.clientId==='cave-pos-native'?'pos':input.clientId==='cave-restaurants-native'?'restaurants':null;
  assert(product);assert.equal(input.audience,target.publicOrigin,'native grant uses public Cloud origin, never managed backchannel receiver');
  const active=!revoked&&Boolean(subject)&&product===primaryProduct;
  return Response.json({active,issuer:target.accountsOrigin,audience:input.audience,clientId:input.clientId,checkedAt:now,requestNonce:input.requestNonce,tokenDigest:createHash('sha256').update(input.token).digest('hex'),...(active?{product,subject,session:'s'.repeat(43),issuedAt:now,expiresAt:now+60000}:{})});
 }});
// Any missing injected transport is forbidden; Firestore uses the explicitly
// configured local SDK/gRPC channel, not global fetch.
globalThis.fetch=async()=>{throw Error('external_network_forbidden');};
// Owned loopback bridge preserves the raw native path/body/headers. Host is
// replaced by the explicit trusted test origin, never forwarded client metadata.
const server=createServer({maxHeaderSize:16384},async(req,res)=>{
 try{
  const chunks=[];let size=0;
  for await(const chunk of req){size+=chunk.length;if(size>16384)throw Error('test_body_bound');chunks.push(chunk);}
  const rawBody=Buffer.concat(chunks),rawHeaders=[...req.rawHeaders];
  for(let i=0;i<rawHeaders.length;i+=2)if(rawHeaders[i].toLowerCase()==='host')rawHeaders[i+1]=new URL(target.publicOrigin).host;
  let command;try{command=JSON.parse(rawBody.toString('utf8'));}catch{}
  if(command?.action)actions.push({action:command.action,product:command.product,organization:command.organization,instance:command.instance,order:command.order??null});
  const result={statusCode:0,headers:{},body:null,setHeader(name,value){this.headers[name.toLowerCase()]=value;},end(body){this.body=body;}};
  await native({method:req.method,url:req.url,originalUrl:req.url,rawBody,rawHeaders},result);
  if(result.statusCode===200&&command?.action===loseAction){loseAction=null;result.statusCode=503;result.body=JSON.stringify({error:'synthetic_reply_lost',retrySameKey:true});}
  res.statusCode=result.statusCode;
  for(const[name,value]of Object.entries(result.headers))res.setHeader(name,value);
  res.end(result.body);
 }catch{res.statusCode=500;res.setHeader('content-type','application/json');res.end('{"error":"pairing_fixture_failure"}');}
});
await new Promise((resolve,reject)=>{server.once('error',reject);server.listen(0,'127.0.0.1',resolve);});
const port=server.address().port;
const lines=createInterface({input:process.stdin});
let tail=Promise.resolve(),closing=false;
async function control(c){
 switch(c.op){
  case'lose':if(!['payment.prepare','payment.prepareRenewal','payment.checkout','subscription.mutate'].includes(c.action))throw Error('invalid_control');loseAction=c.action;return{};
  case'unknownNext':unknownNext=true;return{};
  case'provider':{
   if(!['pending','success','failed'].includes(c.status)||!/^[-A-Za-z0-9_]{1,80}$/.test(c.order))throw Error('invalid_control');
   const record=(await database.doc(namespace+'/whishProviderCheckouts/'+c.order).get()).data();if(!record)throw Error('missing_checkout');externalStatuses.set(record.intent.externalId,c.status);return{};
  }
  case'advance':if(!Number.isSafeInteger(c.now)||c.now<now||c.now>Date.UTC(2026,11,1))throw Error('invalid_control');now=c.now;return{now};
  case'role':if(!['owner','viewer'].includes(c.role))throw Error('invalid_control');await database.doc(namespace+'/organizations/org').update({'members.owner':c.role});return{};
  case'revoke':revoked=true;return{};
  case'stats':return{sdkLoads,rejectedTargetOrganizationExists:(await database.doc(namespace+'/organizations/rejected_target_org').get()).exists,creates,lookups,actions,orders:(await database.collection(namespace+'/paidPurchaseOrders').get()).size,receipts:(await database.collection(namespace+'/paidVerifiedReceipts').get()).size};
  case'shutdown':assert.equal(digest(),sourceDigest,'Cloud source changed during pairing');assert.equal(execFileSync('git',['-C',cloud,'rev-parse','HEAD'],{encoding:'utf8'}).trim(),sourceCommit);assert.equal(execFileSync('git',['-C',cloud,'status','--porcelain','--untracked-files=normal'],{encoding:'utf8'}).trim(),'');closing=true;server.closeAllConnections();await new Promise(resolve=>server.close(resolve));await database.terminate();lines.close();return{sourceCommit,sourceDigest,sourceWorktreeClean};
  default:throw Error('invalid_control');
 }
}
lines.on('line',line=>{tail=tail.then(async()=>{let c;try{if(line.length>8192)throw Error('invalid_control');c=JSON.parse(line);const result=await control(c);process.stdout.write(JSON.stringify({id:c.id,result})+'\n');if(closing)process.exitCode=0;}catch(error){process.stdout.write(JSON.stringify({id:c?.id??null,error:error.message})+'\n');}});});
process.stdout.write(JSON.stringify({type:'ready',port,sourceCommit,sourceDigest,sourceWorktreeClean,now,namespace,tokens,target,targetBinding,qualifiedNativeExport:true,scope:{organization:'org',product:primaryProduct,instance:'primary_install'}})+'\n');
process.on('SIGTERM',async()=>{server.closeAllConnections();server.close();await database.terminate();process.exit(0);});
