// Synthetic Accounts core/HTTP contract export. No live network, credentials or SDK.
import {resolve} from 'node:path';
import {createRequire} from 'node:module';
import {mkdtempSync,writeFileSync,rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {pathToFileURL} from 'node:url';
import {execFileSync} from 'node:child_process';
const [repo,product]=process.argv.slice(2);
if(!repo || !['pos','restaurants'].includes(product)) throw Error('Pass clean Accounts checkout and product');
if(execFileSync('git',['-C',repo,'status','--porcelain'],{encoding:'utf8'}).trim()) throw Error('Source must be clean');
const commit=execFileSync('git',['-C',repo,'rev-parse','HEAD'],{encoding:'utf8'}).trim();
const require=createRequire(resolve(repo,'package.json'));
const dir=mkdtempSync(resolve(tmpdir(),'native-accounts-fixture-'));
try {
 const output=resolve(dir,'fixture.cjs');
 await require('esbuild').build({stdin:{contents:`
 import {createHash} from 'node:crypto';
 import {MemoryStore} from './server/store';
 import {createNativeCloudSession} from './server/native-cloud-session';
 import {createNativeCloudHttp} from './server/native-cloud-http';
 export async function run(product) {
  const store=new MemoryStore(),clientId='cave-'+product+'-native',session='s'.repeat(43);
  await store.set('nativeCloudSessionClients/'+clientId,{clientId,product,audience:'https://cloud.cave.technology',enabled:true,accountsOnly:true,allowedSubjects:['fake-owner']});
  const core=createNativeCloudSession({store,clock:()=>1000,enabled:()=>true,authenticateConsumer:async()=>{},central:{authenticate:async()=>({subject:'fake-owner',session,epoch:1,authTime:100,identityCreatedAt:100,expiresAt:5000}),observe:async()=>'synthetic',check:async()=>{}}});
  const http=createNativeCloudHttp(core,async()=>{});
  const call=(name,body)=>http({method:'POST',path:'/native/cloud/session-'+name+'-v1',contentType:'application/json',body});
  const redirectUri='http://127.0.0.1:54321/auth/cave/callback',state='S'.repeat(43),verifier='V'.repeat(43);
  const launch=await call('launch',{clientId,redirectUri,state,challenge:createHash('sha256').update(verifier).digest('base64url')});
  const consent=await core.approve('fake-central',{launchId:launch.body.launchId,session,consentVersion:'cloud-native-session-v1',acknowledged:true});
  const redeem=await call('redeem',{clientId,redirectUri,verifier,code:new URL(consent.redirectUri).searchParams.get('code')});
  const revoke=await call('revoke',{clientId,token:redeem.body.token});
  if([launch,redeem,revoke].some(r=>r.status!==200)) throw Error('Fixture flow failed');
  return {launch,redeem,revoke};
 }`,resolveDir:resolve(repo),loader:'ts'},bundle:true,platform:'node',format:'cjs',outfile:output});
 const {run}=await import(pathToFileURL(output));
 const responses=await run(product);
 writeFileSync(new URL('./accounts_native_fixture.json',import.meta.url),JSON.stringify({sourceCommit:commit,evidence:'Actual Accounts core and HTTP adapter; synthetic in-memory identity only',product,...responses},null,2)+'\n');
 console.log('Exported synthetic Accounts '+product+' contract from '+commit);
} finally {rmSync(dir,{recursive:true,force:true});}
