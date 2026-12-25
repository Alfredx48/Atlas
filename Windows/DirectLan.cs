#nullable enable

using System;
using System.Buffers.Binary;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Globalization;
using System.Linq;
using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Channels;
using System.Threading.Tasks;

namespace Glowharp;

internal static class DirectLan
{
    private const int WizPort = 38899;
    private const int LifxPort = 56700;
    private const int GoveeCommandPort = 4003;
    private const int GoveeListenPort = 4002;

    private const int LifxHeaderSize = 36;
    private const ushort LifxProtocol = 1024;
    private const ushort LifxTypeAck = 45;
    private const ushort LifxTypeGetColor = 101;
    private const ushort LifxTypeSetColor = 102;
    private const ushort LifxTypeState = 107;
    private const ushort LifxTypeSetLightPower = 117;
    private const int LifxStatePayloadSize = 52;

    private const int KelvinTolerance = 150;
    private const int RgbChannelTolerance = 8;
    private const int LifxBrightnessTolerance = 1311; // ~2% of 65535
    private const int LifxColorTolerance = 1500;      // ~2.3% of 65535
    private const int LifxWhiteSatTolerance = 655;    // ~1% of 65535

    private static readonly Timing DefaultTiming = new(
        OperationTimeout: TimeSpan.FromSeconds(5),
        PacketTimeout: TimeSpan.FromMilliseconds(750),
        CommandSpacing: TimeSpan.FromMilliseconds(40),
        SettleDelaysMs: [60, 120, 240, 400]);

    private static int _wizRequestId;
    private static int _lifxSourceCounter = Random.Shared.Next(2, int.MaxValue / 2);

    internal static async Task<Reading> ApplyAsync(string brand, string ip, Change change, CancellationToken ct)
    {
        BrandKind kind = ParseBrand(brand);
        IPAddress address = ParsePrivateIpv4Unicast(ip);
        ValidateChange(change);
        ct.ThrowIfCancellationRequested();

        return await ApplyCoreAsync(kind, address, change, DefaultTiming, transportFactory: null, ct).ConfigureAwait(false);
    }

    private static async Task<Reading> ApplyCoreAsync(
        BrandKind kind,
        IPAddress address,
        Change change,
        Timing timing,
        Func<BrandKind, IPAddress, CancellationToken, Task<IUdpSession>>? transportFactory,
        CancellationToken ct)
    {
        ct.ThrowIfCancellationRequested();

        using var opCts = CancellationTokenSource.CreateLinkedTokenSource(ct);
        opCts.CancelAfter(timing.OperationTimeout);
        CancellationToken opCt = opCts.Token;

        IUdpSession session;
        try
        {
            session = transportFactory is not null
                ? await transportFactory(kind, address, opCt).ConfigureAwait(false)
                : await OpenUdpSessionAsync(kind, address, opCt, ct).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested)
        {
            throw new TimeoutException($"Timed out opening UDP transport for {BrandLabel(kind)} light at {address}.");
        }

        await using (session.ConfigureAwait(false))
        {
            try
            {
                return kind switch
                {
                    BrandKind.WiZ => await ApplyWizAsync(session, address, change, timing, opCt, ct).ConfigureAwait(false),
                    BrandKind.LIFX => await ApplyLifxAsync(session, address, change, timing, opCt, ct).ConfigureAwait(false),
                    BrandKind.Govee => await ApplyGoveeAsync(session, address, change, timing, opCt, ct).ConfigureAwait(false),
                    _ => throw new ArgumentOutOfRangeException(nameof(kind)),
                };
            }
            catch (OperationCanceledException) when (ct.IsCancellationRequested)
            {
                ct.ThrowIfCancellationRequested();
                throw;
            }
            catch (OperationCanceledException)
            {
                throw new TimeoutException($"Timed out waiting for {BrandLabel(kind)} light at {address} to respond.");
            }
        }
    }

    // -------------------------------------------------------------------------
    // WiZ (UDP 38899 JSON: getPilot / setPilot)
    // -------------------------------------------------------------------------

    private static async Task<Reading> ApplyWizAsync(
        IUdpSession session,
        IPAddress address,
        Change change,
        Timing timing,
        CancellationToken opCt,
        CancellationToken callerCt)
    {
        var endpoint = new IPEndPoint(address, WizPort);

        if (IsReadOnly(change))
        {
            WizStatus status = await ReadWizStatusAsync(session, endpoint, timing, opCt, callerCt).ConfigureAwait(false);
            return status.ToReading();
        }

        int? sentDimming = change.Level is { } level ? Math.Clamp(level, 10, 100) : null;
        int? sentKelvin = null;
        (byte R, byte G, byte B)? sentRgb = null;
        if (change.Tone is { } tone)
        {
            if (IsWhiteTone(tone))
            {
                sentKelvin = Math.Clamp(ToneToKelvin(tone), 2200, 6500);
            }
            else
            {
                sentRgb = ToneToRgb(tone);
            }
        }

        int setId = NextWizId();
        byte[] setPayload = BuildWizSetPilot(setId, change.Power, sentDimming, sentKelvin, sentRgb);
        WizSetReply setReply = await WizExchangeAsync<WizSetReply>(
            session,
            endpoint,
            setPayload,
            "setPilot",
            setId,
            TryParseWizSetReply,
            timing,
            opCt,
            callerCt).ConfigureAwait(false);

        if (setReply.Error is not null)
        {
            throw new InvalidOperationException($"WiZ light at {address} rejected the command: {setReply.Error}");
        }

        if (!setReply.Success)
        {
            throw new InvalidOperationException($"WiZ light at {address} reported setPilot failure.");
        }

        // Always verify with fresh getPilot reads; setPilot success alone is never sufficient.
        for (int attempt = 0; attempt <= timing.SettleDelaysMs.Length; attempt++)
        {
            if (attempt > 0)
            {
                await DelayBoundedAsync(timing.SettleDelaysMs[attempt - 1], opCt, callerCt).ConfigureAwait(false);
            }

            WizStatus fresh = await ReadWizStatusAsync(session, endpoint, timing, opCt, callerCt).ConfigureAwait(false);
            if (MatchesWiz(fresh, change.Power, sentDimming, sentKelvin, sentRgb))
            {
                return fresh.ToReading();
            }
        }

        throw new InvalidOperationException($"WiZ light at {address} did not confirm the requested change.");
    }

    private static Task<WizStatus> ReadWizStatusAsync(
        IUdpSession session,
        IPEndPoint endpoint,
        Timing timing,
        CancellationToken opCt,
        CancellationToken callerCt)
    {
        int id = NextWizId();
        byte[] payload = BuildWizGetPilot(id);
        return WizExchangeAsync<WizStatus>(session, endpoint, payload, "getPilot", id, TryParseWizStatus, timing, opCt, callerCt);
    }

    private static async Task<T> WizExchangeAsync<T>(
        IUdpSession session,
        IPEndPoint endpoint,
        byte[] requestPayload,
        string method,
        int requestId,
        WizParser<T> parser,
        Timing timing,
        CancellationToken opCt,
        CancellationToken callerCt)
    {
        for (int attempt = 0; attempt < 3; attempt++)
        {
            opCt.ThrowIfCancellationRequested();
            session.DrainPending();
            await session.SendAsync(requestPayload, endpoint, opCt).ConfigureAwait(false);

            long deadlineTicks = Environment.TickCount64 + (long)timing.PacketTimeout.TotalMilliseconds;
            while (true)
            {
                long remainingMs = deadlineTicks - Environment.TickCount64;
                if (remainingMs <= 0)
                {
                    break;
                }

                byte[]? datagram = await session.ReceiveAsync(
                    endpoint.Address,
                    TimeSpan.FromMilliseconds(remainingMs),
                    opCt,
                    callerCt).ConfigureAwait(false);
                if (datagram is null)
                {
                    break;
                }

                if (parser(datagram, requestId, out T parsed))
                {
                    return parsed;
                }
            }
        }

        throw new TimeoutException($"Timed out waiting for WiZ {method} response from {endpoint.Address}.");
    }

    private static byte[] BuildWizGetPilot(int id)
    {
        using var stream = new MemoryStream(64);
        using (var writer = new Utf8JsonWriter(stream))
        {
            writer.WriteStartObject();
            writer.WriteNumber("id", id);
            writer.WriteString("method", "getPilot");
            writer.WriteStartObject("params");
            writer.WriteEndObject();
            writer.WriteEndObject();
        }

        return stream.ToArray();
    }

    private static byte[] BuildWizSetPilot(
        int id,
        bool? power,
        int? dimming,
        int? kelvin,
        (byte R, byte G, byte B)? rgb)
    {
        using var stream = new MemoryStream(128);
        using (var writer = new Utf8JsonWriter(stream))
        {
            writer.WriteStartObject();
            writer.WriteNumber("id", id);
            writer.WriteString("method", "setPilot");
            writer.WriteStartObject("params");
            if (power is { } on)
            {
                writer.WriteBoolean("state", on);
            }

            if (kelvin is { } temp)
            {
                writer.WriteNumber("temp", temp);
            }
            else if (rgb is { } color)
            {
                writer.WriteNumber("r", color.R);
                writer.WriteNumber("g", color.G);
                writer.WriteNumber("b", color.B);
            }

            if (dimming is { } dim)
            {
                writer.WriteNumber("dimming", dim);
            }

            writer.WriteEndObject();
            writer.WriteEndObject();
        }

        return stream.ToArray();
    }

    private static bool TryParseWizSetReply(byte[] datagram, int expectedId, out WizSetReply reply)
    {
        reply = default;
        if (!TryParseJsonObject(datagram, out JsonDocument? doc) || doc is null)
        {
            return false;
        }

        using (doc)
        {
            JsonElement root = doc.RootElement;
            if (!MatchesWizEnvelope(root, "setPilot", expectedId))
            {
                return false;
            }

            if (TryGetWizError(root, out string error))
            {
                reply = new WizSetReply(Success: false, Error: error);
                return true;
            }

            if (root.TryGetProperty("result", out JsonElement result)
                && result.ValueKind == JsonValueKind.Object
                && result.TryGetProperty("success", out JsonElement success)
                && success.ValueKind is JsonValueKind.True or JsonValueKind.False)
            {
                reply = new WizSetReply(Success: success.GetBoolean(), Error: null);
                return true;
            }

            return false;
        }
    }

