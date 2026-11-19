#!/usr/bin/env python3
"""Mechanical extraction evidence, not permission to enable legacy Shops.

Reads the immutable 55f3c15 baseline from local git. Compares actual method
bodies, all eleven parts, the exact SQLite helper, every expectation and test
title expression in all twelve families, then audits normal runtime imports and
construction. No test is skipped/selected by this tool; the 136-case inventory
is historical diagnostic evidence. Normalizations are explicitly bounded below.
Run: python3 tool/verify_legacy_protocol_extraction.py --report /tmp/proof.json
"""
from pathlib import Path
import subprocess,re,json,hashlib,difflib
repo=Path(__file__).resolve().parents[1]
import argparse
parser=argparse.ArgumentParser(description='Verify the bounded retained-protocol extraction against its exact historical baseline.')
parser.add_argument('--report',type=Path)
args=parser.parse_args()
def old(name):return subprocess.check_output(['git','show','55f3c15:'+name],cwd=repo,text=True)
token=re.compile(r'''//[^\n]*|/\*[\s\S]*?\*/|r?\"\"\"[\s\S]*?\"\"\"|r?\x27\x27\x27[\s\S]*?\x27\x27\x27|r?\"(?:\\.|[^\"\\])*\"|r?\x27(?:\\.|[^\x27\\])*\x27|[A-Za-z_$][A-Za-z0-9_$]*|\d+(?:\.\d+)?|=>|==|!=|&&|\|\||\?\?|\?\.|\+\+|--|[^\s]''')
def tokens(s):return [m.group(0) for m in token.finditer(s)if not m.group(0).startswith(('//','/*'))]
# These are source-composition normalizations, each restricted to its exact
# original method. No financial branch, comparison, receipt or assertion is
# removed. Commas immediately before a closing delimiter are formatter trivia.
GUARDED_RETURNS={'isSyncEnabled':'false','isPosSyncEnabled':'false',
 'getLinkedEmail':'null','getLinkedShopName':'null','_getValidToken':'null'}
HTTP_METHODS={'_get','_post','_patch','_delete','_downloadImageToFile'}
def normal(s,method=None):
 if method in GUARDED_RETURNS:
  result=GUARDED_RETURNS[method]
  s=re.sub(r'if\s*\(!PosProductBoundary\.legacyShopsEnabled\)\s*return\s+'+result+r';','',s)
 if method=='_send':
  s=re.sub(r"if\s*\(!PosProductBoundary\.legacyShopsEnabled\)\s*\{\s*throw StateError\('LEGACY_SHOPS_INTEGRATION_DISABLED'\);\s*\}",'',s)
 if method in {'fetchCanonicalAccountProfile','signInWithAccounts'}:
  s=s.replace('!PosProductBoundary.legacyShopsEnabled ||','')
 if method in HTTP_METHODS:
  s=re.sub(r'ApiRoute\.route\((url|imageUri)\)',r'\1',s)
  for verb in ['get','post','patch','delete']:s=s.replace('_transport.'+verb,'http.'+verb)
 if method=='verifySyncClock':s=s.replace('_transport.verifyClock()','TrustedClock.instance.verifyOnline()')
 s=s.replace('${LegacyShopsProtocol.','${CloudSyncService.')
 ts=tokens(s)
 ts=['CloudSyncService'if v=='LegacyShopsProtocol'else v for v in ts]
 return [v for i,v in enumerate(ts)if not(v==','and i+1<len(ts)and ts[i+1]in (')',']','}'))]

def methods(s):
 result={}
 # Scan each apparent method name followed by balanced parameter parentheses;
 # ignore local declarations by the exact two-space class indentation.
 for m in re.finditer(r'^  (?:static )?(?:Future<[\s\S]*?>|[A-Za-z_][^\n;={]*?)\s+([A-Za-z_]\w*)\(',s,re.M):
  name=m[1];start=m.end()-1;ts=token.finditer(s,start);depth=0;end=None
  for t in ts:
   v=t.group(0)
   if v.startswith(('//','/*')):continue
   if v=='(':depth+=1
   elif v==')':
    depth-=1
    if depth==0:end=t.end();break
  if end is None:continue
  tail=s[end:];bm=re.match(r'\s*(?:async\*?\s*)?(\{|=>)',tail)
  if not bm:continue
  bstart=end+bm.start(1);brace=0;paren=0;stop=None
  for t in token.finditer(s,bstart):
   v=t.group(0)
   if v.startswith(('//','/*')):continue
   if v=='{':brace+=1
   elif v=='}':
    brace-=1
    if bm[1]=='{' and brace==0:stop=t.end();break
   elif v=='(':paren+=1
   elif v==')':paren-=1
   elif v==';'and bm[1]=='=>'and brace==0 and paren==0:stop=t.end();break
  if stop:result[name]=s[bstart:stop]
 return result
