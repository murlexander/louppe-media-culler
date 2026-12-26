#!/usr/bin/env python3
"""fill_draft.py <tab id>: puts listing.json and review-notes.txt into the iOS draft in App Store Connect, then reads them back.
Needs a tab signed in to appstoreconnect.apple.com in Executor Browse. It changes only the iOS version that is being
prepared, never the Mac app, and never submits. Run listing.py first."""
import json, os, pathlib, subprocess, sys
here = pathlib.Path(__file__).parent
text = dict(l=json.loads((here / "listing.json").read_text()), n=(here / "review-notes.txt").read_text().strip())
code = """(async()=>{const T=%s;const APP='6820131477';const h={'X-Requested-By':'appstoreconnect.apple.com','Content-Type':'application/json'};
const go=async(p,m='GET',d)=>{const r=await fetch('/iris/v1/'+p,{method:m,credentials:'include',headers:h,body:d&&JSON.stringify({data:d})});if(!r.ok)throw new Error(m+' '+p+' '+r.status+' '+(await r.text()).slice(0,300));return r.status==204?null:r.json()};
try{const vs=(await go('apps/'+APP+'/appStoreVersions?limit=20')).data;const v=vs.filter(x=>x.attributes.platform=='IOS'&&x.attributes.appStoreState=='PREPARE_FOR_SUBMISSION');if(v.length!=1)throw new Error('iOS drafts: '+v.length);
const id=v[0].id;const review=(await go('appStoreVersions/'+id+'/appStoreReviewDetail')).data.id;
for(const m of vs.filter(x=>x.attributes.platform!='IOS'&&x.attributes.appStoreState=='PREPARE_FOR_SUBMISSION'))if((await go('appStoreVersions/'+m.id+'/appStoreReviewDetail')).data?.id==review)throw new Error('review notes are shared with the Mac app');
const list=async()=>(await go('appStoreVersions/'+id+'/appStoreVersionLocalizations?limit=50')).data;const old=await list();const here=old.map(x=>x.attributes.locale).sort().join(),want=Object.keys(T.l).sort().join();if(here!=want)throw new Error('languages: '+here+' / '+want);
await Promise.all(old.map(x=>go('appStoreVersionLocalizations/'+x.id,'PATCH',{type:'appStoreVersionLocalizations',id:x.id,attributes:T.l[x.attributes.locale]})));
await go('appStoreReviewDetails/'+review,'PATCH',{type:'appStoreReviewDetails',id:review,attributes:{notes:T.n}});
const now=await list();const wrong=now.filter(x=>Object.entries(T.l[x.attributes.locale]).some(([k,t])=>x.attributes[k]!=t)).map(x=>x.attributes.locale);const notes=(await go('appStoreVersions/'+id+'/appStoreReviewDetail')).data.attributes.notes==T.n;
return JSON.stringify({version:v[0].attributes.versionString,languages:now.length,wrong,notes})}catch(e){return 'FAILED '+e.message}})()""" % json.dumps(text)
proc = subprocess.Popen([os.path.expanduser("~/.local/bin/executor-browse-mcp")], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
def send(m): proc.stdin.write(json.dumps({"jsonrpc": "2.0", **m}) + "\n"); proc.stdin.flush()
def wait(i):
    for line in proc.stdout:
        try: m = json.loads(line)
        except ValueError: continue
        if m.get("id") == i: return m
    sys.exit("no answer from executor-browse-mcp")
send({"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "fill-draft", "version": "1"}}}); wait(1)
send({"method": "notifications/initialized"})
send({"id": 2, "method": "tools/call", "params": {"name": "browser_eval", "arguments": {"expression": code, "tabId": sys.argv[1]}}})
answer = wait(2); proc.stdin.close(); proc.terminate()
said = json.dumps(answer.get("result") or answer.get("error"))
print(said[:1500])
sys.exit(0 if '\\"wrong\\\\\\":[]' in said and '\\"notes\\\\\\":true' in said else "Check the draft: not everything was confirmed.")
