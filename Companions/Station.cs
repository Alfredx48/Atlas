using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace Glowharp;

internal static class Station
{
    [DllImport("user32.dll")] static extern bool LockWorkStation();
    [DllImport("PowrProf.dll")] static extern bool SetSuspendState(bool hibernate, bool force, bool disableWake);

    static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Atlas","Station");
    internal static bool Local(string? file,string suffix) =>
        file is {Length:>3} && char.IsAsciiLetter(file[0]) && file[1]==':' && file[2]=='\\'
        && !file[2..].Contains(':') && file.EndsWith(suffix,StringComparison.OrdinalIgnoreCase);
    internal static bool Approved(Dictionary<string,string> scripts,string? name,out string path) {
        path="";
        if(name==null || !scripts.TryGetValue(name,out var value) || !Local(value,".ps1")) return false;
        path=value;
        return true;
    }
    static Dictionary<string,string> Scripts()
    {
        string file=Path.Combine(Folder,"approved.json");
        if(!File.Exists(file)) return new();
        var approved=JsonSerializer.Deserialize<Dictionary<string,string>>(File.ReadAllText(file)) ?? new();
        return approved.Where(p=>p.Key.Length is >0 and <=48 && Local(p.Value,".ps1")
            && p.Value.EndsWith(".ps1",StringComparison.OrdinalIgnoreCase) && File.Exists(p.Value))
            .ToDictionary(p=>p.Key,p=>p.Value);
    }

    public static string Run(string? name,string? target,Func<string,string?,string>? simulated=null)
    {
        if(name is not ("status" or "lock" or "sleep" or "restart" or "shutdown" or "coding" or "script"))
            return "Unknown PC action.";
        if(name is ("sleep" or "restart" or "shutdown") && target!="confirm-"+name) return "Confirmation required.";
        try {
            if(simulated!=null) return simulated(name,target);
            if(name=="status") return JsonSerializer.Serialize(new {uptime=Environment.TickCount64/60000,scripts=Scripts().Keys});
            if(name=="lock") return LockWorkStation()?"Lock requested.":"Could not lock.";
            if(name=="sleep") {
                _ = Task.Run(async () => { await Task.Delay(1500); SetSuspendState(false,false,false); });
                return "Sleep queued. Check status later to verify.";
            }
            ProcessStartInfo start=new() {UseShellExecute=false,CreateNoWindow=true};
            if(name=="script") {
                if(!Approved(Scripts(),target,out var file)) return "Script not approved.";
                start.FileName=Path.Combine(Environment.SystemDirectory,"WindowsPowerShell","v1.0","powershell.exe");
                foreach(var arg in new[]{"-NoProfile","-NonInteractive","-File",file}) start.ArgumentList.Add(arg);
            } else if(name=="coding") {
                string file=File.ReadAllText(Path.Combine(Folder,"coding.txt")).Trim();
                if(!Local(file,".exe") || !File.Exists(file) || !file.EndsWith(".exe",StringComparison.OrdinalIgnoreCase))
                    return "Configure T3 Code on this PC.";
                start.FileName=file;
            } else {
                start.FileName=Path.Combine(Environment.SystemDirectory,"shutdown.exe");
                foreach(var arg in new[]{name=="restart"?"/r":"/s","/t","0"}) start.ArgumentList.Add(arg);
            }
            if(name is "restart" or "shutdown") {
                _ = Task.Run(async () => {
                    await Task.Delay(1500);
                    try { using var process=Process.Start(start); }
                    catch(Exception) { Trace.TraceWarning("Windows power request failed."); }
                });
                return "Power change queued. Check status to verify.";
            }
            using var launched=Process.Start(start);
            if(name=="script" && launched!=null && launched.WaitForExit(800))
                return launched.ExitCode==0?"Script completed.":"Script failed. Check Windows execution policy and script permissions.";
            return launched==null?"Launch failed.":"Request sent to Windows.";
        } catch(Exception) {return "Action unavailable. Check Atlas Desktop configuration.";}
    }
}