main='lib/core/services/cloud_sync_service.dart';before=methods(old(main));after=methods((repo/'lib/core/services/legacy_shops_protocol.dart').read_text())
renames={'fetchCanonicalAccountProfile':'_readCanonicalAccountProfile','signInWithAccounts':'_signInStoredAccounts','_getValidToken':'_storedSessionToken'}
proof=[];fail=[]
for name,body in before.items():
 other=after.get(renames.get(name,name))
 if other is None:fail.append((name,'missing'));continue
 a,b=normal(body,name),normal(other,name)
 if a!=b:fail.append((name,'\n'.join(difflib.unified_diff([' '.join(a)],[' '.join(b)]))))
 else:proof.append({'method':name,'normalized_sha256':hashlib.sha256(' '.join(a).encode()).hexdigest()})
# Exact transaction is moved, not reimplemented behind a duplicate fake.
old_part=old('lib/core/services/cloud_sync_orders_reconciliation.dart')
old_ack=old_part[old_part.index('  Future<bool> _ackCatalogSnapshot('):old_part.index('\n\n  /// A cloud ID identifies')]
helper=(repo/'lib/core/services/catalog_snapshot_acknowledger.dart').read_text()
old_body=old_ack[old_ack.index('=>'):].replace('_db.db.transaction','database.transaction')
new_body=helper[helper.index('=>'):]
if normal(old_body)!=normal(new_body):fail.append(('catalog_snapshot_acknowledger','extracted transaction changed'))
parts=re.findall(r"part '([^']+)';",old(main))
partproof=[]
for name in parts:
 path='lib/core/services/'+name;a=old(path).replace("part of 'cloud_sync_service.dart';",'');b=(repo/path).read_text().replace("part of 'legacy_shops_protocol.dart';",'')
 if name=='cloud_sync_orders_reconciliation.dart':
  pattern=r'  Future<bool> _ackCatalogSnapshot\([\s\S]*?\n\n  /// A cloud ID identifies'
  a=re.sub(pattern,'  /// A cloud ID identifies',a);b=re.sub(pattern,'  /// A cloud ID identifies',b)
 if normal(a)!=normal(b):fail.append((name,'part changed beyond approved class/library/ACK move'))
 else:partproof.append({'part':name,'normalized_sha256':hashlib.sha256(' '.join(normal(a)).encode()).hexdigest()})
inventory=json.loads(old('docs/legacy-baseline-failure-applicability-20261118.json'))
assertions=[]
def expects(s):
 ts=tokens(s);out=[];i=0
 while i<len(ts)-1:
  if ts[i]in ('expect','expectLater')and ts[i+1]=='(':
   start=i;depth=0;i+=1
   while i<len(ts):
    if ts[i]=='(':depth+=1
    elif ts[i]==')':
     depth-=1
     if depth==0:
      chunk=ts[start:i+1];out.append([v for k,v in enumerate(chunk)if not(v==','and k+1<len(chunk)and chunk[k+1]in (')',']','}'))]);break
    i+=1
  i+=1
 return out
for suite in sorted({x['suite']for x in inventory['failures']}):
 a=old(suite);b=(repo/suite).read_text()
 # This preserves construction semantics and actual mocked secure namespace.
 b=b.replace('IsolatedLegacyShopsProtocol','CloudSyncService').replace('seedLegacySecrets','FlutterSecureStorage.setMockInitialValues')
 if suite.endswith('api_route_test.dart'):
  # Endpoint fixture restoration reviewed separately; no count/name/assertion
  # deletion is permitted. Routing operations and matchers stay the same.
  b=b.replace('route.route','ApiRoute.route').replace('route.check','ApiRoute.check').replace('route.load','ApiRoute.load').replace('route.viaProxy','ApiRoute.viaProxy')
  replacements={
   'https://proxy.example.test/firestore/v1/projects/test/databases/(default)/documents:commit':'https://disabled.invalid)/documents:commit',
   'https://firestore.googleapis.com/v1/projects/test/databases/(default)/documents:commit':'https://disabled.invalid)/documents:commit',
   'https://proxy.example.test/identitytoolkit/v1/accounts:signInWithPassword?key=K':'https://disabled.invalid',
   'https://proxy.example.test/securetoken/v1/token?key=K':'https://disabled.invalid',
  }
  for x,y in replacements.items():b=b.replace(x,y)
 ea,eb=expects(a),expects(b)
 if ea!=eb:
  fail.append((suite,'business expectation token sequences changed'))

 else:assertions.append({'suite':suite,'expectations':len(ea),'normalized_sha256':hashlib.sha256(json.dumps(ea).encode()).hexdigest()})
