/** Continue As for a whole profile (user #3702/#3704), its timing (review #3711): the old terminal goes only once the
 *  new one is ready, the next is stopped only after that, and one that began a turn or asked something while the
 *  target's exit was checked is left as it is. */

import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, expect, it } from "vitest";
import { Hono } from "hono";
import { ExitPool } from "../src/browser/exits.js";
import type { ApiDeps } from "../src/api/shared.js";
import { ProfileStore } from "../src/profiles/store.js";
import { mountTerminals } from "../src/api/terminals.js";
import { TerminalHost, type LaunchRequest } from "../src/terminals/host.js";
import { RoomStore } from "../src/rooms/store.js";
import { follow } from "../src/rooms/follow.js";
import { runningOf } from "../src/api/rooms.js";

const closers: (() => unknown)[] = [];
afterEach(async () => { for (const c of closers.splice(0)) await c(); });

/** A proxy somewhere else, made up: it answers whatever it is asked for with where it "lets traffic out", and keeps
 *  who asked (the name and password it was given). `down()`: it stops listening. */
async function upstream(answer?: (url: string) => { status: number; body: string }) {
  const seen: { url: string; auth: string | null }[] = [];
  const server = createServer((req, res) => {
    const auth = req.headers["proxy-authorization"];
    seen.push({ url: String(req.url), auth: typeof auth === "string" ? Buffer.from(auth.replace(/^Basic /, ""), "base64").toString("utf8") : null });
    const said = answer?.(String(req.url)) ?? { status: 200, body: JSON.stringify({ ip: "203.0.113.9", city: "Tokyo", country: "JP", timezone: "Asia/Tokyo" }) };
    res.writeHead(said.status, { "content-type": "application/json" }).end(said.body);
  });
  await new Promise<void>((ok) => server.listen(0, "127.0.0.1", ok));
  const port = (server.address() as import("node:net").AddressInfo).port;
  const down = () => new Promise<void>((ok) => { server.closeAllConnections(); server.close(() => ok()); });
  closers.push(down);
  return { server: `http://127.0.0.1:${port}`, seen, down };
}
const pool = (resolve?: ConstructorParameters<typeof ExitPool>[0]["resolve"]) => {
  const p = new ExitPool({ ownPorts: () => [4711], lookup: "http://lookup.test/json", others: ["http://trace.test/cdn-cgi/trace"], ...(resolve ? { resolve } : {}) });
  closers.push(() => p.stop());
  return p;
};

