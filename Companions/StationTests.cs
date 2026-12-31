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
calls.Clear();
foreach(var t in new[]{"shutdown:10","confirm-shutdown:0","confirm-sleep:1441","confirm-restart:20","confirm-sleep:5:2",null})
    Station.Run("schedule",t,Fake);
if(calls.Count!=0) throw new Exception("Unconfirmed timer");
Station.Run("schedule","confirm-sleep:5",Fake);
if(calls.Single()!="schedule") throw new Exception("Timer");
var timer=new PowerTimer();
var plan=new PowerTimer.Plan("sleep",100);
if(!timer.Set(plan)||timer.Set(plan)||timer.Cancel("99")||timer.Due(plan,99)||!timer.Cancel("100")||timer.Due(plan,100)) throw new Exception("Cancellation");
if(!timer.Set(plan)||timer.Due(plan,150)||timer.Pending!=null) throw new Exception("Stale timer");
if(!timer.Set(plan)||!timer.Due(plan,101)||timer.Due(plan,102)) throw new Exception("Timer must fire once");
Console.WriteLine("Timer tests passed");

foreach(var action in new[]{"shutdown","restart"}) {
    int attempts = 0;
    string result = Station.PowerOutcome(action, () => { attempts++; return 5; });
    if(attempts != 1 || !result.Contains("exit code 5")) throw new Exception("Missing failure or repeated request");
    if(!Station.PowerOutcome(action, () => 0).Contains("Completion unverified")) throw new Exception("False completion");
    if(!Station.PowerOutcome(action, () => null).Contains("unknown")) throw new Exception("Timeout");
    if(!Station.PowerOutcome(action, () => throw new System.ComponentModel.Win32Exception(2)).Contains("Windows error 2")) throw new Exception("Launch failure");
    if(!Station.PowerOutcome(action, () => throw new Exception("private")).Contains("unknown")) throw new Exception("Unexpected error");
}
Console.WriteLine("Simulated power outcomes passed");