# Test declarations (including parameterized title expressions) stay present.
def testnames(s):
 ts=tokens(s);out=[]
 for i in range(len(ts)-1):
  if ts[i]!='test' or ts[i+1]!='(':continue
  j=i+2;depth=0;name=[]
  while j<len(ts):
   v=ts[j]
   if v==','and depth==0:break
   if v in ('(', '[', '{'):depth+=1
   elif v in (')',']','}'):depth-=1
   name.append(v);j+=1
  out.append(name)
 return out
for suite in sorted({x['suite']for x in inventory['failures']}):
 a=old(suite);b=(repo/suite).read_text()
 if testnames(a)!=testnames(b):fail.append((suite,'test declaration/title expression changed'))
 if tokens(a).count('skip')!=tokens(b).count('skip'):fail.append((suite,'skip configuration changed'))
if len(inventory['failures'])!=136:fail.append(('inventory','historical roster changed'))
# The historical record stays historical; this verifier is not a test runner or
# an exclusion manifest. Normal runtime construction remains permanently closed.
facade=(repo/'lib/core/services/cloud_sync_service.dart').read_text()
if 'super.authority' in facade or 'super.transport' in facade or facade.count('authority: const ClosedLegacyShopsAuthority()')!=1 or facade.count('transport: const ClosedLegacyShopsTransport()')!=1:fail.append(('facade','private denial ports changed'))
boundary=(repo/'lib/core/services/pos_product_boundary.dart').read_text()
if not re.search(r'static const legacyShopsEnabled\s*=\s*false;',boundary):fail.append(('facade','literal false boundary changed'))
route=(repo/'lib/core/services/api_route.dart').read_text().replace("export 'legacy_shops_route.dart';",'')
if tokens(route)!=tokens(old('lib/core/services/api_route.dart')):fail.append(('api_route','normal routing behavior changed'))
allowed={'legacy_shops_protocol.dart','legacy_shops_ports.dart','legacy_shops_route.dart'}
construction_audit=[];imports=[]
for path in (repo/'lib').rglob('*.dart'):
 code=path.read_text();relative=str(path.relative_to(repo))
 if re.search(r"import ['\"][^'\"]*legacy_shops_protocol\.dart['\"]",code):
  imports.append(relative)
  if path.name not in {'cloud_sync_service.dart','cloud_operational_port.dart'}:fail.append((relative,'unexpected direct retained-protocol import'))
 if path.name in allowed:continue
 if re.search(r'\b(?:LegacyShopsProtocol|StoredLegacyShopsAuthority|InjectedLegacyShopsTransport|LegacyShopsRoute)\s*\(',code):
  construction_audit.append(relative);fail.append((relative,'normal source constructs an enabled retained adapter'))

print('Compared',len(before),'main methods,',len(parts),'parts,',len(assertions),'test expectation sets')
for name,why in fail:print('DIFFERENCE',name,why[:1800])
report={'baseline':'55f3c154459ede3e53f289f528f6c5e0eabe87ae','main_methods':proof,'parts':partproof,'expectations':assertions,'roster':[(x['suite'],x['test_name'])for x in inventory['failures']],'direct_imports':imports,'unexpected_constructions':construction_audit,'normalizations':{'guarded_returns':GUARDED_RETURNS,'disabled_send_guard':'_send only','fixed_boundary_prefix':['fetchCanonicalAccountProfile','signInWithAccounts'],'http_dispatch':sorted(HTTP_METHODS),'clock_dispatch':'verifySyncClock only','formatting':'comments/whitespace/trailing commas; exact identifier relocation','route_fixtures':'four explicit sanitized endpoint replacements, no matcher/count changes'},'differences':fail}
if args.report:args.report.write_text(json.dumps(report,indent=2))
raise SystemExit(bool(fail))