function world() {
  const root = mkdtempSync(join(tmpdir(), "agentswitch-profiles-"));
  const userHome = join(root, "user"), home = join(root, "as");
  mkdirSync(join(userHome, ".claude", "skills"), { recursive: true });
  writeFileSync(join(userHome, ".claude", "CLAUDE.md"), "be brief\n");
  writeFileSync(join(userHome, ".claude", "settings.json"), '{"permissions":{"allow":["Bash(ls:*)"]}}');
  writeFileSync(join(userHome, ".claude.json"), JSON.stringify({
    userID: "u".repeat(64), machineID: "m".repeat(64), oauthAccount: { emailAddress: "me@example.com", accountUuid: "a1" }, theme: "dark", hasCompletedOnboarding: true,
    mcpServers: { docs: { command: "x" } }, tipsHistory: { a: 1 },
    projects: { "/w/app": { hasTrustDialogAccepted: true, allowedTools: ["Bash"], lastSessionId: "s1", lastCost: 3 } },
  }));
  return { root, userHome, home, store: new ProfileStore({ home, userHome, now: () => 1_000 }) };
}
async function batch(){
  const w = world();
  const from=w.store.create("claude-code","From","subscription").id;
  const to=w.store.create("claude-code","To","subscription").id;
  const dest=w.store.homeOf("claude-code",to);
  const launches: LaunchRequest[]=[];
  const opts={during:()=>{},fail:false,script:"printf '❯ '; exec /bin/sleep 30",check:async()=>{}};
  const host=new TerminalHost({launcher(req){
    if(req.configHome===dest)launches.push(req);
    if(opts.fail && req.configHome===dest) throw new Error("target launch refused");
    return {file:"/bin/sh",args:["-c",req.configHome===dest?opts.script:"exec /bin/sleep 30"],env:{PATH:"/usr/bin:/bin"},hooks:false}
  }});
  closers.push(()=>host.closeAll());
  const app=new Hono();
  const exits=pool();
  const check=exits.check.bind(exits);
  exits.check=async (...args)=>{await opts.check();return check(...args)};
  const dir=join(w.store.claudeProjectsOf(from),"fake-repo");
  mkdirSync(dir,{recursive:true});
  const file=(id:string)=>join(dir,id+".jsonl");
  const sessions={find:()=>null,locate:(_:string,id:string)=>existsSync(file(id))?file(id):null};
  const changes:string[][]=[];
  mountTerminals(app,{sessions,profiles:w.store,exits,profileBrowsers:{of:()=>({visible:()=>true})},terminals:{host,recoverWaitMs:950,reidentified:(h:string,a:string,b:string)=>changes.push([h,a,b]),audit:{record(){}},agents:["claude-code","codex"],style:()=>({}),elsewhere:async()=>null,signedIn:async()=>{opts.during();return true}}} as unknown as ApiDeps);
  const call=async (path:string,body:unknown)=>{
    const res=await app.request("/terminals/"+path,{method:"POST",headers:{"content-type":"application/json"},body:JSON.stringify(body)});
    return {status:res.status,...await res.json() as any};
  }
  const open=async(id:string)=>(await call("resume",{harness:"claude-code",profile:from,agentSessionId:id,allowContextTransfer:true,cwd:w.root})).terminal.id as string;
  const a=await open("first-one"),b=await open("second-one");
  const confirm=(ids:string[])=>call("continue-as",{harness:"claude-code",from,to,confirmed:true,ids});
  const hook=(id:string,event:string,payload:Record<string,unknown>)=>host.hook(id,(host as any).sessions.get(id).hookToken,{event,payload});
  const proxy=async()=>{w.store.setProxy("claude-code",to,{server:(await upstream()).server})};
  return {single:()=>call("resume",{harness:"claude-code",profile:to,switchFrom:a,allowContextTransfer:true,agentSessionId:"first-one",cwd:w.root}),store:w.store,from,file,changes,host,a,b,confirm,opts,launches,hook,proxy};
}
it("a new one that exits before it is ready is a failure; the old one stays (review #3711 ①)",async()=>{
  const {host,a,confirm,opts,launches}=await batch();
  opts.script="exit 1";
  const reply=await confirm([a]);
  await expect.poll(()=>host.get(launches[0]!.id)?.status??"exited").toBe("exited");
  expect({ok:reply.results[0].ok,retained:!!host.get(a)}).toEqual({ok:false,retained:true});
});
it("the second is not stopped until the first is ready; a second batch meanwhile is refused (review #3711 ①)",async()=>{
  const {host,a,b,confirm,opts,launches}=await batch();
  opts.script="exec /bin/sleep 30";
  const pending=confirm([a,b]);
  await expect.poll(()=>launches.length).toBeGreaterThan(0);
  await new Promise(r=>setTimeout(r,450));
  const observed={launches:launches.length,second:host.get(b)?.status,concurrent:(await confirm([b])).status};
  for (const x of launches) await host.hook(x.id,x.hookToken,{event:"SessionStart",payload:{session_id:x.resume,source:"resume"}});
  opts.script="printf '❯ '; exec /bin/sleep 30";
  await pending;
  expect(observed).toEqual({launches:1,second:"idle",concurrent:409});
});
for(const kind of ["working","waiting"] as const) it("one that went "+kind+" while the target\'s exit was checked is not moved (review #3711 ②)",async()=>{
  const {host,a,confirm,opts,launches,hook,proxy}=await batch();
  await proxy();
  let first=true, observed:string|undefined;
  opts.check=async()=>{
    if(!first)return;
    first=false;
    if(kind==="working") await hook(a,"UserPromptSubmit",{permission_mode:"default"});
    else await hook(a,"Notification",{notification_type:"permission_prompt",message:"approval"});
    observed=host.get(a)?.status;
  };
  const reply=await confirm([a]);
  expect(observed).toBe(kind);
  expect({ok:reply.results[0].ok,old:host.get(a)?.status,launches:launches.length}).toEqual({ok:false,old:kind,launches:0});
});


for(const how of ["refused","exits before ready"] as const) it("a start that "+how+" after a Claude Code record was moved puts it back under its old id, so the old terminal can go on (review #3712)",async()=>{
  const {store,from,file,host,a,confirm,opts,changes}=await batch();
  writeFileSync(file("first-one"),JSON.stringify({sessionId:"first-one",type:"user",message:{content:"fake"}})+"\n");
  store.noteSession("claude-code","first-one",from);
  if(how==="refused") opts.fail=true; else opts.script="exit 1";
  const reply=await confirm([a]);
  expect(reply.results[0].ok).toBe(false);
  const old=host.get(a)!;
  expect(old.agentSessionId).toBe("first-one");
  expect(existsSync(file("first-one"))).toBe(true);
  expect(readFileSync(file("first-one"),"utf8")).toContain('"sessionId":"first-one"');
  expect(changes).toHaveLength(2);
  expect(changes[1]).toEqual(["claude-code",changes[0]![2],"first-one"]);
  expect(existsSync(join(store.claudeProjectsOf(store.all()["claude-code"].profiles.find((p)=>p.name==="To")!.id),"fake-repo",changes[0]![2]+".jsonl"))).toBe(false);
  expect(store.sessionProfile("claude-code",changes[0]![2]!)).toBeNull();
  expect(store.sessionProfile("claude-code","first-one")).toBe(from);
});

