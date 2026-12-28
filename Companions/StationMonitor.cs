using System.Diagnostics;
using System.Globalization;
using System.Runtime.InteropServices;

namespace Glowharp;

internal sealed class PowerTimer
{
    readonly object gate = new();
    internal record Plan(string action, long deadline);
    Plan? current;
    public Plan? Pending { get { lock(gate) return current; } }
    public static bool Parse(string? target, out string action, out int minutes)
    {
        var parts = target?.Split(':');
        action = parts?[0] ?? "";
        minutes = 0;
        return parts?.Length == 2 && action is "confirm-sleep" or "confirm-shutdown"
            && int.TryParse(parts[1], NumberStyles.None, CultureInfo.InvariantCulture, out minutes)
            && minutes is >= 1 and <= 1440;
    }
    public bool Set(Plan plan) {
        lock(gate) {
            if(current != null) return false;
            current = plan;
            return true;
        }
    }
    public bool Cancel(string? deadline) {
        lock(gate) {
            if(current == null || current.deadline.ToString(CultureInfo.InvariantCulture) != deadline) return false;
            current = null;
            return true;
        }
    }
    public bool Due(Plan plan,long now) {
        lock(gate) {
            if(!ReferenceEquals(current,plan) || now < plan.deadline) return false;
            current = null;
            return now - plan.deadline < 30;
        }
    }
    public string Schedule(string action, int minutes, Action<string> run) {
        var plan = new Plan(action,DateTimeOffset.UtcNow.AddMinutes(minutes).ToUnixTimeSeconds());
        if(!Set(plan)) return "Cancel the existing timer first.";
        _ = Task.Run(async () => {
            while(ReferenceEquals(Pending,plan)) {
                await Task.Delay(1000);
                if(Due(plan,DateTimeOffset.UtcNow.ToUnixTimeSeconds())) run(action);
            }
        });
        return "Power timer set. Keep Atlas Desktop running.";
    }
}

internal static class StationMonitor
{
    [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out ulong idle,out ulong kernel,out ulong user);
    [StructLayout(LayoutKind.Sequential)]
    struct Memory {
        public uint length, load;
        public ulong total, available, page, freePage, virtualSize, freeVirtual, extended;
    }
    [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx(ref Memory status);
    static readonly object gate = new();
    static ulong lastTotal, lastIdle;
    static int? cpu;
    static long sampled, nextGpu;
    static (int? utilization, double? temperature) gpu;
    static async Task ReadGpu(string path) {
        (int?, double?) reading = (null,null);
        try {
            using var process = Process.Start(new ProcessStartInfo(path,"--query-gpu=utilization.gpu,temperature.gpu --format=csv,noheader,nounits") {
                UseShellExecute=false,CreateNoWindow=true,RedirectStandardOutput=true
            });
            if(process == null) return;
            using var timeout = new CancellationTokenSource(3000);
            try { await process.WaitForExitAsync(timeout.Token); }
            catch(OperationCanceledException) { process.Kill(); return; }
            var fields = process.StandardOutput.ReadLine()?.Split(',');
            if(process.ExitCode == 0 && fields?.Length == 2) {
                if(int.TryParse(fields[0],out int use)) reading.Item1 = use;
                if(double.TryParse(fields[1],CultureInfo.InvariantCulture,out double temp) && double.IsFinite(temp)) reading.Item2 = temp;
            }
        } catch(Exception) { Trace.TraceWarning("GPU reading unavailable."); }
        finally { lock(gate) gpu = reading; }
    }
    public static object Sample() {
        lock(gate) {
            var now = Environment.TickCount64;
            if(now - sampled >= 500 && GetSystemTimes(out var idle,out var kernel,out var user)) {
                var total = kernel + user;
                cpu = lastTotal > 0 && total > lastTotal && now - sampled < 30000
                    ? Math.Clamp((int)Math.Round(100d*(1d-(double)(idle-lastIdle)/(total-lastTotal))),0,100) : null;
                lastIdle = idle; lastTotal = total; sampled = now;
            }
            if(now >= nextGpu) {
                if(now - nextGpu > 15000) gpu = default;
                nextGpu = now + 5000;
                var path = Path.Combine(Environment.SystemDirectory,"nvidia-smi.exe");
                if(File.Exists(path)) _ = Task.Run(()=>ReadGpu(path));
            }
            var mem = new Memory {length=(uint)Marshal.SizeOf<Memory>()};
            bool ok = GlobalMemoryStatusEx(ref mem);
            long? free = null;
            try { free = new DriveInfo(Path.GetPathRoot(Environment.SystemDirectory)!).AvailableFreeSpace; }
            catch(IOException) {}
            return new {cpu,gpu=gpu.utilization,temperature=gpu.temperature,ram=ok?(uint?)mem.load:null,free};
        }
    }
}
