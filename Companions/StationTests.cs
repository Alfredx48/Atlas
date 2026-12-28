using Glowharp;
var calls=new List<string>();
string Fake(string action,string? target){calls.Add(action);return "ok";}
foreach(var a in new[]{"sleep","restart","shutdown"}){
    Station.Run(a,null,Fake);
    if(calls.Count!=0) throw new Exception();
    Station.Run(a,"confirm-"+a,Fake);
    if(calls.Single()!=a) throw new Exception();
    calls.Clear();
}
Station.Run("unknown",null,Fake);
if(calls.Count!=0) throw new Exception();
foreach(var a in new[]{"lock","status","coding","script"}) Station.Run(a,null,Fake);
if(calls.Count!=4) throw new Exception();
Console.WriteLine("Simulated station tests passed");
var scripts=new Dictionary<string,string>{{"Check",@"C:\Approved\check.ps1"},{"Network",@"\\server\share\test.ps1"}};
if(!Station.Approved(scripts,"Check",out _) || Station.Approved(scripts,null,out _)
   || Station.Approved(scripts,"unknown",out _) || Station.Approved(scripts,"Network",out _)
   || Station.Local(@"\\?\C:\test.exe",".exe") || Station.Local("test.exe",".exe")
   || !Station.Local(@"C:\Programs\T3 Code.exe",".exe")) throw new Exception("Invalid allowlist");
