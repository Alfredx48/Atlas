using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Devices.Bluetooth;
using Windows.Devices.Bluetooth.Advertisement;
using Windows.Devices.Bluetooth.GenericAttributeProfile;
using Windows.Devices.Enumeration;
using Windows.Devices.Radios;
using Windows.Foundation;

namespace Glowharp;

// Message is always fit to show to the user.
sealed class HueException(string message, bool retry = false) : Exception(message)
{
    internal bool Retry { get; } = retry;
}

// Awaits resume on the caller's context, so call from the UI thread to get
// `confirmed` there. Failures are HueException, Forget and Dispose cancel.
sealed class HueBle : IDisposable
{
    static readonly Guid Advertised = BluetoothUuidHelper.FromShortId(0xFE0F);
    static readonly Guid ServiceId = Hue("0000"), PowerId = Hue("0002"), LevelId = Hue("0003"),
        WhiteId = Hue("0004"), XyId = Hue("0005"), StatusId = Hue("0007");
    static Guid Hue(string part) => new($"932c32bd-{part}-47a2-835a-a8d455b859dd");

    static readonly TimeSpan ScanTime = TimeSpan.FromSeconds(12), AttemptTime = TimeSpan.FromSeconds(10),
        PairTime = TimeSpan.FromSeconds(60), WarmTime = TimeSpan.FromSeconds(60),
        BackgroundWarmTime = TimeSpan.FromSeconds(20), PrewarmRetryTime = TimeSpan.FromSeconds(30);
    static readonly int[] SettleDelays = [60, 120, 240];

    const string RangeHint = "Check wall power, move closer and close Hue. Another app may be using the bulb.";
    const string PairHint = "Windows is not authorized to control this bulb. Remove it in Windows Bluetooth settings, then add it again.";
    const string RadioOff = "Bluetooth is off or unavailable. Turn it on in Windows Settings.";

    readonly Action<string> log;
    readonly object gate = new();
    readonly CancellationTokenSource shutdown = new();
    readonly Dictionary<ulong, Link> warm = new();
    readonly Dictionary<ulong, CancellationTokenSource> running = new();
    readonly Dictionary<ulong, Warmup> warming = new(); // Unfinished and not yet adopted by a command.
    readonly Dictionary<ulong, long> prewarmAfter = new(); // Tick count before which a failed bulb is left alone.
    int prewarmPauses;
    bool foreground; // The user is at the window: set by Prewarm, cleared by CancelPrewarm.
    readonly ConcurrentDictionary<ulong, BluetoothAddressType> addressTypes = new();

    public HueBle(Action<string> log) => this.log = log;

    // Opens links to paired bulbs in the background so that the next command is fast.
    // Never writes or prompts, and failures are only logged. Cheap enough to call on hover.
    public void Prewarm(IEnumerable<ulong> addresses)
    {
        var targets = addresses.Distinct().ToArray();
        lock (gate)
        {
            if (shutdown.IsCancellationRequested || prewarmPauses > 0) return;
            foreground = true;
            foreach (var address in targets)
            {
                if (warm.TryGetValue(address, out var link))
                {
                    if (link.Device.ConnectionStatus == BluetoothConnectionStatus.Connected)
                    {
                        link.Expiry?.Change(WarmTime, Timeout.InfiniteTimeSpan);
                        continue;
                    }
                    warm.Remove(address);
                    link.Dispose();
                }
                // Commands get the radio to themselves: no new warmups while any is running.
                if (running.Count > 0 || warming.ContainsKey(address)
                    || Environment.TickCount64 < prewarmAfter.GetValueOrDefault(address)) continue;
                var warmup = new Warmup();
                warming[address] = warmup;
                warmup.Opened = Task.Run(() => WarmAsync(address, warmup));
            }
        }
    }

    // Stops warmups and releases links that no command has used. Commands, and warmups
    // they have adopted, continue. Recently used links close after BackgroundWarmTime.
    public void CancelPrewarm()
    {
        lock (gate)
        {
            foreground = false;
            CancelWarmups();
            foreach (var (address, link) in warm.ToArray())
            {
                if (link.Used) link.Expiry?.Change(BackgroundWarmTime, Timeout.InfiniteTimeSpan);
                else if (warm.Remove(address)) link.Dispose();
            }
        }
    }

