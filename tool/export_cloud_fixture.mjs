import { resolve } from 'node:path';
import { pathToFileURL } from 'node:url';
if (!process.argv[2]) throw new Error('Pass the local Cave Cloud repository path');
const base = pathToFileURL(resolve(process.argv[2]) + '/');
const {Cloud,MemoryStore,emptyState} = await import(new URL('src/cloud.ts', base));
const {ProductAccessService} = await import(new URL('src/product-access.ts', base));
import {writeFileSync} from 'node:fs';
for(const product of ['restaurants']){
 const state=emptyState(); state.admins=['admin']; const store=new MemoryStore(state); const cloud=new Cloud(store,()=>1000000);
 cloud.createOrganization({subject:'owner'},'org','org','Fictional');
 cloud.publishPlan({subject:'admin'},'plan',{id:'plan',product,version:1,price:{amount:0,currency:'USD',exponent:2},features:['reports']});
 cloud.startSubscription({subject:'owner'},'sub',{id:'sub',organization:'org',instance:'till',planId:'plan',planVersion:1});
 cloud.confirmFakePayment({subject:'admin'},'fake',{subscription:'sub',expectedRevision:0,until:2000000,paid:{amount:0,currency:'USD',exponent:2}});
 const service=new ProductAccessService({read:async()=>({version:'fixture',state:store.read()})},{actor:async()=>({subject:'owner'})},()=>1000000);
 const result=await service.entitlement('fake-owner',{subscription:'sub',organization:'org',product,instance:'till'});
 writeFileSync(new URL('./cloud_product_access_fixture.json', import.meta.url),JSON.stringify(result,null,2)+'\n');
}
