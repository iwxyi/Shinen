// Browser integration checks against an isolated profile and origin.
// Build the app and the two verification Dart entry points before running.
// For a historical build, set SHINEN_WEB_BUILD_DIR and SHINEN_WEB_BASELINE=1.
import http from 'node:http';
import {readFile, mkdtemp, writeFile, realpath, rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import path from 'node:path';
import {spawn} from 'node:child_process';
const root=process.cwd();
const webBuild=process.env.SHINEN_WEB_BUILD_DIR || 'build/web';
const baseline=process.env.SHINEN_WEB_BASELINE==='1';
const verifyNarrative=process.env.SHINEN_WEB_VERIFY_NARRATIVE==='1';
const profileQueue=process.env.SHINEN_WEB_QUEUE_PROFILE==='1';
const expectOrderIndex=process.env.SHINEN_WEB_EXPECT_ORDER_INDEX==='1';
const queueTarget=Number(process.env.SHINEN_WEB_QUEUE_TARGET||0);
if(!Number.isInteger(queueTarget)||queueTarget<0||queueTarget>287)throw Error('Queue target must be between 0 and 287');
const measureKeyboard=process.env.SHINEN_WEB_QUEUE_INPUT==='1';
const keyIntervalMs=Number(process.env.SHINEN_WEB_QUEUE_INPUT_INTERVAL_MS||125);
const cpuProfile=process.env.SHINEN_WEB_QUEUE_CPU_PROFILE;
const defaultGraphics=process.env.SHINEN_WEB_QUEUE_DEFAULT_GRAPHICS==='1';
if(cpuProfile&&!/^[A-Za-z0-9_-]+$/.test(cpuProfile))throw Error('Invalid queue CPU profile name');
if(measureKeyboard && !queueTarget)throw Error('Keyboard timing requires a fixed queue target');
if(measureKeyboard && (!Number.isInteger(keyIntervalMs)||keyIntervalMs<25||keyIntervalMs>1000)){
  throw Error('Keyboard interval must be between 25 and 1000 milliseconds');
}
const chrome=process.env.CHROME_EXECUTABLE || 'C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe';
const delay=ms=>new Promise(resolve=>setTimeout(resolve,ms));
const tempRoot=await realpath(tmpdir());
const profile=await mkdtemp(path.join(tempRoot,'shinen-queue-check-'));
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
    const file=special[url.pathname] || path.join(webBuild,url.pathname==='/'?'index.html':decodeURIComponent(url.pathname));
    const full=path.resolve(root,file);
    if(!full.startsWith(root+path.sep))throw Error('invalid path');
    const bytes=await readFile(full);
    res.setHeader('Content-Type',full.endsWith('.js')?'text/javascript':full.endsWith('.html')?'text/html':full.endsWith('.json')?'application/json':full.endsWith('.wasm')?'application/wasm':'application/octet-stream');
    res.end(bytes);
  } catch(error) {res.statusCode=404;res.end(String(error));}
});
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve));
const origin=`http://127.0.0.1:${server.address().port}`;
const browser=spawn(chrome,['--headless=new',...(defaultGraphics?[]:['--disable-gpu']),'--no-first-run',
  '--enable-precise-memory-info','--remote-debugging-port=0',
  `--user-data-dir=${profile}`,'about:blank'],{windowsHide:true,stdio:'ignore'});