    // Includes bulbs already saved in the app if they are advertising.
    public async Task<Dictionary<ulong, string>> ScanAsync(CancellationToken ct)
    {
        using var pause = PausePrewarm(); // Connected bulbs may not advertise.
        using var scope = CancellationTokenSource.CreateLinkedTokenSource(ct, shutdown.Token);
        await CheckRadioAsync(scope.Token);
        var hue = new HashSet<ulong>();
        var names = new Dictionary<ulong, string>();
        var stopped = new TaskCompletionSource<BluetoothError>(TaskCreationOptions.RunContinuationsAsynchronously);
        var watcher = new BluetoothLEAdvertisementWatcher { ScanningMode = BluetoothLEScanningMode.Active };
        // Filtered here because the name often arrives in a scan response without FE0F.
        watcher.Received += (_, e) =>
        {
            lock (names)
            {
                if (!string.IsNullOrWhiteSpace(e.Advertisement.LocalName))
                    names[e.BluetoothAddress] = e.Advertisement.LocalName;
                if (!e.Advertisement.ServiceUuids.Any(id => id == Advertised || id == ServiceId)) return;
                addressTypes[e.BluetoothAddress] = e.BluetoothAddressType;
                if (hue.Add(e.BluetoothAddress)) log($"BLE found {Tag(e.BluetoothAddress)}");
            }
        };
        watcher.Stopped += (_, e) => stopped.TrySetResult(e.Error);
        try
        {
            watcher.Start();
            var error = await stopped.Task.WaitAsync(ScanTime, scope.Token);
            log($"BLE scan stopped: {error}");
            throw new HueException(error == BluetoothError.RadioNotAvailable ? RadioOff : "Windows stopped the Bluetooth scan. Try again.");
        }
        catch (TimeoutException) { } // The scan ran its full time.
        catch (COMException e) { throw Explain(e); }
        finally
        {
            try { watcher.Stop(); } catch (Exception e) { log($"BLE scan stop: {e.Message}"); }
        }
        lock (names) return hue.ToDictionary(a => a, a => names.GetValueOrDefault(a, "Hue bulb"));
    }

    // The only path that can show a Windows pairing prompt. The prompt is never retried.
    public async Task PairAsync(ulong address, CancellationToken ct)
    {
        using var pause = PausePrewarm();
        using var scope = CancellationTokenSource.CreateLinkedTokenSource(ct, shutdown.Token);
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(scope.Token);
        limit.CancelAfter(PairTime);
        try
        {
            await CheckRadioAsync(limit.Token);
            if (await PairedIdAsync(address, limit.Token) is null)
            {
                using var device = await Bounded(addressTypes.TryGetValue(address, out var type)
                    ? BluetoothLEDevice.FromBluetoothAddressAsync(address, type)
                    : BluetoothLEDevice.FromBluetoothAddressAsync(address), limit.Token)
                    ?? throw new HueException("Windows can’t find this bulb. Move closer and scan again.");
                var result = await Bounded(device.DeviceInformation.Pairing.PairAsync(), limit.Token);
                log($"BLE pair {Tag(address)}: {result.Status}");
                if (result.Status is not (DevicePairingResultStatus.Paired or DevicePairingResultStatus.AlreadyPaired))
                    throw new HueException($"Pairing failed ({result.Status}). Stay close and accept the Windows prompt. " +
                        "If the bulb is paired with a phone, make it discoverable in the Hue app first.");
            }
        }
        catch (OperationCanceledException) when (!scope.IsCancellationRequested)
        {
            throw new HueException("Pairing timed out. Stay close, try again and accept the Windows prompt.");
        }
        catch (Exception e) when (IsBluetooth(e))
        {
            scope.Token.ThrowIfCancellationRequested();
            throw Explain(e);
        }
        // A protected read proves that the bond works.
        await RunAsync(address, async (link, token) => { await ReadPowerAsync(link, token); }, ct);
    }

