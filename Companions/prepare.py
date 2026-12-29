"""Apply to source copies only. Never installs or runs a service."""
from pathlib import Path
import sys, shutil
here=Path(__file__).parent
def insert(path, anchor, text):
    data=path.read_text()
    if text in data: return
    if data.count(anchor)!=1: raise ValueError("Unexpected source version")
    path.write_text(data.replace(anchor,text+anchor))
if __name__=="__main__":
    windows,bridge=map(Path,sys.argv[1:])
    shutil.copy(here/"Station.cs",windows)
    shutil.copy(here/"StationMonitor.cs",windows)
    shutil.copy(here/"wake.js",bridge)
    insert(windows/"PhoneRemote.cs",'        if (request.Action=="list")', '''        if (request.Action=="station") return State(Station.Run(request.Scene,request.Target));
''')
    insert(bridge/"phone.js",'        else if(data.action==="tvRemote")', '''        else if(data.action==="wakePC") {
          const message=await require("./wake")(path.dirname(keyFile()));
          state={message,controllerKind:"atlas-core",homeAddress,lamps:[],scenes:[],recipes:[]};
        }
''')
    shutil.copy(here/"PrivateChat.cs",windows)
    insert(windows/"PhoneRemote.cs",'        if (request.Action=="list")', '''        if (request.Action=="privateChatModel") return State("Private chat") with { ChatText=await PrivateChat.Answer(request.Scene,token,request.Target) };
        if (request.Action=="privateChat") return State("Private chat") with { ChatText=await PrivateChat.Answer(request.Scene,token) };
''')
    server=windows/"PhoneServer.cs"
    updated=(server.read_text().replace('string? ShowID=null);','string? ShowID=null,string? ChatText=null);').replace('request.Action=="preview" ? 130','request.Action is "preview" or "privateChat" or "privateChatModel" ? 130'))
    if "string? ChatText=null" not in updated or 'or "privateChat" or "privateChatModel" ? 130' not in updated:
        raise ValueError("Incompatible phone server")
    server.write_text(updated)
    shutil.copy(here/"Nearby.cs",windows)
    remote=windows/"PhoneRemote.cs"
    code=remote.read_text()
    if "TrustedAddress(sharedHome)" not in code:
        code=code.replace("sharedHome=address;", """if(address==null) File.Delete(TrustedFile);
        else TrustedAddress(address,true);
        sharedHome=address;""").replace("var ip=sharedHome;", "var ip=TrustedAddress(sharedHome);").replace("homePhone.Dispose();","StopNearby(); homePhone.Dispose();").replace("homePhone?.Dispose();","StopNearby(); homePhone?.Dispose();").replace("            MaintainHome();","            MaintainHome();\n            if(homePhone!=null) StartNearby(homePhone.Endpoint.Address);")
        if "TrustedAddress(sharedHome)" not in code or "StartNearby(" not in code: raise ValueError("Unexpected home sharing code")
        remote.write_text(code)
    insert(bridge/"phone.js",'          if (data.action==="refresh") {', '''          if (data.action==="list") {
            const tunnel=os.networkInterfaces().tailscale0?.find(i=>i.family==="IPv4");
            if(tunnel) state.tunnelAddress=tunnel.address;
          }
''')
