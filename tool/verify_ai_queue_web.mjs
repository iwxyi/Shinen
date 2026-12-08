// Browser integration checks against an isolated profile and origin.
// Build the app and the two verification Dart entry points before running.
import http from 'node:http';
import {readFile, mkdtemp, writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import path from 'node:path';
import {spawn} from 'node:child_process';
const root=process.cwd();
const chrome=process.env.CHROME_EXECUTABLE || 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
const delay=ms=>new Promise(resolve=>setTimeout(resolve,ms));
const profile=await mkdtemp(path.join(tmpdir(),'shinen-queue-check-'));
const server=http.createServer(async(req,res)=>{
  try {
    const url=new URL(req.url,'http://localhost');
    if(url.pathname==='/_check') {
      const kind=url.searchParams.get('kind')==='cpu'?'ai_cpu':'diary';
      res.setHeader('Content-Type','text/html; charset=utf-8');
      res.end(`<html><meta charset="utf-8"><body>RUNNING<script src="/_${kind}_verify.js"></script></body></html>`);return;
    }
    const special={'/_cpu_worker.js':'assets/workers/ai_cpu_worker.js',
      '/_ai_cpu_verify.js':'.dart_tool/verify_ai_cpu_worker.js',
      '/_diary_verify.js':'.dart_tool/verify_diary_worker.js'};
    const file=special[url.pathname] || path.join('build/web',url.pathname==='/'?'index.html':decodeURIComponent(url.pathname));
    const full=path.resolve(root,file);
    if(!full.startsWith(root+path.sep))throw Error('invalid path');
    const bytes=await readFile(full);
    res.setHeader('Content-Type',full.endsWith('.js')?'text/javascript':full.endsWith('.html')?'text/html':full.endsWith('.json')?'application/json':full.endsWith('.wasm')?'application/wasm':'application/octet-stream');
    res.end(bytes);
  } catch(error) {res.statusCode=404;res.end(String(error));}
});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const origin=`http://127.0.0.1:${server.address().port}`;
const browser=spawn(chrome,['--headless=new','--disable-gpu','--no-first-run',
  '--remote-debugging-port=0',`--user-data-dir=${profile}`,'about:blank'],{windowsHide:true,stdio:'ignore'});
let socket;
let port;
try {
  for(let i=0;i<150;i++) {
    try {port=Number((await readFile(path.join(profile,'DevToolsActivePort'),'utf8')).split('\n')[0]);break;}catch{}
    await delay(100);
  }
  if(!port)throw Error('Browser debugging endpoint did not open');
  const target=await (await fetch(`http://127.0.0.1:${port}/json/new?${encodeURIComponent(origin+'/_check?kind=cpu')}`,{method:'PUT'})).json();
  socket=new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve,reject)=>{socket.onopen=resolve;socket.onerror=reject;});
  const pending=new Map();let nextId=0;
  socket.onmessage=event=>{
    const message=JSON.parse(event.data);
    if(message.id){const item=pending.get(message.id);pending.delete(message.id);message.error?item?.reject(Error(JSON.stringify(message.error))):item?.resolve(message.result);}
    else if(message.method==='Runtime.exceptionThrown')console.error('BROWSER EXCEPTION',JSON.stringify(message.params.exceptionDetails));
  };
  const call=(method,params={})=>new Promise((resolve,reject)=>{
    const id=++nextId;pending.set(id,{resolve,reject});socket.send(JSON.stringify({id,method,params}));
  });
  const evaluate=async expression=>{
    const value=await call('Runtime.evaluate',{expression,awaitPromise:true,returnByValue:true});
    if(value.exceptionDetails)throw Error(JSON.stringify(value.exceptionDetails));
    return value.result?.value;
  };
  await call('Runtime.enable');
  await call('Page.enable');
  for(const kind of ['cpu','diary']) {
    await call('Page.navigate',{url:`${origin}/_check?kind=${kind}`});
    let result;
    for(let i=0;i<300;i++) {
      result=await evaluate('document.body?.textContent');
      if(result?.startsWith('PASS')||result?.startsWith('FAIL'))break;
      await delay(100);
    }
    console.log(kind,result);
    if(!result?.startsWith('PASS'))throw Error(`${kind} verification failed: ${result}`);
  }
  // The release Flutter app runs with a fresh local origin. Never touch the
  // user's database or call external AI endpoints during this check.
  const seed = await evaluate(`new Promise((resolve,reject)=>{
    const opening=indexedDB.open('shinen-diary',2);
    opening.onupgradeneeded=()=>{
      const db=opening.result;db.createObjectStore('records');db.createObjectStore('dates').createIndex('day','day');
    };
    opening.onerror=()=>reject(opening.error);
    opening.onsuccess=()=>{
      const db=opening.result,tx=db.transaction(['records','dates'],'readwrite'),store=tx.objectStore('records');
      const pref=(key,value)=>store.put(JSON.stringify(value),'preferences.v1.'+btoa(key).replaceAll('+','-').replaceAll('/','_'));
      store.put('1','migration.preferences.v2.complete');store.put('1','migration.preferences.cleanup.v1.complete');
      pref('ai.analysis.jobs.paused',true);pref('ai.useOfficial',false);pref('ai.embeddingRemoteAvailable',false);
      pref('ai.baseUrl','https://example.invalid/v1');pref('ai.apiKey','local-check');pref('ai.model','local-check');
      pref('settings.developerMode',true);
      const ids=[],time=new Date().toISOString();
      for(let i=0;i<387;i++){
        const completed=i<100,entryId='browser-'+i,id=completed?entryId:'embedding:'+entryId;ids.push(id);
        const entry={id:entryId,date:'2025-08-01T00:00:00.000Z',createdAt:time,updatedAt:time,content:('早晨散步以后心情很好。\\n\\n下午完成工作，准备休息。\\n\\n').repeat(4),location:'杭州',weather:'晴',temperature:'20',attachments:[]};
        store.put(JSON.stringify(entry),'diary.entries.'+entryId);tx.objectStore('dates').put({day:entry.date.slice(0,10)},entryId);
        const job={id,entryId,pipelineVersion:Date.parse(time)*1000,type:completed?'diary':'embeddingRebuild',targetId:entryId,
          state:completed?'completed':'pending',currentStage:completed?'completed':'queued',createdAt:time,updatedAt:time,
          completedStages:[],stageLogs:completed?Array.from({length:80},(_,n)=>({stage:['preparing','generatingSummary','segmenting','embedding','retrieving','generatingInsight','updatingMemory'][n%7],startedAt:new Date(Date.parse(time)-500000+n*5000).toISOString(),message:'history '+n})):[]};
        pref('ai.analysis.jobs.'+id,JSON.stringify(job));
      }
      pref('ai.analysis.jobs.index',ids);
      for(let i=0;i<128;i++)pref('ai.embeddings.summary:history-'+i,JSON.stringify({id:'summary:history-'+i,sourceId:'history-'+i,entryId:'history-'+i,sourceType:'summary',modelId:'test',modelVersion:'test',dimensions:1536,vector:Array.from({length:1536},(_,j)=>Math.sin(j)/40),generatedAt:time,textHash:'test'}));
      tx.oncomplete=()=>{db.close();resolve({jobs:ids.length,logs:8000,vectors:128});};tx.onerror=()=>reject(tx.error);
    };
  })`);
  console.log('app seeded',JSON.stringify(seed));
  await call('Page.navigate',{url:origin+'/?queueCheck=1'});
  let appLoaded=false;
  for(let i=0;i<300;i++) {
    appLoaded=await evaluate("!!document.querySelector('flutter-view')");
    if(appLoaded)break;
    await delay(100);
  }
  if(!appLoaded)throw Error('Release app did not mount');
  console.log('app PASS release application mounted');
  await delay(1500);
  console.log('semantics',await evaluate(`(()=>{
    const visit=root=>{const p=root.querySelector('flt-semantics-placeholder');if(p){p.click();return true;}for(const e of root.querySelectorAll('*'))if(e.shadowRoot&&visit(e.shadowRoot))return true;return false;};return visit(document);
  })()`));
  await delay(1000);
  console.log('DOM',await evaluate("document.body.innerText.slice(0,1600)"));
  const findButton = label => `Array.from(document.querySelectorAll('[role=button],button')).find(e=>e.textContent.trim()===${JSON.stringify(label)})`;
  const clickButton = async label => {
    const found=await evaluate(`(()=>{const e=${findButton(label)};if(!e)return false;e.click();return true;})()`);
    if(!found)throw Error(`Missing button: ${label}`);
  };
  console.log('queue buttons',await evaluate("Array.from(document.querySelectorAll('[role=button],button')).map(e=>e.textContent.trim()).filter(Boolean)"));
  await evaluate(`(()=>{window.queueHeartbeat={ticks:0,maxGap:0,last:performance.now()};window.queueHeartbeatTimer=setInterval(()=>{const h=window.queueHeartbeat,now=performance.now();h.maxGap=Math.max(h.maxGap,now-h.last);h.last=now;h.ticks++;},10);})()`);
  await clickButton('继续');
  await delay(2500);
  console.log('after resume',await evaluate("document.body.innerText.slice(0,1800)"));
  await clickButton('暂停');
  await delay(1500);
  const paused=await evaluate(`!!(${findButton('继续')})`);
  if(!paused)throw Error('Pause command did not update the queue');
  await clickButton('继续');
  await delay(2500);
  await clickButton('暂停');
  await delay(1500);
  const heartbeat=await evaluate('(()=>{clearInterval(window.queueHeartbeatTimer);return window.queueHeartbeat;})()');
  console.log('queue resume/pause heartbeat',JSON.stringify(heartbeat));
  if(heartbeat.maxGap>1000)throw Error('Main thread stalled for more than one second during queue control');
  const state=await evaluate(`new Promise((resolve,reject)=>{
    const opening=indexedDB.open('shinen-diary',2);
    opening.onsuccess=()=>{
      const db=opening.result,tx=db.transaction('records','readonly'),store=tx.objectStore('records');
      const all=store.getAll(),keys=store.getAllKeys();tx.oncomplete=()=>{
        const counts={completed:0,running:0,pending:0,failed:0};let paused;
        for(let i=0;i<keys.result.length;i++){
          const key=keys.result[i];if(!key.startsWith('preferences.v1.'))continue;
          const name=atob(key.slice('preferences.v1.'.length).replaceAll('-','+').replaceAll('_','/'));
          if(name==='ai.analysis.jobs.paused')paused=JSON.parse(all.result[i]);
          if(!name.startsWith('ai.analysis.jobs.')||name==='ai.analysis.jobs.index'||name==='ai.analysis.jobs.paused')continue;
          const job=JSON.parse(JSON.parse(all.result[i]));counts[job.state]=(counts[job.state]||0)+1;
        }
        db.close();resolve({counts,paused});
      };tx.onerror=()=>reject(tx.error);
    };opening.onerror=()=>reject(opening.error);
  })`);
  console.log('queue persisted state',JSON.stringify(state));
  if(!state.paused||state.counts.completed<=100||state.counts.failed)throw Error('Queue did not make real progress or pause safely');
  console.log('app PASS real queue resume/pause/resume/pause');
  await clickButton('查看整理详情 →');
  await delay(1200);
  const pageText = await evaluate('document.body.innerText');
  if(!pageText.includes('AI 整理进度') || !pageText.includes('继续整理'))throw Error('Details page navigation failed');
  for(const [name,width,height] of [['desktop',1280,1000],['mobile',390,844]]) {
    await call('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:width<600});
    await delay(500);
    const screenshot = await call('Page.captureScreenshot',{format:'png'});
    await writeFile(path.join(root,`.dart_tool/queue-detail-${name}.png`),Buffer.from(screenshot.data,'base64'));
  }
  console.log('app PASS detailed dashboard at desktop and mobile widths');
  await call('Emulation.setDeviceMetricsOverride',{width:1280,height:1000,deviceScaleFactor:1,mobile:false});
  await call('Input.dispatchMouseEvent',{type:'mouseWheel',x:1000,y:800,deltaX:0,deltaY:700});
  await delay(500);
  const expanded=await evaluate(`(()=>{const row=Array.from(document.querySelectorAll('[role=button],button')).find(e=>e.textContent.trim().startsWith('日记：'));if(!row)return false;row.click();return true;})()`);
  if(!expanded)throw Error('Task record could not be expanded');
  await delay(400);
  for(const color of ['light','dark']) {
    await call('Emulation.setEmulatedMedia',{features:[{name:'prefers-color-scheme',value:color}]});
    await delay(500);
    const screenshot=await call('Page.captureScreenshot',{format:'png'});
    await writeFile(path.join(root,`.dart_tool/queue-expanded-${color}.png`),Buffer.from(screenshot.data,'base64'));
  }
  console.log('app PASS expanded task record in light and dark themes');


  await evaluate(`new Promise(resolve=>{
    let ticks=0,maxGap=0,last=performance.now();
    const timer=setInterval(()=>{const now=performance.now();maxGap=Math.max(maxGap,now-last);last=now;ticks++;},10);
    setTimeout(()=>{clearInterval(timer);resolve({ticks,maxGap});},1000);
  })`).then(value=>console.log('app heartbeat',JSON.stringify(value)));
} finally {
  if(port){try{const info=await(await fetch(`http://127.0.0.1:${port}/json/version`)).json();const control=new WebSocket(info.webSocketDebuggerUrl);await new Promise(resolve=>{control.onopen=()=>{control.send(JSON.stringify({id:1,method:'Browser.close'}));resolve();};control.onerror=resolve;});}catch{}}
  socket?.close();browser.kill();await new Promise(resolve=>server.close(resolve));await delay(150);
}