    // Order is power, tone, level. A failure can follow fields already confirmed.
    public Task ApplyAsync(ulong address, Change change, Action<Reading> confirmed, CancellationToken ct, WriteGate? batch = null)
    {
        if (change.Level is < 1 or > 100) throw new ArgumentOutOfRangeException(nameof(change), "Level must be 1 to 100.");
        if (change.Tone is { } tone && !(tone.Length == 2 ? IsWhite(tone) : IsXy(tone)))
            throw new ArgumentException("Tone must be a valid mired or xy value.", nameof(change));
        if (change.Power == false && (change.Level ?? change.Tone?.Length) is not null)
            throw new ArgumentException("Turning off cannot be combined with tone or level.", nameof(change));
        return RunAsync(address, async (link, token) =>
        {
            if (change is { Power: null, Level: null, Tone: null })
                await RefreshAsync(link, confirmed, token);
            else
            {
                if (batch != null) await batch.Ready(address, token);
                token.ThrowIfCancellationRequested();
                await WriteAsync(link, change, confirmed, token);
            }
        }, ct);
    }

    // Cancels work on this bulb and disconnects. The Windows pairing is kept.
    public void Forget(ulong address)
    {
        lock (gate)
        {
            if (running.TryGetValue(address, out var active)) active.Cancel();
            if (warming.Remove(address, out var warmup)) warmup.Stop.Cancel();
            if (warm.Remove(address, out var link)) link.Dispose();
            prewarmAfter.Remove(address);
        }
    }

    public void Dispose()
    {
        lock (gate)
        {
            shutdown.Cancel(); // Left undisposed: operations may still be unwinding.
            CancelWarmups();
            foreach (var link in warm.Values) link.Dispose();
            warm.Clear();
        }
    }

    async Task RunAsync(ulong address, Func<Link, CancellationToken, Task> work, CancellationToken ct)
    {
        var op = CancellationTokenSource.CreateLinkedTokenSource(ct, shutdown.Token);
        lock (gate) running[address] = op;
        try
        {
            for (var attempt = 1; ; attempt++)
            {
                using var limit = CancellationTokenSource.CreateLinkedTokenSource(op.Token);
                limit.CancelAfter(AttemptTime);
                Link? link = null;
                try
                {
                    link = TakeWarm(address) ?? await AdoptAsync(address, limit.Token) ?? await OpenAsync(address, limit.Token);
                    await work(link, limit.Token);
                    link.Used = true;
                    KeepWarm(address, link, op.Token);
                    link = null;
                    return;
                }
                catch (Exception e) when (IsBluetooth(e))
                {
                    op.Token.ThrowIfCancellationRequested();
                    log($"BLE {Tag(address)} attempt {attempt}: {e.GetType().Name} 0x{e.HResult:X8} {e.Message}");
                    var error = Explain(e);
                    if (attempt == 2 || !error.Retry) throw error;
                }
                finally { link?.Dispose(); }
                await Task.Delay(1000, op.Token);
            }
        }
        finally
        {
            lock (gate)
            {
                if (running.GetValueOrDefault(address) == op) running.Remove(address);
                op.Dispose();
            }
        }
    }

    async Task<Link?> WarmAsync(ulong address, Warmup warmup)
    {
        Link? link = null;
        try { link = await OpenAsync(address, warmup.Stop.Token); }
        catch (Exception e) { log($"BLE prewarm {Tag(address)}: {e.GetType().Name} {e.Message}"); }
        lock (gate)
        {
            if (warmup.Adopted) return link; // The command owns it now. Null makes it open its own.
            if (warming.GetValueOrDefault(address) != warmup) { link?.Dispose(); return null; } // Canceled.
            warming.Remove(address);
            if (link is not null) KeepWarm(address, link, shutdown.Token);
            else prewarmAfter[address] = Environment.TickCount64 + (long)PrewarmRetryTime.TotalMilliseconds;
            return null;
        }
    }

    // Takes over an unfinished warmup, so that a bulb never gets two connection attempts at once.
    async Task<Link?> AdoptAsync(ulong address, CancellationToken ct)
    {
        Warmup? warmup;
        lock (gate)
        {
            if (!warming.Remove(address, out warmup)) return TakeWarm(address); // May have finished since the first lookup.
            warmup.Adopted = true;
            warmup.Stop.CancelAfter(Timeout.InfiniteTimeSpan); // The command's own limit applies instead.
        }
        log($"BLE {Tag(address)} joined prewarm");
        using var stop = ct.Register(warmup.Stop.Cancel);
        return await warmup.Opened;
    }

    // Call with the gate held. Canceling can finish a warmup inline, so empty the list first.
    void CancelWarmups()
    {
        var stopping = warming.Values.ToArray();
        warming.Clear();
        foreach (var warmup in stopping) warmup.Stop.Cancel();
    }