for(const ok of [false,true]) it("room seats follow the new one only once it is ready; one that "+(ok?"starts takes them":"fails leaves them with the old")+" (review #3715 ①)", async()=>{
  const {host,a,confirm,opts,launches}=await batch();
  const dir=mkdtempSync(join(tmpdir(),"room-follow-"));
  const rooms=new RoomStore(dir);
  const room=rooms.create({name:"test"});
  const s=rooms.seat(room.id,{terminal:a,was:{agent:"claude-code",name:"seat",cwd:dir,model:null,profile:null}});
  const seat=()=>rooms.get(room.id).seats.find(x=>x.handle===s.handle)?.terminal;
  const tick=()=>follow(rooms,host.list().map(runningOf));
  tick();
  opts.script="exec /bin/sleep 30";
  const result=confirm([a]);
  await expect.poll(()=>launches[0]&&host.get(launches[0].id)?.status).toBe("idle");
  const x=launches[0]!;
  tick();
  const early=seat();
  if(ok)await host.hook(x.id,x.hookToken,{event:"SessionStart",payload:{session_id:x.resume,source:"resume"}});
  else await host.stopped(x.id);
  const reply=await result;
  tick();
  expect({ok:reply.results[0].ok,earlyOld:early===a,afterExpected:seat()===(ok?x.id:a)}).toEqual({ok,earlyOld:true,afterExpected:true});
});

it("the old one taken away by the user while the new one starts: the move is a success all the same (review #3715 ②)", async()=>{
  const {host,a,confirm,opts,launches}=await batch();
  opts.script="exec /bin/sleep 30";
  const result=confirm([a]);
  await expect.poll(()=>launches[0]&&host.get(launches[0].id)?.status).toBe("idle");
  const x=launches[0]!;
  host.remove(a);
  await host.hook(x.id,x.hookToken,{event:"SessionStart",payload:{session_id:x.resume,source:"resume"}});
  const reply=await result;
  expect(host.isRecoverReady(x.id)).toBe(true);
  expect(reply.results[0]).toMatchObject({ok:true,terminal:x.id});
});

// Each step of a record's move that can fail (review #3717): the old one removed while the new one starts (the move
// stands), the note of whose it is not written going and coming back, the new one never ready, the old id taken
// meanwhile (the record is then said to be under the new id).
for (const how of ["removeOld","writeForward","writeBackward","timeout","conflict"] as const) it("a moved record ends where it is said to be: "+how+" (review #3717)", async()=>{
  const {host,a,store,from,changes,file,confirm,opts,launches}=await batch();
  const old="first-one";
  writeFileSync(file(old),JSON.stringify({sessionId:old,type:"user",message:{content:"fake"}})+"\n");
  store.noteSession("claude-code",old,from);
  const blockWrite=()=>mkdirSync((store as any).sessionsFile+"."+process.pid+".tmp");
  opts.script="exec /bin/sleep 30";
  if(how==="writeForward")blockWrite();
  const pending=confirm([a]);
  if(how!=="writeForward" && how!=="timeout"){
    await expect.poll(()=>launches[0]&&host.get(launches[0].id)?.status).toBe("idle");
    const x=launches[0]!;
    if(how==="removeOld"){
      host.remove(a);
      await host.hook(x.id,x.hookToken,{event:"SessionStart",payload:{session_id:x.resume,source:"resume"}});
    }else{
      if(how==="writeBackward")blockWrite();
      if(how==="conflict")writeFileSync(file(old),"new content");
      await host.stopped(x.id);
    }
  }
  const reply=(await pending).results[0];
  const next=launches[0]?.resume;
  const files=readdirSync(dirname(file(old)));
  if(how==="removeOld"){
    expect(host.isRecoverReady(launches[0]!.id)).toBe(true);
    expect(files).toContain(next+".jsonl");
    expect(reply.ok).toBe(true);
  } else if(how==="conflict"){
    expect(reply.error).toContain(next);
    expect(readFileSync(file(old),"utf8")).toBe("new content");
    expect(files).toContain(next+".jsonl");
  } else{
    expect(reply.ok).toBe(false);
    expect(files).toContain(old+".jsonl");
    if(next) expect(reply.error).not.toContain(next);
    if(changes.length) expect(changes.at(-1)?.[2]).toBe(old);
  }
},10000);

it("a single Continue As whose old terminal is taken away while the target's sign-in is asked: the started one keeps its moved record (review #3720)",async()=>{
  const {a,opts,single,file,host,launches}=await batch();
  writeFileSync(file("first-one"),JSON.stringify({sessionId:"first-one",type:"user",message:{content:"fake"}})+"\n");
  opts.during=()=>host.remove(a);
  const reply=await single();
  const x=launches[0]!;
  expect(x).toBeDefined();
  await expect.poll(()=>host.isRecoverReady(x.id)).toBe(true);
  expect(existsSync(file(x.resume!))).toBe(true);
  expect(reply.status).toBe(201);
});
