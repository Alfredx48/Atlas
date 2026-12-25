using System.Text.Json;

namespace Glowharp;

public sealed record Change(bool? Power = null, int? Level = null, byte[]? Tone = null)
{
    public Change Merge(Change later) => new(later.Power ?? Power, later.Level ?? Level, later.Tone ?? Tone);
}
public sealed record Reading(bool? Power = null, int? Level = null, byte[]? Tone = null);

sealed class Lamp
{
    public const string Assistant = "HomeAssistant";
    public ulong Address { get; set; }
    // Null Kind is a Bluetooth bulb. Network lights have made-up addresses above the 48-bit Bluetooth range.
    public string? Kind { get; set; }
    public string? Endpoint { get; set; }
    public string? Entity { get; set; }
    public string? Secret { get; set; } // Home Assistant token, protected with DPAPI.
    [System.Text.Json.Serialization.JsonIgnore]
    public bool IsBluetooth => Kind == null && Address <= 0xFFFF_FFFF_FFFF;
    public static ulong NewNetworkAddress() => (ulong)Random.Shared.NextInt64() | 1UL << 63;
    public string Name { get; set; } = "";
    public bool? Power { get; set; }
    public int? Level { get; set; }
    public byte[]? Tone { get; set; }
    public DateTimeOffset? Seen { get; set; }
    public void Confirm(Reading r)
    {
        Power = r.Power ?? Power;
        Level = r.Level ?? Level;
        Tone = r.Tone ?? Tone;
        Seen = DateTimeOffset.Now;
    }
    public string Status => Power is null ? "Not checked" :
        (Power.Value ? "On" + (Level is int n ? $" · {n}%" : "") : "Off") + $" · {Seen:MMM d HH:mm}";
}

sealed class Library
{
    public List<Lamp> Lamps { get; set; } = [];
    public Dictionary<string, Dictionary<ulong,Change>> Saved { get; set; } = [];
    public List<int> Pins { get; set; } = [24,0,2,5,17,20];
    public static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Glowharp");
    static readonly string FileName = Path.Combine(Folder,"lights.json");
    public static Library Load() => File.Exists(FileName)
        ? JsonSerializer.Deserialize<Library>(File.ReadAllText(FileName)) ?? throw new InvalidDataException("Empty library")
        : new();
    public void Save()
    {
        Directory.CreateDirectory(Folder);
        File.WriteAllText(FileName+".tmp", JsonSerializer.Serialize(this));
        File.Move(FileName+".tmp",FileName,true);
    }
}

// Only adjacent live edits of the same selection may replace each other.
sealed class Commands
{
    public record Job(string Name, Dictionary<ulong,Change> Values, bool Live);
    readonly LinkedList<Job> jobs = new();
    public void Clear() => jobs.Clear();
    public void Add(Job next)
    {
        if (next.Live && jobs.Last?.Value is {Live:true} last && last.Values.Keys.SequenceEqual(next.Values.Keys))
        {
            foreach (var (key,value) in next.Values) last.Values[key] = last.Values[key].Merge(value);
            return;
        }
        jobs.AddLast(next);
    }
    public Job? Pop()
    {
        if (jobs.First is not {} node) return null;
        jobs.RemoveFirst();
        return node.Value;
    }
}

// Release connected lamps together. Never wait indefinitely for a missing lamp.
sealed class WriteGate(int count)
{
    readonly HashSet<ulong> ready = [];
    readonly TaskCompletionSource release = new(TaskCreationOptions.RunContinuationsAsynchronously);
    public async Task Ready(ulong address,CancellationToken token)
    {
        lock (ready)
        {
            ready.Add(address);
            if (ready.Count==count) release.TrySetResult();
        }
        try { await release.Task.WaitAsync(TimeSpan.FromMilliseconds(1500),token); }
        catch (TimeoutException) { release.TrySetResult(); }
    }
}