    IDisposable PausePrewarm()
    {
        lock (gate)
        {
            prewarmPauses++;
            CancelPrewarm();
        }
        return new Resume(this);
    }

    // An operation owns its link: warm links are taken out while in use.
    Link? TakeWarm(ulong address)
    {
        lock (gate)
        {
            if (!warm.Remove(address, out var link)) return null;
            link.Expiry?.Dispose();
            link.Expiry = null;
            if (link.Device.ConnectionStatus == BluetoothConnectionStatus.Connected) return link;
            link.Dispose();
            return null;
        }
    }

    void KeepWarm(ulong address, Link link, CancellationToken op)
    {
        lock (gate)
        {
            if (op.IsCancellationRequested) { link.Dispose(); return; }
            warm[address] = link;
            prewarmAfter.Remove(address);
            // Release idle bulbs so that Hue and the iPhone app can connect.
            link.Expiry = new System.Threading.Timer(_ =>
            {
                lock (gate)
                {
                    if (warm.GetValueOrDefault(address) != link || link.Expiry is null) return;
                    warm.Remove(address);
                    link.Dispose();
                }
            }, null, foreground ? WarmTime : BackgroundWarmTime, Timeout.InfiniteTimeSpan);
        }
    }

    async Task<Link> OpenAsync(ulong address, CancellationToken ct)
    {
        await CheckRadioAsync(ct);
        var id = await PairedIdAsync(address, ct)
            ?? throw new HueException("This bulb is not paired with Windows. Scan and add it again.");
        var device = await Bounded(BluetoothLEDevice.FromIdAsync(id), ct)
            ?? throw new HueException("Windows couldn’t open this bulb. " + RangeHint, true);
        var link = new Link(device);
        try
        {
            link.Session = await Bounded(GattSession.FromDeviceIdAsync(device.BluetoothDeviceId), ct);
            if (link.Session.CanMaintainConnection) link.Session.MaintainConnection = true;
            var services = await Bounded(device.GetGattServicesForUuidAsync(ServiceId, BluetoothCacheMode.Uncached), ct);
            Check(services.Status, services.ProtocolError);
            link.Service = services.Services.FirstOrDefault()
                ?? throw new HueException("No Hue light service found. Try another bulb.", true);
            var found = await Bounded(link.Service.GetCharacteristicsAsync(BluetoothCacheMode.Uncached), ct);
            Check(found.Status, found.ProtocolError);
            foreach (var item in found.Characteristics) link.Controls[item.Uuid] = item;
            if (!link.Can(PowerId, true)) throw new HueException("This bulb doesn’t support confirmed power reads and writes.");
            log($"BLE connected {Tag(address)}");
            return link;
        }
        catch { link.Dispose(); throw; }
    }

    async Task WriteAsync(Link link, Change change, Action<Reading> confirmed, CancellationToken ct)
    {
        var toneId = change.Tone?.Length == 2 ? WhiteId : XyId;
        // Check support first so an impossible look never switches the bulb.
        if (change.Tone is not null && !link.Can(toneId, true) || change.Level is not null && !link.Can(LevelId, true))
            throw new HueException("This bulb doesn’t support the selected setting.");

        if (change.Power is { } on)
        {
            var hasLook = change.Tone is not null || change.Level is not null;
            if (!hasLook || await ReadPowerAsync(link, ct) != on)
            {
                await WriteValueAsync(link, PowerId, [(byte)(on ? 1 : 0)], ct);
                await VerifyAsync(async () => await ReadPowerAsync(link, ct) == on, ct);
            }
            confirmed(new Reading(Power: on));
        }
        // Report the requested value: readings differ slightly from rounding in the bulb.
        if (change.Tone is { } tone)
        {
            await WriteValueAsync(link, toneId, tone, ct);
            await VerifyAsync(async () => Matches(await ReadValueAsync(link, toneId, ct), tone, tone.Length == 2 ? 2 : 900), ct);
            confirmed(new Reading(Tone: [.. tone]));
        }
        if (change.Level is { } level)
        {
            var raw = (byte)Math.Clamp(Math.Round(level * 2.54, MidpointRounding.AwayFromZero), 1, 254);
            await WriteValueAsync(link, LevelId, [raw], ct);
            await VerifyAsync(async () => await ReadValueAsync(link, LevelId, ct) is [var got] && Math.Abs(got - raw) <= 1, ct);
            confirmed(new Reading(Level: level));
        }
    }

