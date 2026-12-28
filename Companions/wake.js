"use strict";
const fs=require("node:fs");
const path=require("node:path");
const dgram=require("node:dgram");

// Called only in the phone-key branch of the authenticated Core listener.
async function wake(directory, transmit=send) {
  try {
    const mac=fs.readFileSync(path.join(directory,"desktop.mac"),"utf8").trim();
    if(!/^([a-f0-9]{2}:){5}[a-f0-9]{2}$/i.test(mac)) throw Error();
    const address=Buffer.from(mac.replaceAll(":",""),"hex");
    await transmit(Buffer.concat([Buffer.alloc(6,255),...Array(16).fill(address)]));
    return "Wake packet sent. Check status after Windows starts.";
  } catch {return "Wake unavailable. Check the Ethernet address on Core.";}
}
function send(bytes) {
  return new Promise((resolve,reject)=>{
    const socket=dgram.createSocket("udp4");
    socket.once("error",e=>{socket.close();reject(e);});
    socket.bind(0,()=>{
      try {
        socket.setBroadcast(true);
        socket.send(bytes,9,"255.255.255.255",error=>{socket.close();error?reject(error):resolve();});
      } catch(e){socket.close();reject(e);}
    });
  });
}
module.exports=wake;
