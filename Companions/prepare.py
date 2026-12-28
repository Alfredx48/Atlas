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
    shutil.copy(here/"wake.js",bridge)
    insert(windows/"PhoneRemote.cs",'        if (request.Action=="list")', '''        if (request.Action=="station") return State(Station.Run(request.Scene,request.Target));
''')
    insert(bridge/"phone.js",'        else if(data.action==="tvRemote")', '''        else if(data.action==="wakePC") {
          const message=await require("./wake")(path.dirname(keyFile()));
          state={message,controllerKind:"atlas-core",homeAddress,lamps:[],scenes:[],recipes:[]};
        }
''')