let socket;
let port;
try {
  for(let i=0;i<150;i++) {
    try {port=Number((await readFile(path.join(profile,'DevToolsActivePort'),'utf8')).split('\n')[0]);break;}catch{}
    await delay(100);
  }
  if(!port)throw Error('Browser debugging endpoint did not open');
  console.log('browser graphics',defaultGraphics?'default':'GPU disabled');
  const target=await (await fetch(`http://127.0.0.1:${port}/json/new?${encodeURIComponent(origin+'/_check?kind=cpu')}`,{method:'PUT'})).json();
  socket=new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve,reject)=>{socket.onopen=resolve;socket.onerror=reject;});
  const pending=new Map();let nextId=0;
  socket.onmessage=event=>{
    const message=JSON.parse(event.data);
    if(message.id){const item=pending.get(message.id);pending.delete(message.id);message.error?item?.reject(Error(JSON.stringify(message.error))):item?.resolve(message.result);}
    else if(message.method==='Runtime.exceptionThrown')console.error('BROWSER EXCEPTION',JSON.stringify(message.params.exceptionDetails));
  };
  socket.addEventListener('close',()=>{
    for(const pendingCall of pending.values())pendingCall.reject(Error('Browser debugger disconnected'));
    pending.clear();
  });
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
  await call('Performance.enable');
  const rendererMetrics=async()=>{
    const {metrics}=await call('Performance.getMetrics');
    const values=Object.fromEntries(metrics.map(metric=>[metric.name,metric.value]));
    return {heapBytes:values.JSHeapUsedSize,taskSeconds:values.TaskDuration,scriptSeconds:values.ScriptDuration};
  };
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
        const createdAt=${queueTarget}>0?new Date(Date.parse(time)-3000*i).toISOString():time;
        const entry={id:entryId,date:'2025-08-01T00:00:00.000Z',createdAt,updatedAt:time,content:('早晨散步以后心情很好。\\n\\n下午完成工作，准备休息。\\n\\n').repeat(4),location:'杭州',weather:'晴',temperature:'20',attachments:[]};
        store.put(JSON.stringify(entry),'diary.entries.'+entryId);tx.objectStore('dates').put({day:entry.date.slice(0,10)},entryId);
        if(i===0 && ${verifyNarrative}){
          const observation={thread_id:'verification-walk',type:'event',name:'晨间散步线索',
            evidence:{evidence_id:'verification-walk-quote',entry_id:entryId,date:entry.date,
              quote:'早晨散步以后心情很好。',increment_type:'newEvidence',context:'同一篇日记中的原文',
              version:Date.parse(time)*1000,timestamp_recorded:time}};
          store.put(JSON.stringify([observation]),'memory.threads.observations.v2.'+entryId);
        }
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
  if(profileQueue||queueTarget) await call('Page.addScriptToEvaluateOnNewDocument',{source:`(()=>{
    window.resetQueueStorageWork=()=>({bodyReads:0,dateReads:0,transactions:0,dateWriteTransactions:0});
    window.queueStorageWork=window.resetQueueStorageWork();
    const bodyPrefix='diary.entries.';
    const get=IDBObjectStore.prototype.get;
    IDBObjectStore.prototype.get=function(key){
      if(typeof key==='string'&&key.startsWith(bodyPrefix))window.queueStorageWork.bodyReads++;
      return get.apply(this,arguments);
    };
    const getAllKeys=IDBIndex.prototype.getAllKeys;
    IDBIndex.prototype.getAllKeys=function(){
      if(this.objectStore.name==='dates')window.queueStorageWork.dateReads++;
      return getAllKeys.apply(this,arguments);
    };
    const transaction=IDBDatabase.prototype.transaction;
    IDBDatabase.prototype.transaction=function(stores,mode){
      if(this.name==='shinen-diary'){
        window.queueStorageWork.transactions++;
        if(mode==='readwrite'&&(stores==='dates'||(Array.isArray(stores)&&stores.includes('dates')))){
          window.queueStorageWork.dateWriteTransactions++;
        }
      }
      return transaction.apply(this,arguments);
    };
    if(${queueTarget}>0) {
      const jobKeyPrefix='preferences.v1.'+btoa('ai.analysis.jobs').slice(0,20);
      const put=IDBObjectStore.prototype.put;
      IDBObjectStore.prototype.put=function(value,key){
        const request=put.apply(this,arguments);
        if(typeof key!=='string'||!key.startsWith(jobKeyPrefix)||
           typeof value!=='string'||(!value.includes('completed')&&!value.includes('running')))return request;
        const job=JSON.parse(JSON.parse(value));
        if(job?.type!=='embeddingRebuild')return request;
        this.transaction.addEventListener('complete',()=>{
          if(job.state==='running')window.firstQueueClaim??=job.id;
          if(job.state==='completed')window.queueCompleted?.set(job.id,performance.now());
        },{once:true});
        return request;
      };
    }
  })()`});
  const startup=performance.now();
  await call('Page.navigate',{url:origin+'/?queueCheck=1'});
  let appLoaded=false;
  for(let i=0;i<300;i++) {
    appLoaded=await evaluate("!!document.querySelector('flutter-view')");
    if(appLoaded)break;
    await delay(100);
  }
  if(!appLoaded)throw Error('Release app did not mount');
  console.log('app PASS release application mounted');
  console.log('app mount sample',JSON.stringify({elapsedMs:performance.now()-startup,...await rendererMetrics()}));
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
  const beforeQueue=await rendererMetrics();
  if(profileQueue)await evaluate('window.queueStorageWork=window.resetQueueStorageWork()');
  await evaluate(`(()=>{
    window.queueCompleted=new Map();
    window.queueMeasureStart=performance.now();
    window.queueHeartbeat={ticks:0,gaps:[],last:performance.now(),peakJsHeapBytes:0};
    window.queueHeartbeatTimer=setInterval(()=>{
      const h=window.queueHeartbeat,now=performance.now();
      h.gaps.push(now-h.last);h.last=now;h.ticks++;
      h.peakJsHeapBytes=Math.max(h.peakJsHeapBytes,performance.memory?.usedJSHeapSize??0);
    },10);
  })()`);
  if(measureKeyboard)await evaluate(`(()=>{
    window.queueKeyboard={received:0,focusChanges:0,samples:[],lastFrame:0};
    addEventListener('focusin',()=>window.queueKeyboard.focusChanges++,true);
    addEventListener('keydown',event=>{
      if(!event.isTrusted||event.repeat||event.key!=='Tab')return;
      const report=window.queueKeyboard;
      report.received++;
      const start=event.timeStamp;
      const dispatched=performance.now();
      requestAnimationFrame(()=>{
        report.lastFrame=performance.now();
        report.samples.push({input:report.lastFrame-start,
          eventQueue:dispatched-start,dispatchToFrame:report.lastFrame-dispatched});
      });
    },true);
  })()`);
  if(cpuProfile){
    await call('Profiler.enable');
    await call('Profiler.setSamplingInterval',{interval:5000});
    await call('Profiler.start');
  }
  await clickButton('继续');
  if(queueTarget>0) {
    const keyboard=measureKeyboard?(async()=>{
      for(let index=0;index<32;index++){
        await delay(keyIntervalMs);
        const key={key:'Tab',code:'Tab',windowsVirtualKeyCode:9};
        await call('Input.dispatchKeyEvent',{type:'keyDown',...key});
        await call('Input.dispatchKeyEvent',{type:'keyUp',...key});
      }
      return evaluate(`new Promise(resolve=>requestAnimationFrame(()=>{
        const {received,focusChanges,samples,lastFrame}=window.queueKeyboard;
        const sorted=field=>samples.map(sample=>sample[field]).sort((a,b)=>a-b);
        const ordered=sorted('input');
        const p95=values=>values[Math.ceil(values.length*.95)-1];
        resolve({received,focusChanges,samples:ordered.length,
          lastFrameMs:lastFrame-window.queueMeasureStart,
          p95:p95(ordered),max:ordered.at(-1),eventQueueP95:p95(sorted('eventQueue')),
          dispatchToFrameP95:p95(sorted('dispatchToFrame'))});
      }))`);
    })():null;
    let sample;
    for(let i=0;i<450;i++){
      sample=await evaluate(`(()=>{
        const completed=[...window.queueCompleted.values()];
        const end=completed[${queueTarget}-1];
        return end==null?null:{jobs:${queueTarget},elapsedMs:end-window.queueMeasureStart};
      })()`);
      if(sample)break;
      await delay(100);
    }
    if(!sample)throw Error('The fixed job count did not complete within 45 seconds');
    if(keyboard){
      const input=await keyboard;
      if(input.received!==32||input.samples!==32||input.focusChanges===0||input.lastFrameMs>sample.elapsedMs){
        throw Error(`Keyboard focus measurement was incomplete: ${JSON.stringify(input)}`);
      }
      console.log('queue tab key to next frame',JSON.stringify({keyIntervalMs,...input}));
    }
    if(await evaluate('window.firstQueueClaim')!=='embedding:browser-386'){
      throw Error('Queue did not claim the oldest creation time for the same day');
    }
    console.log('queue fixed workload',JSON.stringify(sample));
    await clickButton('暂停');
  } else {
    await delay(2500);
    console.log('after resume',await evaluate("document.body.innerText.slice(0,1800)"));
    await clickButton('暂停');
    await delay(1500);
    const paused=await evaluate(`!!(${findButton('继续')})`);
    if(!paused)throw Error('Pause command did not update the queue');
    await clickButton('继续');
    await delay(2500);
    await clickButton('暂停');
  }
  await delay(1500);
  if(cpuProfile){
    const {profile}=await Promise.race([
      call('Profiler.stop'),
      new Promise((_,reject)=>setTimeout(()=>reject(Error('Browser CPU profile export timed out')),15000).unref()),
    ]);
    const profilePath=path.join(root,'build',`${cpuProfile}.cpuprofile`);
    await writeFile(profilePath,JSON.stringify(profile));
    console.log('queue CPU profile',JSON.stringify({file:profilePath,samples:profile.samples?.length}));
  }
  const heartbeat=await evaluate(`(()=>{
    clearInterval(window.queueHeartbeatTimer);
    const {ticks,gaps,peakJsHeapBytes}=window.queueHeartbeat;
    gaps.sort((a,b)=>a-b);
    return {ticks,p95:gaps[Math.ceil(gaps.length*.95)-1],maxGap:gaps.at(-1),peakJsHeapBytes};
  })()`);
  const afterQueue=await rendererMetrics();
  const queueWork=profileQueue?await evaluate('window.queueStorageWork'):null;
  if(queueWork)console.log('queue storage work',JSON.stringify(queueWork));
  console.log('queue renderer sample',JSON.stringify({
    beforeHeapBytes:beforeQueue.heapBytes,afterHeapBytes:afterQueue.heapBytes,
    taskSeconds:afterQueue.taskSeconds-beforeQueue.taskSeconds,
    scriptSeconds:afterQueue.scriptSeconds-beforeQueue.scriptSeconds,
  }));
  console.log('queue resume/pause heartbeat',JSON.stringify(heartbeat));
  if(heartbeat.maxGap>1000)throw Error('Main thread stalled for more than one second during queue control');
  const state=await evaluate(`new Promise((resolve,reject)=>{
    const opening=indexedDB.open('shinen-diary',2);
    opening.onsuccess=()=>{
      const db=opening.result,tx=db.transaction('records','readonly'),store=tx.objectStore('records');
      const all=store.getAll(),keys=store.getAllKeys();tx.oncomplete=()=>{
        const counts={completed:0,running:0,pending:0,failed:0};let paused,entryIndexReady;
        for(let i=0;i<keys.result.length;i++){
          const key=keys.result[i];if(!key.startsWith('preferences.v1.'))continue;
          const name=atob(key.slice('preferences.v1.'.length).replaceAll('-','+').replaceAll('_','/'));
          if(name==='ai.analysis.jobs.paused')paused=JSON.parse(all.result[i]);
          if(name==='ai.embeddingEntryIndex.v1.ready')entryIndexReady=JSON.parse(all.result[i]);
          if(!name.startsWith('ai.analysis.jobs.')||name==='ai.analysis.jobs.index'||name==='ai.analysis.jobs.paused')continue;
          const job=JSON.parse(JSON.parse(all.result[i]));counts[job.state]=(counts[job.state]||0)+1;
        }
        db.close();resolve({counts,paused,entryIndexReady});
      };tx.onerror=()=>reject(tx.error);
    };opening.onerror=()=>reject(opening.error);
  })`);
  console.log('queue persisted state',JSON.stringify(state));
  if(!state.paused||state.counts.completed<=100||state.counts.failed)throw Error('Queue did not make real progress or pause safely');
  if(!baseline&&!state.entryIndexReady)throw Error('Queue did not persist the repaired vector ownership index');
  if(expectOrderIndex) {
    const upgraded=await evaluate(`new Promise((resolve,reject)=>{
      const opening=indexedDB.open('shinen-diary',2);
      opening.onerror=()=>reject(opening.error);
      opening.onsuccess=()=>{
        const db=opening.result,tx=db.transaction('dates','readonly');
        const dates=tx.objectStore('dates').getAll();
        tx.oncomplete=()=>{
          db.close();resolve(dates.result.filter(row=>Number.isFinite(row.createdAtMicros)).length);
        };
        tx.onerror=()=>reject(tx.error);
      };
    })`);
    if(upgraded!==287)throw Error(`Expected ordering metadata on the 287 active diary records, found ${upgraded}`);
    if(!queueWork||queueWork.bodyReads>150*(state.counts.completed-100)) {
      throw Error('Queue ordering is still reading diary bodies repeatedly');
    }
    console.log('app PASS legacy dates backfilled and diary-body reads bounded',upgraded);
  }
  console.log(queueTarget>0?'app PASS real queue fixed workload and pause':'app PASS real queue resume/pause/resume/pause');
  await clickButton('查看整理详情 →');
  await delay(1200);
  const pageText = await evaluate('document.body.innerText');
  if(!pageText.includes('AI 整理进度') || !pageText.includes('继续整理'))throw Error('Details page navigation failed');
  await call('Emulation.setDeviceMetricsOverride',{width:1280,height:1000,deviceScaleFactor:1,mobile:false});
  const tooltipSelector=label=>`[aria-label="${label}"],[title="${label}"]`;
  await delay(600);
  const desktop = await call('Page.captureScreenshot',{format:'png'});
  await writeFile(path.join(root,'.dart_tool/queue-detail-desktop.png'),Buffer.from(desktop.data,'base64'));
  // Compare the detail panel's fixed desktop region: CanvasKit draws it
  // even when the task's offscreen semantics text is absent from the DOM.
  const detailRegion={format:'png',clip:{x:130,y:720,width:1010,height:110,scale:1}};
  const collapsedArea = await call('Page.captureScreenshot',detailRegion);
  const expanded=await evaluate(`(()=>{const button=document.querySelector(${JSON.stringify(tooltipSelector('展开任务详情'))});if(!button)return false;button.click();return true;})()`);
  if(!expanded) {
    // Canvas-rendered controls may omit their tooltip from the semantics DOM.
    // The seeded first row's chevron is visible at the fixed desktop size.
    await call('Input.dispatchMouseEvent',{type:'mousePressed',x:1124,y:581,button:'left',clickCount:1});
    await call('Input.dispatchMouseEvent',{type:'mouseReleased',x:1124,y:581,button:'left',clickCount:1});
  }
  await delay(550);
  const expandedArea = await call('Page.captureScreenshot',detailRegion);
  if(collapsedArea.data===expandedArea.data) {
    throw Error('Expanding the task did not paint its detail panel');
  }
  for(const color of ['light','dark']) {
    await call('Emulation.setEmulatedMedia',{features:[{name:'prefers-color-scheme',value:color}]});
    await delay(500);
    const screenshot=await call('Page.captureScreenshot',{format:'png'});
    await writeFile(path.join(root,`.dart_tool/queue-expanded-${color}.png`),Buffer.from(screenshot.data,'base64'));
  }
  console.log('app PASS expanded task record in light and dark themes');
  await call('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
  await delay(500);
  const mobile = await call('Page.captureScreenshot',{format:'png'});
  await writeFile(path.join(root,'.dart_tool/queue-detail-mobile.png'),Buffer.from(mobile.data,'base64'));
  console.log('app PASS detailed dashboard at desktop and mobile widths');

  await evaluate(`new Promise(resolve=>{
    let ticks=0,maxGap=0,last=performance.now();
    const timer=setInterval(()=>{const now=performance.now();maxGap=Math.max(maxGap,now-last);last=now;ticks++;},10);
    setTimeout(()=>{clearInterval(timer);resolve({ticks,maxGap});},1000);
  })`).then(value=>console.log('app heartbeat',JSON.stringify(value)));
  if(verifyNarrative){
    const schema=await evaluate(`fetch('/assets/assets/schemas/narrative_v2.json').then(r=>r.json())`);
    if(!['day','month','year','portrait','hollow'].every(kind=>schema?.$defs?.[kind])){
      throw Error('Narrative schema does not cover all five outputs in the release');
    }
    if(!schema.$defs.hollow_review?.properties?.counter_matches){
      throw Error('Tree hollow counterexample review schema is absent from the release');
    }
    await call('Emulation.setDeviceMetricsOverride',{width:1280,height:1000,deviceScaleFactor:1,mobile:false});
    await call('Page.navigate',{url:origin+'/?verify=narrative#/settings/memories'});
    let shown=false;
    for(let attempt=0;attempt<80;attempt++){
      shown=await evaluate(`(()=>{
        const enable=root=>{const p=root.querySelector('flt-semantics-placeholder');if(p){p.click();return true;}
          return Array.from(root.querySelectorAll('*')).some(e=>e.shadowRoot&&enable(e.shadowRoot));};
        enable(document);
        const page=document.body?.innerText??'';
        return page.includes('线索档案')&&page.includes('晨间散步线索')&&page.includes('首次写到');
      })()`);
      if(shown)break;
      await delay(250);
    }
    if(!shown)throw Error('Narrative archive route did not display its verified IndexedDB source: '+await evaluate('document.body?.innerText?.slice(0,300)'));
    console.log('app PASS packaged narrative schema and archive route from IndexedDB');
  }
} finally {
  if(port){try{const info=await(await fetch(`http://127.0.0.1:${port}/json/version`)).json();const control=new WebSocket(info.webSocketDebuggerUrl);await new Promise(resolve=>{control.onopen=()=>{control.send(JSON.stringify({id:1,method:'Browser.close'}));resolve();};control.onerror=resolve;});}catch{}}
  socket?.close();browser.kill();await new Promise(resolve=>server.close(resolve));await delay(150);
  if(await realpath(profile)===profile&&path.dirname(profile)===tempRoot){
    await rm(profile,{recursive:true,force:true,maxRetries:8,retryDelay:100});
  }
}
