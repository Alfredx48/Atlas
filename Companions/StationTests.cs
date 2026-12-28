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