    async Task RefreshAsync(Link link, Action<Reading> confirmed, CancellationToken ct)
    {
        var on = await ReadPowerAsync(link, ct);
        confirmed(new Reading(Power: on));
        if (link.Can(LevelId))
        {
            if (await ReadValueAsync(link, LevelId, ct) is [>= 1 and <= 254 and var raw])
                confirmed(new Reading(Level: Math.Clamp((int)Math.Round(raw / 2.54), 1, 100)));
            else if (on) throw new HueException("Brightness unconfirmed. Try again.", true);
        }
        byte[]? tone = link.Can(WhiteId) ? await ReadValueAsync(link, WhiteId, ct) : null;
        // FFFF means that the bulb is in color mode.
        if (tone is null or [255, 255] && link.Can(XyId)) tone = await ReadValueAsync(link, XyId, ct);
        if (tone is null) return;
        if (tone.Length == 2 ? IsWhite(tone) : IsXy(tone)) confirmed(new Reading(Tone: tone));
        else if (on) throw new HueException("Color unconfirmed. Wait for the scene to settle.", true);
    }

    async Task<bool> ReadPowerAsync(Link link, CancellationToken ct)
    {
        if (await ReadValueAsync(link, PowerId, ct) is [<= 1 and var value]) return value == 1;
        if (link.Can(StatusId) && StatusPower(await ReadValueAsync(link, StatusId, ct)) is { } on) return on;
        throw new HueException("Power unconfirmed. Close Hue and try again.", true);
    }

    // Combined status is tag, length, payload. Validate the whole packet before using tag 1.
    static bool? StatusPower(byte[] data)
    {
        bool? state = null;
        for (var i = 0; i < data.Length;)
        {
            if (i + 2 > data.Length || i + 2 + data[i + 1] > data.Length) return null;
            int tag = data[i], length = data[i + 1];
            if (tag == 1)
            {
                if (state is not null || length != 1 || data[i + 2] is not (0 or 1 or 255)) return null;
                state = data[i + 2] != 0;
            }
            i += 2 + length;
        }
        return state;
    }

    // Some bulbs report the old value while fading.
    static async Task VerifyAsync(Func<Task<bool>> matches, CancellationToken ct)
    {
        foreach (var delay in SettleDelays)
        {
            if (await matches()) return;
            await Task.Delay(delay, ct);
        }
        if (!await matches()) throw new HueException("The bulb didn’t confirm the change. Close Hue and try again.", true);
    }

    static async Task<byte[]> ReadValueAsync(Link link, Guid id, CancellationToken ct)
    {
        var result = await Bounded(link.Controls[id].ReadValueAsync(BluetoothCacheMode.Uncached), ct);
        Check(result.Status, result.ProtocolError);
        return result.Value is { Length: > 0 } value ? value.ToArray() : [];
    }

    static async Task WriteValueAsync(Link link, Guid id, byte[] data, CancellationToken ct)
    {
        var result = await Bounded(link.Controls[id].WriteValueWithResultAsync(data.AsBuffer(), GattWriteOption.WriteWithResponse), ct);
        Check(result.Status, result.ProtocolError);
    }

    static void Check(GattCommunicationStatus status, byte? code)
    {
        if (status == GattCommunicationStatus.Success) return;
        // ATT 5, 8, 12 and 15: insufficient authentication, authorization or encryption.
        if (status == GattCommunicationStatus.ProtocolError && code is 5 or 8 or 12 or 15) throw new HueException(PairHint);
        if (status == GattCommunicationStatus.AccessDenied)
            throw new HueException("Windows denied access to this bulb. Close other lighting apps and check Bluetooth permissions.");
        throw new HueException(status == GattCommunicationStatus.Unreachable
            ? "Couldn’t reach the bulb. " + RangeHint
            : $"The bulb rejected the request (code {code}). Try again.", true);
    }

    static async Task CheckRadioAsync(CancellationToken ct)
    {
        try
        {
            var adapter = await Bounded(BluetoothAdapter.GetDefaultAsync(), ct) ?? throw new HueException(RadioOff);
            if (!adapter.IsLowEnergySupported || !adapter.IsCentralRoleSupported)
                throw new HueException("This PC’s Bluetooth adapter doesn’t support Bluetooth Low Energy.");
            // Null when the process and Windows architectures differ. Let the operation decide then.
            if (await Bounded(adapter.GetRadioAsync(), ct) is { } radio && radio.State != RadioState.On)
                throw new HueException(RadioOff);
        }
        catch (COMException e) { throw Explain(e); }
    }

