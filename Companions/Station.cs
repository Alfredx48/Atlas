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

    static readonly PowerTimer timer = new();
    static readonly object gate = new();
    static string? running, lastResult, powerResult;
    static bool powerPending;
    static long? powerResultAt, scriptResultAt;

    internal static string PowerOutcome(string action, Func<int?> execute) {
        string label = action == "restart" ? "Restart" : "Shutdown";
        try {
            return execute() switch {
                null => $"{label} outcome unknown. Check Windows before retrying.",
                0 => $"{label} accepted by Windows. Completion unverified.",
                int code => $"{label} failed. Windows exit code {code}."
            };
        } catch(System.ComponentModel.Win32Exception error) {
            return $"{label} failed to launch. Windows error {error.NativeErrorCode}.";
        } catch(Exception) {
            return $"{label} outcome unknown. Check Windows before retrying.";
        }
    }
    static bool Coding() {
        try {
            string file = File.ReadAllText(Path.Combine(Folder,"coding.txt")).Trim();
            foreach(var process in Process.GetProcessesByName(Path.GetFileNameWithoutExtension(file))) {
                using(process) {
                    if(string.Equals(process.MainModule?.FileName,file,StringComparison.OrdinalIgnoreCase)) return true;
                }
            }
        } catch(Exception) {}
        return false;
    }
    static string LaunchScript(ProcessStartInfo info,string title) {
        lock(gate) {
            if(running != null) return "Another script is running.";
            running = title;
            lastResult = null;
            _ = Task.Run(async () => {
                bool success = false;
                try {
                    using var process = Process.Start(info);
                    if(process != null) {
                        await process.WaitForExitAsync();
                        success = process.ExitCode == 0;
                    }
                } catch(Exception) {}
                finally {
                    lock(gate) {
                        running = null;
                        scriptResultAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                        lastResult = title + (success ? " completed." : " failed. Check the script on Windows.");
                    }
                }
            });
            return title + " started.";
        }
    }
    public static string Run(string? name,string? target,Func<string,string?,string>? simulated=null)
    {
        if(name is not ("status" or "lock" or "sleep" or "restart" or "shutdown" or "coding" or "script" or "schedule" or "cancelTimer"))
            return "Unknown PC action.";
        if(name is ("sleep" or "restart" or "shutdown") && target!="confirm-"+name) return "Confirmation required.";
        try {
            if(name=="schedule" && !PowerTimer.Parse(target,out _,out _)) return "Confirmed sleep or shutdown and 1–1440 minutes required.";
            if(simulated!=null) return simulated(name,target);
            if(name=="status") {
                lock(gate) return JsonSerializer.Serialize(new {uptime=Environment.TickCount64/60000,scripts=Scripts().Keys,
                    metrics=StationMonitor.Sample(),coding=Coding(),timer=timer.Pending,running,lastResult,powerResult,powerResultAt,scriptResultAt});
            }
            if(name=="schedule") {
                PowerTimer.Parse(target,out var confirmed,out var minutes);
                return timer.Schedule(confirmed[8..],minutes,action=>Run(action,"confirm-"+action));
            }
            if(name=="cancelTimer") return timer.Cancel(target)?"Timer canceled.":"Timer changed or already finished.";
            if(name is "shutdown" or "sleep" or "restart" && timer.Pending != null) return "Cancel the existing timer first.";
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
                return LaunchScript(start,target!);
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
                lock(gate) {
                    if(powerPending) return "A power request is already pending.";
                    powerPending = true;
                    powerResult = null;
                }
                _ = Task.Run(async () => {
                    await Task.Delay(1500);
                    var outcome = PowerOutcome(name, () => {
                        using var process = Process.Start(start);
                        return process != null && process.WaitForExit(5000) ? process.ExitCode : null;
                    });
                    lock(gate) {
                        powerResultAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
                        powerResult = outcome;
                        powerPending = false;
                    }
                });
                return "Power change queued. Check status to verify.";
            }
            using var launched=Process.Start(start);
            return launched==null?"Launch failed.":"Request sent to Windows.";
        } catch(Exception) {return "Action unavailable. Check Atlas Desktop configuration.";}
    }
}
