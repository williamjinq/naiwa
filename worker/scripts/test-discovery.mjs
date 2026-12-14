// Run only against a disposable local Wrangler D1 database.
import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';
const fixture = process.argv.includes('--fixture');
const base=fixture ? 'http://127.0.0.1:8797/api' : 'http://127.0.0.1:8787/api';
let session='';
async function request(path,body,method=body?'POST':'GET'){
  const response=await fetch(base+path,{method,headers:{'Content-Type':'application/json',Authorization:'Bearer '+session},body:JSON.stringify(body)});
  assert.ok(response.ok,path+" "+response.status);
  return response.json();
}
const auth=await request('/auth/register',{displayName:'Discovery tests',email:randomUUID()+'@example.test',password:randomUUID()});
session=auth.token;
await request('/settings',{timezone:'Asia/Shanghai'},'PUT');
if(fixture){
  const plan=await request("/spaces/preview",{input:"如何安排周末？"});
  assert.equal(plan.kind,"行程");
  assert.equal(plan.items.length,2);
  assert.equal(plan.items[0].minutes,45);
}
const before=await request('/bootstrap');
const routine=await request('/routines',{name:'Weekend edition',prompt:'Return only a short greeting. No tools.',intervalMinutes:10080,scheduleLabel:'周五 17:30'});
const parts=new Intl.DateTimeFormat('en-US',{timeZone:'Asia/Shanghai',weekday:'short',hourCycle:'h23',hour:'2-digit',minute:'2-digit'}).format(new Date(routine.nextRunAt));
assert.match(parts,/Fri.*17:30/);
const run=await request('/routines/'+routine.id+'/run',{});
for(let i=0;i<40;i++){
  await new Promise(r=>setTimeout(r,500));
  const result=(await request('/runs')).runs.find(r=>r.id===run.id);
  if(result && result.status!=='running'){
    console.log('routine status:',result.status);
    assert.equal(result.status, fixture ? 'completed' : 'failed');
    assert.match(result.output,fixture ? /Discovery fixture/ : /模型/);
    break;
  }
  assert.ok(i<39,'timeout');
}
await new Promise(r=>setTimeout(r,1000));
const after=await request('/bootstrap');
assert.deepEqual(after.messages.map(m=>m.id),before.messages.map(m=>m.id));
assert.ok(after.runs.some(r=>r.id===run.id));
console.log('Friday local slot, run history and quiet chat passed');