    // Looks up Windows' stored pairings, without a radio scan. Keeps the address type too.
    static async Task<string?> PairedIdAsync(ulong address, CancellationToken ct)
    {
        var suffix = "-" + string.Join(":", Enumerable.Range(0, 6).Select(i => $"{(address >> (40 - 8 * i)) & 0xFF:x2}"));
        var paired = await Bounded(DeviceInformation.FindAllAsync(BluetoothLEDevice.GetDeviceSelectorFromPairingState(true)), ct);
        return paired.FirstOrDefault(d => d.Id.EndsWith(suffix, StringComparison.OrdinalIgnoreCase))?.Id;
    }

    // WaitAsync keeps the limit even if a Windows call is slow to cancel.
    // A result that arrives after that is released, or it could hold the connection open.
    static async Task<T> Bounded<T>(IAsyncOperation<T> operation, CancellationToken ct)
    {
        var task = operation.AsTask(ct);
        try { return await task.WaitAsync(ct); }
        catch (OperationCanceledException)
        {
            _ = task.ContinueWith(late =>
            {
                if (late.Result is GattDeviceServicesResult { Services: { } services })
                    foreach (var service in services) service.Dispose();
                else (late.Result as IDisposable)?.Dispose();
            }, CancellationToken.None, TaskContinuationOptions.OnlyOnRanToCompletion, TaskScheduler.Default);
            throw;
        }
    }

    static bool IsBluetooth(Exception e) => e is HueException or OperationCanceledException or COMException
        or InvalidOperationException or UnauthorizedAccessException;

    static HueException Explain(Exception e) => e switch
    {
        HueException known => known,
        OperationCanceledException => new("Timed out. " + RangeHint, true),
        UnauthorizedAccessException => new(PairHint),
        // Device not ready, or not connected.
        COMException { HResult: unchecked((int)0x800710DF) or unchecked((int)0x8007048F) } => new(RadioOff, true),
        // The same ATT codes as in Check.
        COMException { HResult: unchecked((int)0x80650005) or unchecked((int)0x80650008)
            or unchecked((int)0x8065000C) or unchecked((int)0x8065000F) } => new(PairHint),
        _ => new("Bluetooth connection failed. " + RangeHint, true),
    };

    static int Word(byte[] data, int i) => data[i] | data[i + 1] << 8;
    static bool IsWhite(byte[] data) => data.Length == 2 && Word(data, 0) is >= 153 and <= 500;
    static bool IsXy(byte[] data) => data.Length == 4 && Word(data, 2) > 0 && Word(data, 0) + Word(data, 2) <= 65535;
    static bool Matches(byte[] got, byte[] want, int tolerance)
    {
        if (got.Length != want.Length) return false;
        for (var i = 0; i < want.Length; i += 2)
            if (Math.Abs(Word(got, i) - Word(want, i)) > tolerance) return false;
        return true;
    }

    static string Tag(ulong address) => $"{address & 0xFFFF:X4}";

    sealed class Warmup
    {
        // Left undisposed: a command may still cancel it after it finishes.
        public CancellationTokenSource Stop { get; } = new(AttemptTime);
        public Task<Link?> Opened = null!;
        public bool Adopted;
    }

    sealed class Resume(HueBle owner) : IDisposable
    {
        public void Dispose() { lock (owner.gate) owner.prewarmPauses--; }
    }

    sealed class Link(BluetoothLEDevice device) : IDisposable
    {
        public BluetoothLEDevice Device { get; } = device;
        public GattSession? Session;
        public GattDeviceService? Service;
        public System.Threading.Timer? Expiry;
        public bool Used; // A command has succeeded on it.
        public Dictionary<Guid, GattCharacteristic> Controls { get; } = new();

        public bool Can(Guid id, bool write = false) => Controls.TryGetValue(id, out var item)
            && item.CharacteristicProperties.HasFlag(GattCharacteristicProperties.Read)
            && (!write || item.CharacteristicProperties.HasFlag(GattCharacteristicProperties.Write));

        // Windows disconnects only after all three are released.
        public void Dispose()
        {
            Expiry?.Dispose();
            Service?.Dispose();
            Session?.Dispose();
            Device.Dispose();
        }
    }
}
