const test=require("node:test"),assert=require("node:assert/strict");
const fs=require("node:fs"),os=require("node:os"),path=require("node:path");
test("only configured Ethernet address can be woken",async t=>{
 const dir=fs.mkdtempSync(path.join(os.tmpdir(),"wake-"));
 t.after(()=>fs.rmSync(dir,{recursive:true}));
 let packet;
 const wake=()=>require("./wake")(dir,async b=>{packet=b;});
 await wake();
 assert.equal(packet,undefined);
 fs.writeFileSync(path.join(dir,"desktop.mac"),"02:00:00:00:00:01");
 await wake();
 assert.equal(packet.toString("hex"),"ff".repeat(6)+"020000000001".repeat(16));
});