    private static bool TryParseWizStatus(byte[] datagram, int expectedId, out WizStatus status)
    {
        status = default;
        if (!TryParseJsonObject(datagram, out JsonDocument? doc) || doc is null)
        {
            return false;
        }

        using (doc)
        {
            JsonElement root = doc.RootElement;
            if (!MatchesWizEnvelope(root, "getPilot", expectedId))
            {
                return false;
            }

            if (TryGetWizError(root, out _))
            {
                return false;
            }

            if (!root.TryGetProperty("result", out JsonElement result) || result.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            if (!result.TryGetProperty("state", out JsonElement stateEl)
                || stateEl.ValueKind is not (JsonValueKind.True or JsonValueKind.False))
            {
                return false;
            }

            bool power = stateEl.GetBoolean();
            int? level = TryGetInt(result, "dimming", out int dimming) && dimming is >= 1 and <= 100
                ? dimming
                : null;
            int? kelvin = TryGetInt(result, "temp", out int temp) && temp >= 1500
                ? temp
                : null;

            (byte R, byte G, byte B)? rgb = null;
            if (TryGetByte(result, "r", out byte r)
                && TryGetByte(result, "g", out byte g)
                && TryGetByte(result, "b", out byte b)
                && (r | g | b) != 0)
            {
                rgb = (r, g, b);
            }

            status = new WizStatus(power, level, kelvin, rgb);
            return true;
        }
    }

    private static bool MatchesWizEnvelope(JsonElement root, string expectedMethod, int expectedId)
    {
        if (!root.TryGetProperty("method", out JsonElement methodEl)
            || methodEl.ValueKind != JsonValueKind.String
            || !string.Equals(methodEl.GetString(), expectedMethod, StringComparison.Ordinal))
        {
            return false;
        }

        if (root.TryGetProperty("id", out JsonElement idEl))
        {
            if (idEl.ValueKind != JsonValueKind.Number || !idEl.TryGetInt32(out int gotId) || gotId != expectedId)
            {
                return false;
            }
        }

        return true;
    }

    private static bool TryGetWizError(JsonElement root, out string message)
    {
        message = "";
        if (!root.TryGetProperty("error", out JsonElement err) || err.ValueKind != JsonValueKind.Object)
        {
            return false;
        }

        string? text = err.TryGetProperty("message", out JsonElement msgEl) && msgEl.ValueKind == JsonValueKind.String
            ? msgEl.GetString()
            : null;
        int? code = TryGetInt(err, "code", out int c) ? c : null;
        message = string.IsNullOrWhiteSpace(text)
            ? (code is not null ? $"error code {code}" : "unknown error")
            : (code is not null ? $"{text} (code {code})" : text);
        return true;
    }

    private static bool MatchesWiz(
        WizStatus status,
        bool? wantPower,
        int? wantDimming,
        int? wantKelvin,
        (byte R, byte G, byte B)? wantRgb)
    {
        if (wantPower is { } power && status.Power != power)
        {
            return false;
        }

        if (wantDimming is { } dimming && (status.Level is not int gotDim || Math.Abs(gotDim - dimming) > 1))
        {
            return false;
        }

        if (wantKelvin is { } kelvin)
        {
            if (status.Kelvin is not int gotK || status.Rgb is not null || Math.Abs(gotK - kelvin) > KelvinTolerance)
            {
                return false;
            }
        }
        else if (wantRgb is { } rgb)
        {
            if (status.Kelvin is not null
                || status.Rgb is not { } gotRgb
                || !RgbMatches(gotRgb, rgb))
            {
                return false;
            }
        }

        return true;
    }

    // -------------------------------------------------------------------------
    // LIFX (UDP 56700 binary LAN protocol)
    // -------------------------------------------------------------------------

    private static async Task<Reading> ApplyLifxAsync(
        IUdpSession session,
        IPAddress address,
        Change change,
        Timing timing,
        CancellationToken opCt,
        CancellationToken callerCt)
    {
        var endpoint = new IPEndPoint(address, LifxPort);
        uint source = NextLifxSource();
        byte sequence = 0;

        byte NextSequence() => unchecked(++sequence);

        LifxState current = await ReadLifxStateAsync(
            session,
            endpoint,
            source,
            target: 0,
            NextSequence,
            timing,
            opCt,
            callerCt).ConfigureAwait(false);

        if (IsReadOnly(change))
        {
            return current.ToReading();
        }

        ulong target = current.Target;
        bool writeColor = change.Tone is not null || change.Level is not null;

        ushort wantHue = current.Hue;
        ushort wantSat = current.Saturation;
        ushort wantBri = current.Brightness;
        ushort wantKelvin = current.Kelvin is >= 1500 and <= 9000 ? current.Kelvin : (ushort)3500;
        bool wantWhite = false;

        if (change.Tone is { } tone)
        {
            if (IsWhiteTone(tone))
            {
                wantWhite = true;
                wantHue = 0;
                wantSat = 0;
                wantKelvin = (ushort)Math.Clamp(ToneToKelvin(tone), 2000, 6500);
            }
            else
            {
                (byte r, byte g, byte b) = ToneToRgb(tone);
                (wantHue, wantSat) = RgbToHsv(r, g, b);
                if (wantSat == 0)
                {
                    wantKelvin = 6500;
                }
                else if (wantKelvin is < 2000 or > 6500)
                {
                    wantKelvin = 3500;
                }
            }
        }

        if (change.Level is { } level)
        {
            wantBri = LevelToLifxBrightness(level);
        }

        if (writeColor)
        {
            byte seq = NextSequence();
            byte[] setColor = BuildLifxSetColor(source, target, seq, wantHue, wantSat, wantBri, wantKelvin, durationMs: 0);
            await LifxSendWithAckAsync(session, endpoint, setColor, source, target, seq, timing, opCt, callerCt).ConfigureAwait(false);
        }

        if (change.Power is { } on && (!writeColor || current.Power != on))
        {
            byte seq = NextSequence();
            byte[] setPower = BuildLifxSetPower(source, target, seq, on, durationMs: 0);
            await LifxSendWithAckAsync(session, endpoint, setPower, source, target, seq, timing, opCt, callerCt).ConfigureAwait(false);
        }

        // Always verify with fresh GetColor (101) -> State (107) reads; Ack (45) alone is never sufficient.
        for (int attempt = 0; attempt <= timing.SettleDelaysMs.Length; attempt++)
        {
            if (attempt > 0)
            {
                await DelayBoundedAsync(timing.SettleDelaysMs[attempt - 1], opCt, callerCt).ConfigureAwait(false);
            }

            LifxState fresh = await ReadLifxStateAsync(
                session,
                endpoint,
                source,
                target,
                NextSequence,
                timing,
                opCt,
                callerCt).ConfigureAwait(false);

            if (MatchesLifx(fresh, change, wantHue, wantSat, wantBri, wantKelvin, wantWhite))
            {
                return fresh.ToReading();
            }

            // If power raced with an external change while applying a look, re-assert power once.
            if (attempt == 1 && change.Power is { } desiredPower && fresh.Power != desiredPower)
            {
                byte seq = NextSequence();
                byte[] setPower = BuildLifxSetPower(source, target, seq, desiredPower, durationMs: 0);
                await LifxSendWithAckAsync(session, endpoint, setPower, source, target, seq, timing, opCt, callerCt).ConfigureAwait(false);
            }
        }

        throw new InvalidOperationException($"LIFX light at {address} did not confirm the requested change.");
    }

    private static async Task<LifxState> ReadLifxStateAsync(
        IUdpSession session,
        IPEndPoint endpoint,
        uint source,
        ulong target,
        Func<byte> nextSequence,
        Timing timing,
        CancellationToken opCt,
        CancellationToken callerCt)
    {
        for (int attempt = 0; attempt < 3; attempt++)
        {
            opCt.ThrowIfCancellationRequested();
            byte seq = nextSequence();
            byte[] packet = BuildLifxGetColor(source, target, seq);
            session.DrainPending();
            await session.SendAsync(packet, endpoint, opCt).ConfigureAwait(false);

            long deadlineTicks = Environment.TickCount64 + (long)timing.PacketTimeout.TotalMilliseconds;
            while (true)
            {
                long remainingMs = deadlineTicks - Environment.TickCount64;
                if (remainingMs <= 0)
                {
                    break;
                }

                byte[]? datagram = await session.ReceiveAsync(
                    endpoint.Address,
                    TimeSpan.FromMilliseconds(remainingMs),
                    opCt,
                    callerCt).ConfigureAwait(false);
                if (datagram is null)
                {
                    break;
                }

                if (TryParseLifxState(datagram, source, target, seq, out LifxState state))
                {
                    return state;
                }
            }
        }

        throw new TimeoutException($"Timed out waiting for LIFX State response from {endpoint.Address}.");
    }

    private static async Task LifxSendWithAckAsync(
        IUdpSession session,
        IPEndPoint endpoint,
        byte[] packet,
        uint source,
        ulong target,
        byte sequence,
        Timing timing,
        CancellationToken opCt,
        CancellationToken callerCt)
    {
        for (int attempt = 0; attempt < 2; attempt++)
        {
            opCt.ThrowIfCancellationRequested();
            session.DrainPending();
            await session.SendAsync(packet, endpoint, opCt).ConfigureAwait(false);

            long deadlineTicks = Environment.TickCount64 + (long)timing.PacketTimeout.TotalMilliseconds;
            while (true)
            {
                long remainingMs = deadlineTicks - Environment.TickCount64;
                if (remainingMs <= 0)
                {
                    break;
                }

                byte[]? datagram = await session.ReceiveAsync(
                    endpoint.Address,
                    TimeSpan.FromMilliseconds(remainingMs),
                    opCt,
                    callerCt).ConfigureAwait(false);
                if (datagram is null)
                {
                    break;
                }

                if (IsLifxAck(datagram, source, target, sequence))
                {
                    return;
                }
            }
        }
    }

    private static byte[] BuildLifxHeader(
        ushort totalSize,
        uint source,
        ulong target,
        bool resRequired,
        bool ackRequired,
        byte sequence,
        ushort type)
    {
        byte[] buffer = new byte[totalSize];
        bool tagged = target == 0;
        ushort flags = (ushort)(LifxProtocol | (1 << 12) | (tagged ? (1 << 13) : 0));

        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(0, 2), totalSize);
        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(2, 2), flags);
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(4, 4), source);
        BinaryPrimitives.WriteUInt64LittleEndian(buffer.AsSpan(8, 8), target);
        // [16..21] reserved zeros
        buffer[22] = (byte)((resRequired ? 1 : 0) | (ackRequired ? 2 : 0));
        buffer[23] = sequence;
        // [24..31] reserved zeros
        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(32, 2), type);
        // [34..35] reserved zeros
        return buffer;
    }

    private static byte[] BuildLifxGetColor(uint source, ulong target, byte sequence) =>
        BuildLifxHeader(LifxHeaderSize, source, target, resRequired: true, ackRequired: false, sequence, LifxTypeGetColor);

    private static byte[] BuildLifxSetColor(
        uint source,
        ulong target,
        byte sequence,
        ushort hue,
        ushort saturation,
        ushort brightness,
        ushort kelvin,
        uint durationMs)
    {
        byte[] buffer = BuildLifxHeader(LifxHeaderSize + 13, source, target, resRequired: false, ackRequired: true, sequence, LifxTypeSetColor);
        buffer[36] = 0; // reserved stream byte
        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(37, 2), hue);
        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(39, 2), saturation);
        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(41, 2), brightness);
        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(43, 2), kelvin);
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(45, 4), durationMs);
        return buffer;
    }

    private static byte[] BuildLifxSetPower(uint source, ulong target, byte sequence, bool on, uint durationMs)
    {
        byte[] buffer = BuildLifxHeader(LifxHeaderSize + 6, source, target, resRequired: false, ackRequired: true, sequence, LifxTypeSetLightPower);
        BinaryPrimitives.WriteUInt16LittleEndian(buffer.AsSpan(36, 2), on ? (ushort)65535 : (ushort)0);
        BinaryPrimitives.WriteUInt32LittleEndian(buffer.AsSpan(38, 4), durationMs);
        return buffer;
    }

    private static bool TryParseLifxHeader(
        ReadOnlySpan<byte> datagram,
        uint expectedSource,
        ulong expectedTarget,
        byte expectedSequence,
        ushort expectedType,
        int minPayloadSize,
        out ulong target)
    {
        target = 0;
        if (datagram.Length < LifxHeaderSize + minPayloadSize)
        {
            return false;
        }

        ushort declaredSize = BinaryPrimitives.ReadUInt16LittleEndian(datagram.Slice(0, 2));
        if (declaredSize < LifxHeaderSize + minPayloadSize || declaredSize > datagram.Length)
        {
            return false;
        }

        ushort flags = BinaryPrimitives.ReadUInt16LittleEndian(datagram.Slice(2, 2));
        if ((flags & 0x0FFF) != LifxProtocol)
        {
            return false;
        }

        uint source = BinaryPrimitives.ReadUInt32LittleEndian(datagram.Slice(4, 4));
        if (source != expectedSource)
        {
            return false;
        }

        target = BinaryPrimitives.ReadUInt64LittleEndian(datagram.Slice(8, 8));
        if (expectedTarget != 0 && target != expectedTarget)
        {
            return false;
        }

        byte sequence = datagram[23];
        if (sequence != expectedSequence)
        {
            return false;
        }

        ushort type = BinaryPrimitives.ReadUInt16LittleEndian(datagram.Slice(32, 2));
        return type == expectedType;
    }

    private static bool IsLifxAck(ReadOnlySpan<byte> datagram, uint expectedSource, ulong expectedTarget, byte expectedSequence) =>
        TryParseLifxHeader(datagram, expectedSource, expectedTarget, expectedSequence, LifxTypeAck, minPayloadSize: 0, out _);

    private static bool TryParseLifxState(
        ReadOnlySpan<byte> datagram,
        uint expectedSource,
        ulong expectedTarget,
        byte expectedSequence,
        out LifxState state)
    {
        state = default;
        if (!TryParseLifxHeader(datagram, expectedSource, expectedTarget, expectedSequence, LifxTypeState, LifxStatePayloadSize, out ulong target))
        {
            return false;
        }

        ushort hue = BinaryPrimitives.ReadUInt16LittleEndian(datagram.Slice(36, 2));
        ushort saturation = BinaryPrimitives.ReadUInt16LittleEndian(datagram.Slice(38, 2));
        ushort brightness = BinaryPrimitives.ReadUInt16LittleEndian(datagram.Slice(40, 2));
        ushort kelvin = BinaryPrimitives.ReadUInt16LittleEndian(datagram.Slice(42, 2));
        // [44..45] reserved
        ushort powerRaw = BinaryPrimitives.ReadUInt16LittleEndian(datagram.Slice(46, 2));

        state = new LifxState(target, hue, saturation, brightness, kelvin, Power: powerRaw != 0);
        return true;
    }

    private static bool MatchesLifx(
        LifxState state,
        Change change,
        ushort wantHue,
        ushort wantSat,
        ushort wantBri,
        ushort wantKelvin,
        bool wantWhite)
    {
        if (change.Power is { } power && state.Power != power)
        {
            return false;
        }

        if (change.Level is { } level)
        {
            int? gotLevel = LifxBrightnessToLevel(state.Brightness);
            if (Math.Abs(state.Brightness - wantBri) > LifxBrightnessTolerance
                || gotLevel is not int gl
                || Math.Abs(gl - level) > 1)
            {
                return false;
            }
        }

        if (change.Tone is not null)
        {
            if (wantWhite)
            {
                if (state.Saturation > LifxWhiteSatTolerance || Math.Abs(state.Kelvin - wantKelvin) > KelvinTolerance)
                {
                    return false;
                }
            }
            else
            {
                if (Math.Abs(state.Saturation - wantSat) > LifxColorTolerance)
                {
                    return false;
                }

                if (wantSat > LifxColorTolerance && CircularUInt16Diff(state.Hue, wantHue) > LifxColorTolerance)
                {
                    return false;
                }
            }
        }

        return true;
    }

    // -------------------------------------------------------------------------
    // Govee (UDP 4003 commands & devStatus request, UDP 4002 devStatus replies)
    // -------------------------------------------------------------------------

    private static async Task<Reading> ApplyGoveeAsync(
        IUdpSession session,
        IPAddress address,
        Change change,
        Timing timing,
        CancellationToken opCt,
        CancellationToken callerCt)
    {
        var endpoint = new IPEndPoint(address, GoveeCommandPort);

        if (IsReadOnly(change))
        {
            GoveeStatus status = await ReadGoveeStatusAsync(session, endpoint, timing, opCt, callerCt).ConfigureAwait(false);
            return status.ToReading();
        }

        int? sentKelvin = null;
        (byte R, byte G, byte B)? sentRgb = null;
        if (change.Tone is { } tone)
        {
            if (IsWhiteTone(tone))
            {
                sentKelvin = Math.Clamp(ToneToKelvin(tone), 2000, 6500);
            }
            else
            {
                sentRgb = ToneToRgb(tone);
            }
        }

        byte[]? turnPayload = change.Power is { } on ? BuildGoveeTurn(on) : null;
        byte[]? tonePayload = sentKelvin is { } k
            ? BuildGoveeColorWhite(k)
            : sentRgb is { } rgb
                ? BuildGoveeColorRgb(rgb.R, rgb.G, rgb.B)
                : null;
        byte[]? levelPayload = change.Level is { } level ? BuildGoveeBrightness(level) : null;

        await SendGoveeCommandsAsync(session, endpoint, turnPayload, tonePayload, levelPayload, timing, opCt, callerCt).ConfigureAwait(false);

        // Govee commands have no ack packet: verify exclusively via fresh devStatus reads.
        for (int attempt = 0; attempt < timing.SettleDelaysMs.Length; attempt++)
        {
            await DelayBoundedAsync(timing.SettleDelaysMs[attempt], opCt, callerCt).ConfigureAwait(false);

            GoveeStatus fresh = await ReadGoveeStatusAsync(session, endpoint, timing, opCt, callerCt).ConfigureAwait(false);
            if (MatchesGovee(fresh, change.Power, change.Level, sentKelvin, sentRgb))
            {
                return fresh.ToReading();
            }

            // Re-send only unconfirmed commands once in case a fire-and-forget UDP packet was dropped.
            if (attempt == 1)
            {
                byte[]? retryTurn = change.Power is { } wantPower && fresh.Power != wantPower ? turnPayload : null;
                byte[]? retryTone = !MatchesGoveeTone(fresh, sentKelvin, sentRgb) ? tonePayload : null;
                byte[]? retryLevel = change.Level is { } wantLevel && (fresh.Level is not int gotL || Math.Abs(gotL - wantLevel) > 1)
                    ? levelPayload
                    : null;
                await SendGoveeCommandsAsync(session, endpoint, retryTurn, retryTone, retryLevel, timing, opCt, callerCt).ConfigureAwait(false);
            }
        }

        throw new InvalidOperationException($"Govee light at {address} did not confirm the requested change.");
    }

    private static async Task SendGoveeCommandsAsync(
        IUdpSession session,
        IPEndPoint endpoint,
        byte[]? turnPayload,
        byte[]? tonePayload,
        byte[]? levelPayload,
        Timing timing,
        CancellationToken opCt,
        CancellationToken callerCt)
    {
        bool sentAny = false;

        async Task SendPartAsync(byte[]? payload)
        {
            if (payload is null)
            {
                return;
            }

            if (sentAny && timing.CommandSpacing > TimeSpan.Zero)
            {
                await DelayBoundedAsync((int)timing.CommandSpacing.TotalMilliseconds, opCt, callerCt).ConfigureAwait(false);
            }

            await session.SendAsync(payload, endpoint, opCt).ConfigureAwait(false);
            sentAny = true;
        }

        await SendPartAsync(turnPayload).ConfigureAwait(false);
        await SendPartAsync(tonePayload).ConfigureAwait(false);
        await SendPartAsync(levelPayload).ConfigureAwait(false);
    }

    private static async Task<GoveeStatus> ReadGoveeStatusAsync(
        IUdpSession session,
        IPEndPoint endpoint,
        Timing timing,
        CancellationToken opCt,
        CancellationToken callerCt)
    {
        byte[] request = BuildGoveeDevStatus();

        for (int attempt = 0; attempt < 3; attempt++)
        {
            opCt.ThrowIfCancellationRequested();
            session.DrainPending();
            await session.SendAsync(request, endpoint, opCt).ConfigureAwait(false);

            long deadlineTicks = Environment.TickCount64 + (long)timing.PacketTimeout.TotalMilliseconds;
            while (true)
            {
                long remainingMs = deadlineTicks - Environment.TickCount64;
                if (remainingMs <= 0)
                {
                    break;
                }

                byte[]? datagram = await session.ReceiveAsync(
                    endpoint.Address,
                    TimeSpan.FromMilliseconds(remainingMs),
                    opCt,
                    callerCt).ConfigureAwait(false);
                if (datagram is null)
                {
                    break;
                }

                if (TryParseGoveeStatus(datagram, out GoveeStatus status))
                {
                    return status;
                }
            }
        }

        throw new TimeoutException($"Timed out waiting for Govee devStatus response from {endpoint.Address}.");
    }

    private static byte[] BuildGoveeDevStatus() =>
        Encoding.UTF8.GetBytes("""{"msg":{"cmd":"devStatus","data":{}}}""");

    private static byte[] BuildGoveeTurn(bool on)
    {
        using var stream = new MemoryStream(64);
        using (var writer = new Utf8JsonWriter(stream))
        {
            writer.WriteStartObject();
            writer.WriteStartObject("msg");
            writer.WriteString("cmd", "turn");
            writer.WriteStartObject("data");
            writer.WriteNumber("value", on ? 1 : 0);
            writer.WriteEndObject();
            writer.WriteEndObject();
            writer.WriteEndObject();
        }

        return stream.ToArray();
    }

    private static byte[] BuildGoveeBrightness(int level)
    {
        using var stream = new MemoryStream(64);
        using (var writer = new Utf8JsonWriter(stream))
        {
            writer.WriteStartObject();
            writer.WriteStartObject("msg");
            writer.WriteString("cmd", "brightness");
            writer.WriteStartObject("data");
            writer.WriteNumber("value", Math.Clamp(level, 1, 100));
            writer.WriteEndObject();
            writer.WriteEndObject();
            writer.WriteEndObject();
        }

        return stream.ToArray();
    }

    private static byte[] BuildGoveeColorWhite(int kelvin) =>
        BuildGoveeColorWc(0, 0, 0, Math.Clamp(kelvin, 2000, 6500));

    private static byte[] BuildGoveeColorRgb(byte r, byte g, byte b) =>
        BuildGoveeColorWc(r, g, b, 0);

    private static byte[] BuildGoveeColorWc(byte r, byte g, byte b, int kelvin)
    {
        using var stream = new MemoryStream(128);
        using (var writer = new Utf8JsonWriter(stream))
        {
            writer.WriteStartObject();
            writer.WriteStartObject("msg");
            writer.WriteString("cmd", "colorwc");
            writer.WriteStartObject("data");
            writer.WriteStartObject("color");
            writer.WriteNumber("r", r);
            writer.WriteNumber("g", g);
            writer.WriteNumber("b", b);
            writer.WriteEndObject();
            writer.WriteNumber("colorTemInKelvin", kelvin);
            writer.WriteEndObject();
            writer.WriteEndObject();
            writer.WriteEndObject();
        }

        return stream.ToArray();
    }

    private static bool TryParseGoveeStatus(byte[] datagram, out GoveeStatus status)
    {
        status = default;
        if (!TryParseJsonObject(datagram, out JsonDocument? doc) || doc is null)
        {
            return false;
        }

        using (doc)
        {
            JsonElement root = doc.RootElement;
            if (!root.TryGetProperty("msg", out JsonElement msg) || msg.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            if (!msg.TryGetProperty("cmd", out JsonElement cmdEl)
                || cmdEl.ValueKind != JsonValueKind.String
                || !string.Equals(cmdEl.GetString(), "devStatus", StringComparison.Ordinal))
            {
                return false;
            }

            if (!msg.TryGetProperty("data", out JsonElement data) || data.ValueKind != JsonValueKind.Object)
            {
                return false;
            }

            if (!TryGetInt(data, "onOff", out int onOff) || onOff is not (0 or 1))
            {
                return false;
            }

            bool power = onOff == 1;
            int? level = TryGetInt(data, "brightness", out int brightness) && brightness is >= 1 and <= 100
                ? brightness
                : null;
            int? kelvin = TryGetInt(data, "colorTemInKelvin", out int k) && k >= 1500
                ? k
                : null;

            (byte R, byte G, byte B)? rgb = null;
            if (kelvin is null
                && data.TryGetProperty("color", out JsonElement color)
                && color.ValueKind == JsonValueKind.Object
                && TryGetByte(color, "r", out byte r)
                && TryGetByte(color, "g", out byte g)
                && TryGetByte(color, "b", out byte b)
                && (r | g | b) != 0)
            {
                rgb = (r, g, b);
            }

            status = new GoveeStatus(power, level, kelvin, rgb);
            return true;
        }
    }

    private static bool MatchesGovee(
        GoveeStatus status,
        bool? wantPower,
        int? wantLevel,
        int? wantKelvin,
        (byte R, byte G, byte B)? wantRgb)
    {
        if (wantPower is { } power && status.Power != power)
        {
            return false;
        }

        if (wantLevel is { } level && (status.Level is not int gotLevel || Math.Abs(gotLevel - level) > 1))
        {
            return false;
        }

        return MatchesGoveeTone(status, wantKelvin, wantRgb);
    }

    private static bool MatchesGoveeTone(
        GoveeStatus status,
        int? wantKelvin,
        (byte R, byte G, byte B)? wantRgb)
    {
        if (wantKelvin is { } kelvin)
        {
            return status.Kelvin is int gotK && Math.Abs(gotK - kelvin) <= KelvinTolerance;
        }

        if (wantRgb is { } rgb)
        {
            return status.Kelvin is null && status.Rgb is { } gotRgb && RgbMatches(gotRgb, rgb);
        }

        return true;
    }

    // -------------------------------------------------------------------------
    // Validation & Color / Tone Helpers
    // -------------------------------------------------------------------------

    private static BrandKind ParseBrand(string brand)
    {
        if (string.IsNullOrWhiteSpace(brand))
        {
            throw new ArgumentException("Brand must be WiZ, LIFX, or Govee.", nameof(brand));
        }

        return brand.Trim().ToUpperInvariant() switch
        {
            "WIZ" => BrandKind.WiZ,
            "LIFX" => BrandKind.LIFX,
            "GOVEE" => BrandKind.Govee,
            _ => throw new ArgumentException($"Unsupported LAN brand '{brand}'. Expected WiZ, LIFX, or Govee.", nameof(brand)),
        };
    }

    private static string BrandLabel(BrandKind kind) => kind switch
    {
        BrandKind.WiZ => "WiZ",
        BrandKind.LIFX => "LIFX",
        BrandKind.Govee => "Govee",
        _ => kind.ToString(),
    };

    private static IPAddress ParsePrivateIpv4Unicast(string ip)
    {
        if (string.IsNullOrWhiteSpace(ip))
        {
            throw new ArgumentException("IPv4 address is required.", nameof(ip));
        }

        string trimmed = ip.Trim();
        if (!IPAddress.TryParse(trimmed, out IPAddress? address)
            || address.AddressFamily != AddressFamily.InterNetwork
            || !string.Equals(address.ToString(), trimmed, StringComparison.Ordinal))
        {
            throw new ArgumentException($"'{ip}' is not a canonical IPv4 address.", nameof(ip));
        }

        if (!IsPrivateIpv4Unicast(address))
        {
            throw new ArgumentException($"'{trimmed}' must be a private RFC 1918 IPv4 unicast address.", nameof(ip));
        }

        return address;
    }

    private static bool IsPrivateIpv4Unicast(IPAddress address)
    {
        if (address.AddressFamily != AddressFamily.InterNetwork)
        {
            return false;
        }

        byte[] b = address.GetAddressBytes();
        if (b.Length != 4)
        {
            return false;
        }

        bool isRfc1918 =
            b[0] == 10
            || (b[0] == 172 && b[1] is >= 16 and <= 31)
            || (b[0] == 192 && b[1] == 168);

        if (!isRfc1918)
        {
            return false;
        }

        // Reject network and directed-broadcast host octets.
        return b[3] is not (0 or 255);
    }

    private static void ValidateChange(Change change)
    {
        ArgumentNullException.ThrowIfNull(change);

        if (change.Level is < 1 or > 100)
        {
            throw new ArgumentOutOfRangeException(nameof(change), "Level must be 1 to 100.");
        }

        if (change.Tone is { } tone && !IsValidTone(tone))
        {
            throw new ArgumentException("Tone must be a valid 2-byte mired or 4-byte xy value.", nameof(change));
        }

        if (change.Power == false && (change.Level is not null || change.Tone is not null))
        {
            throw new ArgumentException("Turning off cannot be combined with tone or level.", nameof(change));
        }
    }

    private static bool IsReadOnly(Change change) =>
        change.Power is null && change.Level is null && change.Tone is null;

    private static bool IsWhiteTone(byte[] tone) =>
        tone.Length == 2 && BinaryPrimitives.ReadUInt16LittleEndian(tone) is >= 153 and <= 500;

    private static bool IsXyTone(byte[] tone)
    {
        if (tone.Length != 4)
        {
            return false;
        }

        int x = BinaryPrimitives.ReadUInt16LittleEndian(tone.AsSpan(0, 2));
        int y = BinaryPrimitives.ReadUInt16LittleEndian(tone.AsSpan(2, 2));
        return y > 0 && x + y <= 65535;
    }

    private static bool IsValidTone(byte[] tone) =>
        tone.Length == 2 ? IsWhiteTone(tone) : IsXyTone(tone);

    private static int ToneToKelvin(byte[] whiteTone)
    {
        int mired = BinaryPrimitives.ReadUInt16LittleEndian(whiteTone);
        return Math.Clamp((int)Math.Round(1_000_000.0 / mired, MidpointRounding.AwayFromZero), 2000, 6500);
    }

    private static (byte R, byte G, byte B) ToneToRgb(byte[] xyTone)
    {
        string hex = Palette.ToHex(xyTone);
        ReadOnlySpan<char> span = hex.AsSpan();
        if (span.Length == 7 && span[0] == '#')
        {
            byte r = byte.Parse(span[1..3], NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
            byte g = byte.Parse(span[3..5], NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
            byte b = byte.Parse(span[5..7], NumberStyles.AllowHexSpecifier, CultureInfo.InvariantCulture);
            return (r, g, b);
        }

        throw new InvalidOperationException($"Unexpected hex conversion '{hex}'.");
    }

    private static byte[] RgbToTone(byte r, byte g, byte b) =>
        Palette.FromHex($"#{r:X2}{g:X2}{b:X2}");

    private static (ushort Hue, ushort Saturation) RgbToHsv(byte r, byte g, byte b)
    {
        double rd = r / 255.0;
        double gd = g / 255.0;
        double bd = b / 255.0;
        double max = Math.Max(rd, Math.Max(gd, bd));
        double min = Math.Min(rd, Math.Min(gd, bd));
        double delta = max - min;

        double h = 0.0;
        if (delta > 0.0)
        {
            if (max == rd) h = (gd - bd) / delta;
            else if (max == gd) h = (bd - rd) / delta + 2.0;
            else h = (rd - gd) / delta + 4.0;
        }

        double hue = (h / 6.0 + 1.0) % 1.0;
        double saturation = max <= 0.0 ? 0.0 : delta / max;
        ushort hue16 = (ushort)Math.Clamp((int)Math.Round(hue * 65535.0, MidpointRounding.AwayFromZero), 0, 65535);
        ushort sat16 = (ushort)Math.Clamp((int)Math.Round(saturation * 65535.0, MidpointRounding.AwayFromZero), 0, 65535);
        return (hue16, sat16);
    }

    private static byte[]? LifxHsbToTone(ushort hue, ushort saturation, ushort kelvin)
    {
        if (saturation == 0)
        {
            return kelvin >= 1500 ? Palette.White(kelvin) : null;
        }

        double h = hue / 65535.0;
        double s = saturation / 65535.0;

        static byte Channel(double n, double hueNorm, double satNorm)
        {
            double k = (n + hueNorm * 6.0) % 6.0;
            double v = 1.0 - satNorm * Math.Max(0.0, Math.Min(k, Math.Min(4.0 - k, 1.0)));
            return (byte)Math.Round(Math.Clamp(v, 0.0, 1.0) * 255.0, MidpointRounding.AwayFromZero);
        }

        return RgbToTone(Channel(5.0, h, s), Channel(3.0, h, s), Channel(1.0, h, s));
    }

    private static ushort LevelToLifxBrightness(int level) =>
        (ushort)Math.Clamp((int)Math.Round(level * 655.35, MidpointRounding.AwayFromZero), 1, 65535);

    private static int? LifxBrightnessToLevel(ushort brightness) =>
        brightness == 0 ? null : Math.Clamp((int)Math.Round(brightness / 655.35, MidpointRounding.AwayFromZero), 1, 100);

    private static int CircularUInt16Diff(ushort a, ushort b)
    {
        int diff = Math.Abs(a - b);
        return Math.Min(diff, 65536 - diff);
    }

    private static bool RgbMatches((byte R, byte G, byte B) actual, (byte R, byte G, byte B) expected) =>
        Math.Abs(actual.R - expected.R) <= RgbChannelTolerance
        && Math.Abs(actual.G - expected.G) <= RgbChannelTolerance
        && Math.Abs(actual.B - expected.B) <= RgbChannelTolerance;

    private static bool TryParseJsonObject(byte[] datagram, out JsonDocument? document)
    {
        document = null;
        try
        {
            var doc = JsonDocument.Parse(datagram);
            if (doc.RootElement.ValueKind != JsonValueKind.Object)
            {
                doc.Dispose();
                return false;
            }

            document = doc;
            return true;
        }
        catch (JsonException)
        {
            return false;
        }
    }

    private static bool TryGetInt(JsonElement obj, string property, out int value)
    {
        value = 0;
        return obj.TryGetProperty(property, out JsonElement el)
            && el.ValueKind == JsonValueKind.Number
            && el.TryGetInt32(out value);
    }

    private static bool TryGetByte(JsonElement obj, string property, out byte value)
    {
        value = 0;
        if (!TryGetInt(obj, property, out int n) || n is < 0 or > 255)
        {
            return false;
        }

        value = (byte)n;
        return true;
    }

    private static int NextWizId()
    {
        int next = Interlocked.Increment(ref _wizRequestId) & 0x7FFF_FFFF;
        return next == 0 ? 1 : next;
    }

    private static uint NextLifxSource()
    {
        uint next = unchecked((uint)Interlocked.Increment(ref _lifxSourceCounter));
        return next < 2 ? 2u : next;
    }

    private static async Task DelayBoundedAsync(int milliseconds, CancellationToken opCt, CancellationToken callerCt)
    {
        if (milliseconds <= 0)
        {
            opCt.ThrowIfCancellationRequested();
            return;
        }

        try
        {
            await Task.Delay(milliseconds, opCt).ConfigureAwait(false);
        }
        catch (OperationCanceledException) when (callerCt.IsCancellationRequested)
        {
            throw new OperationCanceledException(callerCt);
        }
    }

    // -------------------------------------------------------------------------
    // UDP Transport (Ephemeral for WiZ/LIFX, shared port 4002 demux for Govee)
    // -------------------------------------------------------------------------

    private static Task<IUdpSession> OpenUdpSessionAsync(
        BrandKind kind,
        IPAddress targetIp,
        CancellationToken opCt,
        CancellationToken callerCt)
    {
        return kind == BrandKind.Govee
            ? GoveeUdpSession.OpenAsync(targetIp, opCt, callerCt)
            : Task.FromResult<IUdpSession>(new EphemeralUdpSession());
    }

    private static void DisableUdpConnReset(Socket socket)
    {
        if (!OperatingSystem.IsWindows())
        {
            return;
        }

        // SIO_UDP_CONNRESET = IOC_IN | IOC_VENDOR | 12 (-1744830452).
        // Prevents ICMP Port Unreachable from faulting subsequent UDP receives.
        try
        {
            socket.IOControl((IOControlCode)(-1744830452), [0, 0, 0, 0], null);
        }
        catch (SocketException) { }
        catch (PlatformNotSupportedException) { }
    }

    private sealed class EphemeralUdpSession : IUdpSession
    {
        private readonly UdpClient _client;

        public EphemeralUdpSession()
        {
            _client = new UdpClient(AddressFamily.InterNetwork);
            try
            {
                _client.Client.EnableBroadcast = false;
                DisableUdpConnReset(_client.Client);
                _client.Client.Bind(new IPEndPoint(IPAddress.Any, 0));
            }
            catch
            {
                _client.Dispose();
                throw;
            }
        }

        public void DrainPending()
        {
            try
            {
                while (_client.Available > 0)
                {
                    IPEndPoint? any = null;
                    _client.Receive(ref any);
                }
            }
            catch (SocketException) { }
            catch (ObjectDisposedException) { }
        }

        public async ValueTask SendAsync(ReadOnlyMemory<byte> payload, IPEndPoint destination, CancellationToken ct)
        {
            await _client.SendAsync(payload, destination, ct).ConfigureAwait(false);
        }

        public async ValueTask<byte[]?> ReceiveAsync(
            IPAddress expectedSource,
            TimeSpan timeout,
            CancellationToken opCt,
            CancellationToken callerCt)
        {
            using var packetCts = CancellationTokenSource.CreateLinkedTokenSource(opCt);
            packetCts.CancelAfter(timeout);

            while (true)
            {
                UdpReceiveResult result;
                try
                {
                    result = await _client.ReceiveAsync(packetCts.Token).ConfigureAwait(false);
                }
                catch (OperationCanceledException) when (callerCt.IsCancellationRequested)
                {
                    throw new OperationCanceledException(callerCt);
                }
                catch (OperationCanceledException) when (opCt.IsCancellationRequested)
                {
                    throw;
                }
                catch (OperationCanceledException)
                {
                    return null;
                }

                if (result.RemoteEndPoint.Address.Equals(expectedSource))
                {
                    return result.Buffer;
                }
            }
        }

        public ValueTask DisposeAsync()
        {
            _client.Dispose();
            return ValueTask.CompletedTask;
        }
    }

    private sealed class GoveeUdpSession : IUdpSession
    {
        private static readonly object Gate = new();
        private static UdpClient? _sharedSocket;
        private static CancellationTokenSource? _loopCts;
        private static int _activeUsers;

        private static readonly ConcurrentDictionary<IPAddress, SemaphoreSlim> IpLocks = new();
        private static readonly ConcurrentDictionary<IPAddress, Channel<byte[]>> Waiters = new();

        private readonly IPAddress _targetIp;
        private readonly SemaphoreSlim _ipLock;
        private readonly UdpClient _socket;
        private readonly Channel<byte[]> _channel;
        private int _disposed;

        private GoveeUdpSession(IPAddress targetIp, SemaphoreSlim ipLock, UdpClient socket, Channel<byte[]> channel)
        {
            _targetIp = targetIp;
            _ipLock = ipLock;
            _socket = socket;
            _channel = channel;
        }

        public static async Task<IUdpSession> OpenAsync(IPAddress targetIp, CancellationToken opCt, CancellationToken callerCt)
        {
            SemaphoreSlim ipLock = IpLocks.GetOrAdd(targetIp, static _ => new SemaphoreSlim(1, 1));
            try
            {
                await ipLock.WaitAsync(opCt).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (callerCt.IsCancellationRequested)
            {
                throw new OperationCanceledException(callerCt);
            }

            Channel<byte[]> channel = Channel.CreateBounded<byte[]>(new BoundedChannelOptions(16)
            {
                FullMode = BoundedChannelFullMode.DropOldest,
                SingleReader = true,
                SingleWriter = false,
            });

            Waiters[targetIp] = channel;
            try
            {
                UdpClient socket = AcquireSharedSocket();
                return new GoveeUdpSession(targetIp, ipLock, socket, channel);
            }
            catch
            {
                Waiters.TryRemove(targetIp, out _);
                ipLock.Release();
                throw;
            }
        }

        public void DrainPending()
        {
            while (_channel.Reader.TryRead(out _)) { }
        }

        public async ValueTask SendAsync(ReadOnlyMemory<byte> payload, IPEndPoint destination, CancellationToken ct)
        {
            await _socket.SendAsync(payload, destination, ct).ConfigureAwait(false);
        }

        public async ValueTask<byte[]?> ReceiveAsync(
            IPAddress expectedSource,
            TimeSpan timeout,
            CancellationToken opCt,
            CancellationToken callerCt)
        {
            if (!expectedSource.Equals(_targetIp))
            {
                throw new ArgumentException("Expected source IP does not match bound Govee session target.", nameof(expectedSource));
            }

            using var packetCts = CancellationTokenSource.CreateLinkedTokenSource(opCt);
            packetCts.CancelAfter(timeout);

            try
            {
                return await _channel.Reader.ReadAsync(packetCts.Token).ConfigureAwait(false);
            }
            catch (OperationCanceledException) when (callerCt.IsCancellationRequested)
            {
                throw new OperationCanceledException(callerCt);
            }
            catch (OperationCanceledException) when (opCt.IsCancellationRequested)
            {
                throw;
            }
            catch (OperationCanceledException)
            {
                return null;
            }
        }

        public ValueTask DisposeAsync()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0)
            {
                return ValueTask.CompletedTask;
            }

            Waiters.TryRemove(_targetIp, out _);
            ReleaseSharedSocket();
            _ipLock.Release();
            return ValueTask.CompletedTask;
        }

        private static UdpClient AcquireSharedSocket()
        {
            lock (Gate)
            {
                if (_sharedSocket is null)
                {
                    var client = new UdpClient(AddressFamily.InterNetwork);
                    try
                    {
                        client.Client.EnableBroadcast = false;
                        DisableUdpConnReset(client.Client);
                        client.Client.Bind(new IPEndPoint(IPAddress.Any, GoveeListenPort));
                    }
                    catch (SocketException ex)
                    {
                        client.Dispose();
                        throw new InvalidOperationException(
                            $"Could not listen on UDP port {GoveeListenPort} for Govee responses ({ex.SocketErrorCode}). Close other Govee apps and try again.",
                            ex);
                    }

                    var cts = new CancellationTokenSource();
                    _sharedSocket = client;
                    _loopCts = cts;
                    _ = Task.Run(() => ReceiveLoopAsync(client, cts.Token));
                }

                _activeUsers++;
                return _sharedSocket;
            }
        }

        private static void ReleaseSharedSocket()
        {
            lock (Gate)
            {
                _activeUsers--;
                if (_activeUsers > 0)
                {
                    return;
                }

                _activeUsers = 0;
                if (_loopCts is not null)
                {
                    try { _loopCts.Cancel(); } catch { }
                    _loopCts.Dispose();
                    _loopCts = null;
                }

                _sharedSocket?.Dispose();
                _sharedSocket = null;
            }
        }

        private static async Task ReceiveLoopAsync(UdpClient client, CancellationToken ct)
        {
            while (!ct.IsCancellationRequested)
            {
                UdpReceiveResult result;
                try
                {
                    result = await client.ReceiveAsync(ct).ConfigureAwait(false);
                }
                catch (OperationCanceledException) { break; }
                catch (ObjectDisposedException) { break; }
                catch (SocketException) when (ct.IsCancellationRequested) { break; }
                catch (SocketException)
                {
                    continue;
                }

                if (Waiters.TryGetValue(result.RemoteEndPoint.Address, out Channel<byte[]>? channel))
                {
                    channel.Writer.TryWrite(result.Buffer);
                }
            }
        }
    }

    // -------------------------------------------------------------------------
    // Internal Types
    // -------------------------------------------------------------------------

    private delegate bool WizParser<T>(byte[] datagram, int expectedId, out T parsed);

    private enum BrandKind
    {
        WiZ,
        LIFX,
        Govee,
    }

    private readonly record struct Timing(
        TimeSpan OperationTimeout,
        TimeSpan PacketTimeout,
        TimeSpan CommandSpacing,
        int[] SettleDelaysMs);

    private readonly record struct WizSetReply(bool Success, string? Error);

    private readonly record struct WizStatus(bool Power, int? Level, int? Kelvin, (byte R, byte G, byte B)? Rgb)
    {
        public Reading ToReading()
        {
            byte[]? tone = Kelvin is int k
                ? Palette.White(k)
                : Rgb is { } rgb
                    ? RgbToTone(rgb.R, rgb.G, rgb.B)
                    : null;
            return new Reading(Power, Level, tone);
        }
    }

    private readonly record struct LifxState(
        ulong Target,
        ushort Hue,
        ushort Saturation,
        ushort Brightness,
        ushort Kelvin,
        bool Power)
    {
        public Reading ToReading() =>
            new(Power, LifxBrightnessToLevel(Brightness), LifxHsbToTone(Hue, Saturation, Kelvin));
    }

    private readonly record struct GoveeStatus(bool Power, int? Level, int? Kelvin, (byte R, byte G, byte B)? Rgb)
    {
        public Reading ToReading()
        {
            byte[]? tone = Kelvin is int k
                ? Palette.White(k)
                : Rgb is { } rgb
                    ? RgbToTone(rgb.R, rgb.G, rgb.B)
                    : null;
            return new Reading(Power, Level, tone);
        }
    }

    private interface IUdpSession : IAsyncDisposable
    {
        void DrainPending();
        ValueTask SendAsync(ReadOnlyMemory<byte> payload, IPEndPoint destination, CancellationToken ct);
        ValueTask<byte[]?> ReceiveAsync(IPAddress expectedSource, TimeSpan timeout, CancellationToken opCt, CancellationToken callerCt);
    }

    // -------------------------------------------------------------------------
    // Self-Test (Packets, Fixtures, Validation, Verification, Timeout, Cancel)
    // -------------------------------------------------------------------------

    internal static void SelfTest()
    {
        SelfTestValidation();
        SelfTestPacketFixtures();
        Task.Run(SelfTestEndToEndAsync).GetAwaiter().GetResult();
    }

    private static void Require(bool condition, string message)
    {
        if (!condition)
        {
            throw new InvalidOperationException("DirectLan self-test failed: " + message);
        }
    }

    private static void RequireThrows<TException>(Action action, string message) where TException : Exception
    {
        try
        {
            action();
        }
        catch (TException)
        {
            return;
        }
        catch (Exception ex)
        {
            throw new InvalidOperationException(
                $"DirectLan self-test failed ({message}): expected {typeof(TException).Name}, got {ex.GetType().Name}: {ex.Message}",
                ex);
        }

        throw new InvalidOperationException($"DirectLan self-test failed ({message}): expected {typeof(TException).Name}, but succeeded.");
    }

    private static async Task RequireThrowsAsync<TException>(Func<Task> action, string message) where TException : Exception
    {
        try
        {
            await action().ConfigureAwait(false);
        }
        catch (TException)
        {
            return;
        }
        catch (Exception ex)
        {
            throw new InvalidOperationException(
                $"DirectLan self-test failed ({message}): expected {typeof(TException).Name}, got {ex.GetType().Name}: {ex.Message}",
                ex);
        }

        throw new InvalidOperationException($"DirectLan self-test failed ({message}): expected {typeof(TException).Name}, but succeeded.");
    }

    private static void SelfTestValidation()
    {
        // Brands
        Require(ParseBrand("WiZ") == BrandKind.WiZ, "ParseBrand WiZ");
        Require(ParseBrand("LIFX") == BrandKind.LIFX, "ParseBrand LIFX");
        Require(ParseBrand("Govee") == BrandKind.Govee, "ParseBrand Govee");
        Require(ParseBrand("  wiz ") == BrandKind.WiZ, "ParseBrand case-insensitive");
        RequireThrows<ArgumentException>(() => ParseBrand(""), "empty brand");
        RequireThrows<ArgumentException>(() => ParseBrand("Hue"), "unsupported brand");

        // Private RFC 1918 IPv4 unicast addresses
        foreach (string good in new[] { "10.0.0.1", "10.255.255.254", "172.16.0.1", "172.31.255.254", "192.168.0.1", "192.168.1.42" })
        {
            Require(ParsePrivateIpv4Unicast(good).ToString() == good, $"accept private IPv4 {good}");
        }

        foreach (string bad in new[]
        {
            "", "localhost", "8.8.8.8", "1.1.1.1", "127.0.0.1", "0.0.0.0",
            "169.254.1.1", "100.64.0.1", "172.15.0.1", "172.32.0.1", "192.167.1.1",
            "224.0.0.1", "239.255.255.250", "255.255.255.255",
            "10.0.0.0", "10.255.255.255", "172.16.0.0", "172.31.255.255", "192.168.1.0", "192.168.1.255",
            "::1", "fe80::1", "::ffff:192.168.1.10", "10.1", "192.168.01.10", "192.168.1.10:38899",
        })
        {
            RequireThrows<ArgumentException>(() => ParsePrivateIpv4Unicast(bad), $"reject IP {bad}");
        }

        // Change validation
        ValidateChange(new Change());
        ValidateChange(new Change(Power: false));
        ValidateChange(new Change(Power: true, Level: 1, Tone: Palette.White(2700)));
        ValidateChange(new Change(Power: true, Level: 100, Tone: Palette.FromHex("#36DDFF")));
        RequireThrows<ArgumentOutOfRangeException>(() => ValidateChange(new Change(Level: 0)), "level 0");
        RequireThrows<ArgumentOutOfRangeException>(() => ValidateChange(new Change(Level: 101)), "level 101");
        RequireThrows<ArgumentException>(() => ValidateChange(new Change(Power: false, Level: 50)), "off with level");
        RequireThrows<ArgumentException>(() => ValidateChange(new Change(Power: false, Tone: Palette.White(2700))), "off with tone");
        RequireThrows<ArgumentException>(() => ValidateChange(new Change(Tone: [1, 2, 3])), "invalid tone length");
        RequireThrows<ArgumentException>(() => ValidateChange(new Change(Tone: [0, 0])), "mired 0");
        RequireThrows<ArgumentException>(() => ValidateChange(new Change(Tone: [100, 0, 0, 0])), "xy y==0");
        RequireThrows<ArgumentException>(() => ValidateChange(new Change(Tone: [0xFF, 0xFF, 0x01, 0x00])), "xy x+y>65535");
    }

    private static void SelfTestPacketFixtures()
    {
        // WiZ fixtures
        byte[] wizGet = BuildWizGetPilot(42);
        string wizGetJson = Encoding.UTF8.GetString(wizGet);
        Require(wizGetJson == """{"id":42,"method":"getPilot","params":{}}""", "WiZ getPilot JSON");

        byte[] wizSetWhite = BuildWizSetPilot(43, power: true, dimming: 10, kelvin: 2700, rgb: null);
        Require(Encoding.UTF8.GetString(wizSetWhite) == """{"id":43,"method":"setPilot","params":{"state":true,"temp":2700,"dimming":10}}""", "WiZ setPilot white JSON");

        byte[] wizSetRgb = BuildWizSetPilot(44, power: true, dimming: 80, kelvin: null, rgb: (54, 221, 255));
        Require(Encoding.UTF8.GetString(wizSetRgb) == """{"id":44,"method":"setPilot","params":{"state":true,"r":54,"g":221,"b":255,"dimming":80}}""", "WiZ setPilot rgb JSON");

        byte[] wizPilotWhite = Encoding.UTF8.GetBytes("""{"id":42,"method":"getPilot","env":"pro","result":{"mac":"a8bb50001122","state":true,"temp":2700,"dimming":65}}""");
        Require(TryParseWizStatus(wizPilotWhite, 42, out WizStatus wsWhite), "parse WiZ white status");
        Require(wsWhite.Power && wsWhite.Level == 65 && wsWhite.Kelvin == 2700 && wsWhite.Rgb is null, "WiZ white fields");
        Require(!TryParseWizStatus(wizPilotWhite, 99, out _), "reject mismatched WiZ id");

        byte[] wizPilotRgb = Encoding.UTF8.GetBytes("""{"method":"getPilot","result":{"state":true,"r":54,"g":221,"b":255,"temp":0,"dimming":80}}""");
        Require(TryParseWizStatus(wizPilotRgb, 7, out WizStatus wsRgb), "parse WiZ rgb without id");
        Require(wsRgb.Power && wsRgb.Level == 80 && wsRgb.Kelvin is null && wsRgb.Rgb == (54, 221, 255), "WiZ rgb fields");

        byte[] wizError = Encoding.UTF8.GetBytes("""{"id":43,"method":"setPilot","error":{"code":-32602,"message":"Invalid params"}}""");
        Require(TryParseWizSetReply(wizError, 43, out WizSetReply wsErr) && !wsErr.Success && wsErr.Error is not null, "parse WiZ error reply");

        byte[] wizNoState = Encoding.UTF8.GetBytes("""{"id":42,"method":"getPilot","result":{"dimming":50}}""");
        Require(!TryParseWizStatus(wizNoState, 42, out _), "reject WiZ status without state");

        // LIFX fixtures
        const uint lifxSource = 0x12345678;
        const ulong lifxTarget = 0x0000_5544_3322_73D0;

        byte[] lifxGet = BuildLifxGetColor(lifxSource, target: 0, sequence: 7);
        Require(lifxGet.Length == 36, "LIFX GetColor length");
        Require(BinaryPrimitives.ReadUInt16LittleEndian(lifxGet.AsSpan(0, 2)) == 36, "LIFX GetColor size");
        Require(BinaryPrimitives.ReadUInt16LittleEndian(lifxGet.AsSpan(2, 2)) == 0x3400, "LIFX GetColor tagged flags");
        Require(BinaryPrimitives.ReadUInt32LittleEndian(lifxGet.AsSpan(4, 4)) == lifxSource, "LIFX GetColor source");
        Require(lifxGet[22] == 1 && lifxGet[23] == 7, "LIFX GetColor res_required and seq");
        Require(BinaryPrimitives.ReadUInt16LittleEndian(lifxGet.AsSpan(32, 2)) == 101, "LIFX GetColor type");

        byte[] lifxSetColor = BuildLifxSetColor(lifxSource, lifxTarget, sequence: 8, hue: 32768, saturation: 65535, brightness: 52428, kelvin: 3500, durationMs: 0);
        Require(lifxSetColor.Length == 49, "LIFX SetColor length");
        Require(BinaryPrimitives.ReadUInt16LittleEndian(lifxSetColor.AsSpan(2, 2)) == 0x1400, "LIFX SetColor addressed flags");
        Require(BinaryPrimitives.ReadUInt64LittleEndian(lifxSetColor.AsSpan(8, 8)) == lifxTarget, "LIFX SetColor target");
        Require(lifxSetColor[22] == 2, "LIFX SetColor ack_required");
        Require(BinaryPrimitives.ReadUInt16LittleEndian(lifxSetColor.AsSpan(32, 2)) == 102, "LIFX SetColor type");
        Require(BinaryPrimitives.ReadUInt16LittleEndian(lifxSetColor.AsSpan(37, 2)) == 32768, "LIFX SetColor hue");
        Require(BinaryPrimitives.ReadUInt16LittleEndian(lifxSetColor.AsSpan(41, 2)) == 52428, "LIFX SetColor bri");

        byte[] lifxSetPower = BuildLifxSetPower(lifxSource, lifxTarget, sequence: 9, on: true, durationMs: 0);
        Require(lifxSetPower.Length == 42, "LIFX SetLightPower length");
        Require(BinaryPrimitives.ReadUInt16LittleEndian(lifxSetPower.AsSpan(32, 2)) == 117, "LIFX SetLightPower type");
        Require(BinaryPrimitives.ReadUInt16LittleEndian(lifxSetPower.AsSpan(36, 2)) == 65535, "LIFX SetLightPower level");

        byte[] lifxStatePacket = BuildTestLifxStatePacket(lifxSource, lifxTarget, sequence: 7, hue: 0, sat: 0, bri: 45875, kelvin: 4000, power: 65535);
        Require(lifxStatePacket.Length == 88, "LIFX State fixture length");
        Require(TryParseLifxState(lifxStatePacket, lifxSource, expectedTarget: 0, expectedSequence: 7, out LifxState parsedLifx), "parse LIFX State");
        Require(parsedLifx.Target == lifxTarget && parsedLifx.Power && parsedLifx.Kelvin == 4000 && parsedLifx.Saturation == 0, "LIFX State fields");
        Require(parsedLifx.ToReading().Level == 70, "LIFX State brightness conversion");
        Require(!TryParseLifxState(lifxStatePacket, lifxSource, lifxTarget, expectedSequence: 8, out _), "reject wrong LIFX seq");
        Require(!TryParseLifxState(lifxStatePacket[..50], lifxSource, lifxTarget, expectedSequence: 7, out _), "reject truncated LIFX State");
        Require(CircularUInt16Diff(65530, 5) == 11, "LIFX circular red hue diff");

        // Govee fixtures
        Require(Encoding.UTF8.GetString(BuildGoveeDevStatus()) == """{"msg":{"cmd":"devStatus","data":{}}}""", "Govee devStatus JSON");
        Require(Encoding.UTF8.GetString(BuildGoveeTurn(true)) == """{"msg":{"cmd":"turn","data":{"value":1}}}""", "Govee turn on JSON");
        Require(Encoding.UTF8.GetString(BuildGoveeTurn(false)) == """{"msg":{"cmd":"turn","data":{"value":0}}}""", "Govee turn off JSON");
        Require(Encoding.UTF8.GetString(BuildGoveeBrightness(75)) == """{"msg":{"cmd":"brightness","data":{"value":75}}}""", "Govee brightness JSON");
        Require(Encoding.UTF8.GetString(BuildGoveeColorWhite(2700)) == """{"msg":{"cmd":"colorwc","data":{"color":{"r":0,"g":0,"b":0},"colorTemInKelvin":2700}}}""", "Govee colorwc white JSON");
        Require(Encoding.UTF8.GetString(BuildGoveeColorRgb(255, 88, 93)) == """{"msg":{"cmd":"colorwc","data":{"color":{"r":255,"g":88,"b":93},"colorTemInKelvin":0}}}""", "Govee colorwc rgb JSON");

        byte[] goveeWhiteResp = Encoding.UTF8.GetBytes("""{"msg":{"cmd":"devStatus","data":{"onOff":1,"brightness":80,"color":{"r":255,"g":214,"b":170},"colorTemInKelvin":2700}}}""");
        Require(TryParseGoveeStatus(goveeWhiteResp, out GoveeStatus gsWhite), "parse Govee white status");
        Require(gsWhite.Power && gsWhite.Level == 80 && gsWhite.Kelvin == 2700 && gsWhite.Rgb is null, "Govee white prioritizes colorTemInKelvin");

        byte[] goveeRgbResp = Encoding.UTF8.GetBytes("""{"msg":{"cmd":"devStatus","data":{"onOff":1,"brightness":55,"color":{"r":54,"g":221,"b":255},"colorTemInKelvin":0}}}""");
        Require(TryParseGoveeStatus(goveeRgbResp, out GoveeStatus gsRgb), "parse Govee rgb status");
        Require(gsRgb.Power && gsRgb.Level == 55 && gsRgb.Kelvin is null && gsRgb.Rgb == (54, 221, 255), "Govee rgb fields");

        byte[] goveeBadCmd = Encoding.UTF8.GetBytes("""{"msg":{"cmd":"scan","data":{"onOff":1}}}""");
        Require(!TryParseGoveeStatus(goveeBadCmd, out _), "reject non-devStatus Govee message");
    }

    private static async Task SelfTestEndToEndAsync()
    {
        var fastTiming = new Timing(
            OperationTimeout: TimeSpan.FromMilliseconds(350),
            PacketTimeout: TimeSpan.FromMilliseconds(40),
            CommandSpacing: TimeSpan.Zero,
            SettleDelaysMs: [1, 1, 1]);

        IPAddress lanIp = IPAddress.Parse("192.168.1.50");

        // Public ApplyAsync guard checks (no network I/O).
        await RequireThrowsAsync<ArgumentException>(() => ApplyAsync("BadBrand", "192.168.1.50", new Change(), CancellationToken.None), "ApplyAsync bad brand").ConfigureAwait(false);
        await RequireThrowsAsync<ArgumentException>(() => ApplyAsync("WiZ", "8.8.8.8", new Change(), CancellationToken.None), "ApplyAsync public IP").ConfigureAwait(false);
        await RequireThrowsAsync<ArgumentException>(() => ApplyAsync("LIFX", "127.0.0.1", new Change(), CancellationToken.None), "ApplyAsync loopback IP").ConfigureAwait(false);
        await RequireThrowsAsync<ArgumentException>(() => ApplyAsync("Govee", "192.168.1.255", new Change(), CancellationToken.None), "ApplyAsync broadcast IP").ConfigureAwait(false);
        await RequireThrowsAsync<ArgumentException>(() => ApplyAsync("WiZ", "192.168.1.50", new Change(Power: false, Level: 10), CancellationToken.None), "ApplyAsync off+level").ConfigureAwait(false);
        using (var canceled = new CancellationTokenSource())
        {
            canceled.Cancel();
            await RequireThrowsAsync<OperationCanceledException>(() => ApplyAsync("WiZ", "192.168.1.50", new Change(), canceled.Token), "ApplyAsync pre-canceled").ConfigureAwait(false);
        }

        // 1. WiZ: read-only, white+dimming clamp with delayed settle, RGB, off, and no-blind-success.
        {
            var bulb = new MockWizBulb { Power = true, Dimming = 60, Kelvin = 4000 };
            Reading readOnly = await ApplyCoreAsync(BrandKind.WiZ, lanIp, new Change(), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(bulb.SetCount == 0 && bulb.GetCount == 1, "WiZ read-only sends no writes");
            Require(readOnly.Power == true && readOnly.Level == 60 && readOnly.Tone is not null && IsWhiteTone(readOnly.Tone), "WiZ read-only reading");

            bulb.StaleReadsRemaining = 1; // First getPilot after setPilot returns old state.
            Reading white = await ApplyCoreAsync(BrandKind.WiZ, lanIp, new Change(Power: true, Level: 5, Tone: Palette.White(2700)), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(white.Power == true && white.Level == 10 && white.Tone is not null && Math.Abs(ToneToKelvin(white.Tone) - 2700) <= 10, "WiZ white + clamped dimming verified after settle");

            byte[] cyanTone = Palette.FromHex("#36DDFF");
            Reading color = await ApplyCoreAsync(BrandKind.WiZ, lanIp, new Change(Power: true, Level: 75, Tone: cyanTone), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(color.Power == true && color.Level == 75 && color.Tone is { Length: 4 }, "WiZ RGB verified");

            Reading off = await ApplyCoreAsync(BrandKind.WiZ, lanIp, new Change(Power: false), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(off.Power == false, "WiZ off verified");

            // No blind success: setPilot says success=true, but bulb state never actually changes.
            bulb.IgnoreWrites = true;
            await RequireThrowsAsync<InvalidOperationException>(
                () => ApplyCoreAsync(BrandKind.WiZ, lanIp, new Change(Power: true), fastTiming, bulb.Open, CancellationToken.None),
                "WiZ no blind success").ConfigureAwait(false);
        }

        // 2. LIFX: read-only, white+level, level-only preserves tone, RGB color, off, and no-blind-success.
        {
            var bulb = new MockLifxBulb { Power = false, Hue = 0, Sat = 0, Bri = 32768, Kelvin = 3000 };
            Reading readOnly = await ApplyCoreAsync(BrandKind.LIFX, lanIp, new Change(), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(bulb.WriteCount == 0 && bulb.GetCount == 1, "LIFX read-only sends no writes");
            Require(readOnly.Power == false && readOnly.Level == 50, "LIFX read-only reading");

            bulb.StaleReadsRemaining = 1;
            Reading color = await ApplyCoreAsync(BrandKind.LIFX, lanIp, new Change(Power: true, Level: 80, Tone: Palette.FromHex("#FF585D")), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(color.Power == true && color.Level == 80 && color.Tone is { Length: 4 }, "LIFX color+power verified");

            // Level-only preserves existing hue/saturation.
            ushort savedHue = bulb.Hue;
            ushort savedSat = bulb.Sat;
            Reading dimmed = await ApplyCoreAsync(BrandKind.LIFX, lanIp, new Change(Level: 35), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(dimmed.Level == 35 && bulb.Hue == savedHue && bulb.Sat == savedSat, "LIFX level-only preserves tone");

            Reading white = await ApplyCoreAsync(BrandKind.LIFX, lanIp, new Change(Power: true, Tone: Palette.White(2200)), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(white.Tone is { Length: 2 } && Math.Abs(ToneToKelvin(white.Tone) - 2200) <= 10, "LIFX white verified");

            Reading off = await ApplyCoreAsync(BrandKind.LIFX, lanIp, new Change(Power: false), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(off.Power == false, "LIFX off verified");

            // No blind success: Ack (45) arrives, but fresh GetColor still returns power=false.
            bulb.IgnoreWrites = true;
            await RequireThrowsAsync<InvalidOperationException>(
                () => ApplyCoreAsync(BrandKind.LIFX, lanIp, new Change(Power: true), fastTiming, bulb.Open, CancellationToken.None),
                "LIFX no blind success").ConfigureAwait(false);
        }

        // 3. Govee: read-only, white+level, RGB, off, dropped-write recovery, and no-blind-success.
        {
            var bulb = new MockGoveeBulb { Power = true, Brightness = 40, Kelvin = 4000 };
            Reading readOnly = await ApplyCoreAsync(BrandKind.Govee, lanIp, new Change(), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(bulb.WriteCount == 0 && bulb.StatusCount == 1, "Govee read-only sends no writes");
            Require(readOnly.Power == true && readOnly.Level == 40 && readOnly.Tone is { Length: 2 }, "Govee read-only reading");

            bulb.StaleReadsRemaining = 1;
            Reading rgb = await ApplyCoreAsync(BrandKind.Govee, lanIp, new Change(Power: true, Level: 90, Tone: Palette.FromHex("#50E58A")), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(rgb.Power == true && rgb.Level == 90 && rgb.Tone is { Length: 4 }, "Govee RGB+level verified");

            // Simulate a dropped brightness UDP write packet and verify automatic retry + confirmation.
            bulb.DropNextWriteCount = 1;
            Reading retriedLevel = await ApplyCoreAsync(BrandKind.Govee, lanIp, new Change(Level: 65), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(retriedLevel.Level == 65, "Govee dropped write recovered via retry and fresh devStatus");

            Reading white = await ApplyCoreAsync(BrandKind.Govee, lanIp, new Change(Power: true, Tone: Palette.White(2700)), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(white.Tone is { Length: 2 } && Math.Abs(ToneToKelvin(white.Tone) - 2700) <= 10, "Govee white verified");

            Reading off = await ApplyCoreAsync(BrandKind.Govee, lanIp, new Change(Power: false), fastTiming, bulb.Open, CancellationToken.None).ConfigureAwait(false);
            Require(off.Power == false, "Govee off verified");

            bulb.IgnoreWrites = true;
            await RequireThrowsAsync<InvalidOperationException>(
                () => ApplyCoreAsync(BrandKind.Govee, lanIp, new Change(Power: true), fastTiming, bulb.Open, CancellationToken.None),
                "Govee no blind success").ConfigureAwait(false);
        }

        // 4. Bounded timeout & mid-flight caller cancellation.
        {
            var silent = new SilentSession();
            await RequireThrowsAsync<TimeoutException>(
                () => ApplyCoreAsync(BrandKind.WiZ, lanIp, new Change(), fastTiming, (_, _, _) => Task.FromResult<IUdpSession>(silent), CancellationToken.None),
                "bounded timeout throws TimeoutException").ConfigureAwait(false);

            using var cancelCts = new CancellationTokenSource(25);
            await RequireThrowsAsync<OperationCanceledException>(
                () => ApplyCoreAsync(BrandKind.LIFX, lanIp, new Change(), DefaultTiming, (_, _, _) => Task.FromResult<IUdpSession>(new SilentSession()), cancelCts.Token),
                "mid-flight cancellation throws OperationCanceledException").ConfigureAwait(false);
        }
    }

    private static byte[] BuildTestLifxStatePacket(
        uint source,
        ulong target,
        byte sequence,
        ushort hue,
        ushort sat,
        ushort bri,
        ushort kelvin,
        ushort power)
    {
        byte[] packet = BuildLifxHeader(LifxHeaderSize + LifxStatePayloadSize, source, target, resRequired: false, ackRequired: false, sequence, LifxTypeState);
        BinaryPrimitives.WriteUInt16LittleEndian(packet.AsSpan(36, 2), hue);
        BinaryPrimitives.WriteUInt16LittleEndian(packet.AsSpan(38, 2), sat);
        BinaryPrimitives.WriteUInt16LittleEndian(packet.AsSpan(40, 2), bri);
        BinaryPrimitives.WriteUInt16LittleEndian(packet.AsSpan(42, 2), kelvin);
        BinaryPrimitives.WriteUInt16LittleEndian(packet.AsSpan(46, 2), power);
        return packet;
    }

    private sealed class SilentSession : IUdpSession
    {
        public void DrainPending() { }
        public ValueTask SendAsync(ReadOnlyMemory<byte> payload, IPEndPoint destination, CancellationToken ct) => ValueTask.CompletedTask;

        public async ValueTask<byte[]?> ReceiveAsync(IPAddress expectedSource, TimeSpan timeout, CancellationToken opCt, CancellationToken callerCt)
        {
            using var packetCts = CancellationTokenSource.CreateLinkedTokenSource(opCt);
            packetCts.CancelAfter(timeout);
            try
            {
                await Task.Delay(Timeout.InfiniteTimeSpan, packetCts.Token).ConfigureAwait(false);
                return null;
            }
            catch (OperationCanceledException) when (callerCt.IsCancellationRequested)
            {
                throw new OperationCanceledException(callerCt);
            }
            catch (OperationCanceledException) when (opCt.IsCancellationRequested)
            {
                throw;
            }
            catch (OperationCanceledException)
            {
                return null;
            }
        }

        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }

    private sealed class MockSession(Func<byte[], IPEndPoint, byte[]?> handler) : IUdpSession
    {
        private readonly Queue<byte[]> _inbox = new();

        public void DrainPending() => _inbox.Clear();

        public ValueTask SendAsync(ReadOnlyMemory<byte> payload, IPEndPoint destination, CancellationToken ct)
        {
            ct.ThrowIfCancellationRequested();
            if (handler(payload.ToArray(), destination) is { } reply)
            {
                _inbox.Enqueue(reply);
            }

            return ValueTask.CompletedTask;
        }

        public ValueTask<byte[]?> ReceiveAsync(IPAddress expectedSource, TimeSpan timeout, CancellationToken opCt, CancellationToken callerCt)
        {
            callerCt.ThrowIfCancellationRequested();
            opCt.ThrowIfCancellationRequested();
            return ValueTask.FromResult(_inbox.Count > 0 ? _inbox.Dequeue() : null);
        }

        public ValueTask DisposeAsync() => ValueTask.CompletedTask;
    }

    private sealed class MockWizBulb
    {
        public bool Power;
        public int Dimming = 50;
        public int? Kelvin = 2700;
        public (byte R, byte G, byte B)? Rgb;
        public bool IgnoreWrites;
        public int StaleReadsRemaining;
        public int GetCount;
        public int SetCount;

        private (bool Power, int Dimming, int? Kelvin, (byte R, byte G, byte B)? Rgb)? _staleSnapshot;

        public Task<IUdpSession> Open(BrandKind kind, IPAddress ip, CancellationToken ct) =>
            Task.FromResult<IUdpSession>(new MockSession((data, ep) =>
            {
                Require(ep.Port == WizPort, "WiZ destination port 38899");
                using var doc = JsonDocument.Parse(data);
                JsonElement root = doc.RootElement;
                int id = root.GetProperty("id").GetInt32();
                string method = root.GetProperty("method").GetString()!;
                if (method == "getPilot")
                {
                    GetCount++;
                    (bool Power, int Dimming, int? Kelvin, (byte R, byte G, byte B)? Rgb) snap;
                    if (StaleReadsRemaining > 0 && _staleSnapshot is not null)
                    {
                        StaleReadsRemaining--;
                        snap = _staleSnapshot.Value;
                        if (StaleReadsRemaining == 0)
                        {
                            _staleSnapshot = null;
                        }
                    }
                    else
                    {
                        snap = (Power, Dimming, Kelvin, Rgb);
                    }

                    using var stream = new MemoryStream();
                    using (var w = new Utf8JsonWriter(stream))
                    {
                        w.WriteStartObject();
                        w.WriteNumber("id", id);
                        w.WriteString("method", "getPilot");
                        w.WriteStartObject("result");
                        w.WriteBoolean("state", snap.Power);
                        w.WriteNumber("dimming", snap.Dimming);
                        if (snap.Kelvin is int k)
                        {
                            w.WriteNumber("temp", k);
                        }
                        else if (snap.Rgb is { } c)
                        {
                            w.WriteNumber("r", c.R);
                            w.WriteNumber("g", c.G);
                            w.WriteNumber("b", c.B);
                            w.WriteNumber("temp", 0);
                        }

                        w.WriteEndObject();
                        w.WriteEndObject();
                    }

                    return stream.ToArray();
                }

                if (method == "setPilot")
                {
                    SetCount++;
                    if (StaleReadsRemaining > 0)
                    {
                        _staleSnapshot = (Power, Dimming, Kelvin, Rgb);
                    }

                    if (!IgnoreWrites)
                    {
                        JsonElement p = root.GetProperty("params");
                        if (p.TryGetProperty("state", out JsonElement st)) Power = st.GetBoolean();
                        if (p.TryGetProperty("dimming", out JsonElement dim)) Dimming = dim.GetInt32();
                        if (p.TryGetProperty("temp", out JsonElement temp))
                        {
                            Kelvin = temp.GetInt32();
                            Rgb = null;
                        }
                        else if (p.TryGetProperty("r", out JsonElement rEl))
                        {
                            Rgb = ((byte)rEl.GetInt32(), (byte)p.GetProperty("g").GetInt32(), (byte)p.GetProperty("b").GetInt32());
                            Kelvin = null;
                        }
                    }

                    return Encoding.UTF8.GetBytes($$"""{"id":{{id}},"method":"setPilot","result":{"success":true} }""");
                }

                return null;
            }));
    }

    private sealed class MockLifxBulb
    {
        public ulong Target = 0x0000_AABB_CCDD_73D0;
        public ushort Hue;
        public ushort Sat;
        public ushort Bri = 65535;
        public ushort Kelvin = 3500;
        public bool Power;
        public bool IgnoreWrites;
        public int StaleReadsRemaining;
        public int GetCount;
        public int WriteCount;

        private (ushort Hue, ushort Sat, ushort Bri, ushort Kelvin, bool Power)? _staleSnapshot;

        public Task<IUdpSession> Open(BrandKind kind, IPAddress ip, CancellationToken ct) =>
            Task.FromResult<IUdpSession>(new MockSession((data, ep) =>
            {
                Require(ep.Port == LifxPort, "LIFX destination port 56700");
                uint source = BinaryPrimitives.ReadUInt32LittleEndian(data.AsSpan(4, 4));
                byte seq = data[23];
                ushort type = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(32, 2));

                if (type == LifxTypeGetColor)
                {
                    GetCount++;
                    (ushort Hue, ushort Sat, ushort Bri, ushort Kelvin, bool Power) snap;
                    if (StaleReadsRemaining > 0 && _staleSnapshot is not null)
                    {
                        StaleReadsRemaining--;
                        snap = _staleSnapshot.Value;
                        if (StaleReadsRemaining == 0)
                        {
                            _staleSnapshot = null;
                        }
                    }
                    else
                    {
                        snap = (Hue, Sat, Bri, Kelvin, Power);
                    }

                    return BuildTestLifxStatePacket(source, Target, seq, snap.Hue, snap.Sat, snap.Bri, snap.Kelvin, snap.Power ? (ushort)65535 : (ushort)0);
                }

                if (type == LifxTypeSetColor)
                {
                    WriteCount++;
                    if (StaleReadsRemaining > 0 && _staleSnapshot is null)
                    {
                        _staleSnapshot = (Hue, Sat, Bri, Kelvin, Power);
                    }

                    if (!IgnoreWrites)
                    {
                        Hue = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(37, 2));
                        Sat = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(39, 2));
                        Bri = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(41, 2));
                        Kelvin = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(43, 2));
                    }

                    return BuildLifxHeader(LifxHeaderSize, source, Target, resRequired: false, ackRequired: false, seq, LifxTypeAck);
                }

                if (type == LifxTypeSetLightPower)
                {
                    WriteCount++;
                    if (StaleReadsRemaining > 0 && _staleSnapshot is null)
                    {
                        _staleSnapshot = (Hue, Sat, Bri, Kelvin, Power);
                    }

                    if (!IgnoreWrites)
                    {
                        Power = BinaryPrimitives.ReadUInt16LittleEndian(data.AsSpan(36, 2)) != 0;
                    }

                    return BuildLifxHeader(LifxHeaderSize, source, Target, resRequired: false, ackRequired: false, seq, LifxTypeAck);
                }

                return null;
            }));
    }

    private sealed class MockGoveeBulb
    {
        public bool Power;
        public int Brightness = 50;
        public int Kelvin = 2700;
        public (byte R, byte G, byte B) Rgb = (255, 255, 255);
        public bool IgnoreWrites;
        public int DropNextWriteCount;
        public int StaleReadsRemaining;
        public int StatusCount;
        public int WriteCount;

        private (bool Power, int Brightness, int Kelvin, (byte R, byte G, byte B) Rgb)? _staleSnapshot;

        public Task<IUdpSession> Open(BrandKind kind, IPAddress ip, CancellationToken ct) =>
            Task.FromResult<IUdpSession>(new MockSession((data, ep) =>
            {
                Require(ep.Port == GoveeCommandPort, "Govee destination port 4003");
                using var doc = JsonDocument.Parse(data);
                JsonElement msg = doc.RootElement.GetProperty("msg");
                string cmd = msg.GetProperty("cmd").GetString()!;
                JsonElement payload = msg.GetProperty("data");

                if (cmd == "devStatus")
                {
                    StatusCount++;
                    (bool Power, int Brightness, int Kelvin, (byte R, byte G, byte B) Rgb) snap;
                    if (StaleReadsRemaining > 0 && _staleSnapshot is not null)
                    {
                        StaleReadsRemaining--;
                        snap = _staleSnapshot.Value;
                        if (StaleReadsRemaining == 0)
                        {
                            _staleSnapshot = null;
                        }
                    }
                    else
                    {
                        snap = (Power, Brightness, Kelvin, Rgb);
                    }

                    return Encoding.UTF8.GetBytes(
                        $$"""{"msg":{"cmd":"devStatus","data":{"onOff":{{(snap.Power ? 1 : 0)}},"brightness":{{snap.Brightness}},"color":{"r":{{snap.Rgb.R}},"g":{{snap.Rgb.G}},"b":{{snap.Rgb.B}} },"colorTemInKelvin":{{snap.Kelvin}} } } }""");
                }

                WriteCount++;
                if (DropNextWriteCount > 0)
                {
                    DropNextWriteCount--;
                    return null;
                }
                if (StaleReadsRemaining > 0 && _staleSnapshot is null)
                {
                    _staleSnapshot = (Power, Brightness, Kelvin, Rgb);
                }

                if (!IgnoreWrites)
                {
                    if (cmd == "turn")
                    {
                        Power = payload.GetProperty("value").GetInt32() == 1;
                    }
                    else if (cmd == "brightness")
                    {
                        Brightness = payload.GetProperty("value").GetInt32();
                    }
                    else if (cmd == "colorwc")
                    {
                        int k = payload.GetProperty("colorTemInKelvin").GetInt32();
                        JsonElement c = payload.GetProperty("color");
                        Kelvin = k;
                        Rgb = ((byte)c.GetProperty("r").GetInt32(), (byte)c.GetProperty("g").GetInt32(), (byte)c.GetProperty("b").GetInt32());
                    }
                }

                return null;
            }));
    }
}
