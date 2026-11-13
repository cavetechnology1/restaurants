// Local demo-project bridge for a POS integration test. Never connects to live Firebase.
const http=require('node:http'),path=require('node:path');
const funcs=process.env.CAVE_SHOPS_FUNCTIONS_DIR;
if(!funcs || !/^(127\.0\.0\.1|localhost):\d+$/.test(process.env.FIRESTORE_EMULATOR_HOST||'')) throw new Error('LOCAL_EMULATOR_REQUIRED');
const shopsRequire=require('node:module').createRequire(path.join(funcs,'package.json'));
const {initializeApp}=shopsRequire('firebase-admin/app');
const {getFirestore}=shopsRequire('firebase-admin/firestore');
initializeApp({projectId:'demo-cave-discount-tests'});const db=getFirestore();
const {createCapacityOrder}=require(path.join(funcs,'capacity/orderCapacity'));
const {recordOrderPayment}=require(path.join(funcs,'orders/recordOrderPayment'));
function plain(v){if(v?.toDate instanceof Function)return v.toDate().toISOString();if(Array.isArray(v))return v.map(plain);if(v&&typeof v==='object')return Object.fromEntries(Object.entries(v).map(([k,x])=>[k,plain(x)]));return v;}
(async()=>{
 const shop='demo-wire-shop',owner='demo-wire-owner';
 await db.doc('shops/'+shop).set({ownerId:owner,adminIds:[owner],currencyConfig:{baseCurrency:'USD'},stockTrackingEnabled:false});
 await db.doc('products/demo-wire-product').set({shopId:shop,name:'Synthetic',price:10});
 await db.doc('customers/demo-wire-customer').set({shopId:shop,name:'Synthetic customer',balance:0,totalSpent:0,totalOrders:0});
 const server=http.createServer(async(req,res)=>{try{
   const chunks=[];for await(const chunk of req)chunks.push(chunk);const body=chunks.length?JSON.parse(Buffer.concat(chunks).toString()):{};
   let result;
   if(req.url==='/call') {const fn=body.name==='createCapacityOrder'?createCapacityOrder:body.name==='recordOrderPayment'?recordOrderPayment:null;if(!fn)throw Error('invalid function');result=await fn.run({auth:{uid:owner,token:{}},data:body.data});}
   else if(req.url==='/read') {const snap=await db.doc('orders/'+body.orderId).get();result=snap.exists?plain(snap.data()):null;}
   else throw Error('invalid path');
   res.setHeader('content-type','application/json');res.end(JSON.stringify({result}));
 } catch(e){res.statusCode=400;res.end(JSON.stringify({error:{message:e.message,code:e.code}}));}});
 server.listen(0,'127.0.0.1',()=>process.stdout.write(String(server.address().port)+'\n'));
})().catch(e=>{process.stderr.write(e.stack);process.exit(1)});
