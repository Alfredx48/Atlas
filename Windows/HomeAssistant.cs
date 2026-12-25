using System.Net;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Glowharp;

// One light entity over Home Assistant's REST API. Messages never include the token or response bodies.
static class HomeAssistant
{
    static readonly HttpClient Http = Client(new SocketsHttpHandler { AllowAutoRedirect = false, UseCookies = false });
    static readonly int[] Settle = [150, 350, 700, 1200, 2000, 3000];

    internal static HttpClient Client(HttpMessageHandler handler) =>
        new(handler) { Timeout = TimeSpan.FromSeconds(10), MaxResponseContentBufferSize = 1 << 20 };

    public static string Url(string text)
    {
        if (!Uri.TryCreate(text.Trim(), UriKind.Absolute, out var url) || url.Scheme != Uri.UriSchemeHttps
            || url.UserInfo.Length + url.Query.Length + url.Fragment.Length > 0)
            throw new ArgumentException("Enter the https:// address of Home Assistant, without a user name or query.");
        return url.AbsoluteUri.TrimEnd('/');
    }
    public static string Entity(string text) => Regex.IsMatch(text.Trim(), @"^light\.[a-z0-9_]+\z")
        ? text.Trim() : throw new ArgumentException("The entity ID looks like light.kitchen.");

    public static string Protect(string token)
    {
        token = token.Trim();
        if (token.Length == 0 || token.Any(c => c <= ' ' || c > '~'))
            throw new ArgumentException("Paste a long-lived access token from your Home Assistant profile.");
        return Convert.ToBase64String(ProtectedData.Protect(Encoding.UTF8.GetBytes(token), null, DataProtectionScope.CurrentUser));
    }
    static string Unprotect(string secret)
    {
        try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(Convert.FromBase64String(secret), null, DataProtectionScope.CurrentUser)); }
        catch (Exception e) when (e is CryptographicException or FormatException)
        { throw new InvalidOperationException("Windows can’t unlock the saved token. Remove this light and add it again."); }
    }

    // An empty change only reads. Otherwise the result is returned after a read shows the change.
    public static async Task<Reading> ApplyAsync(string baseUrl, string entity, string secret, Change change,
        CancellationToken ct, HttpClient? http = null)
    {
        http ??= Http;
        string root = Url(baseUrl) + "/api/", id = Entity(entity), token = Unprotect(secret);

        async Task<JsonElement> Call(HttpMethod method, string path, object? body = null)
        {
            using var request = new HttpRequestMessage(method, root + path);
            request.Headers.Authorization = new AuthenticationHeaderValue("Bearer", token);
            if (body != null) request.Content = new StringContent(JsonSerializer.Serialize(body), Encoding.UTF8, "application/json");
            try
            {
                using var response = await http.SendAsync(request, ct);
                if (!response.IsSuccessStatusCode)
                    throw new InvalidOperationException(response.StatusCode switch
                    {
                        HttpStatusCode.Unauthorized or HttpStatusCode.Forbidden => "Home Assistant rejected the token.",
                        HttpStatusCode.NotFound => "Home Assistant has no such light. Check the address and entity ID.",
                        >= HttpStatusCode.MultipleChoices and < HttpStatusCode.BadRequest =>
                            "Home Assistant redirected the request. Enter its final https:// address.",
                        var code => $"Home Assistant returned error {(int)code}."
                    });
                using var json = JsonDocument.Parse(await response.Content.ReadAsStringAsync(ct));
                return json.RootElement.Clone();
            }
            catch (HttpRequestException) { throw new InvalidOperationException("Couldn’t connect to Home Assistant. Check the address and its certificate."); }
            catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw new InvalidOperationException("Home Assistant timed out."); }
            catch (JsonException) { throw new InvalidOperationException("That address didn’t answer like Home Assistant."); }
        }

        var state = await Call(HttpMethod.Get, "states/" + id);
        var reading = Read(state);
        if (change is { Power: null, Level: null, Tone: null }) return reading;

        var data = new Dictionary<string, object> { ["entity_id"] = id };
        bool on = change.Power ?? (change.Level != null || change.Tone != null || reading.Power == true);
        byte[]? tone = on ? change.Tone : null;
        int? level = on ? change.Level : null;
        var modes = Attribute(state, "supported_color_modes") is { ValueKind: JsonValueKind.Array } list
            ? list.EnumerateArray().Select(m => m.GetString()).ToArray() : [];
        if (level is { } percent)
        {
            if (modes.All(m => m == "onoff")) throw new InvalidOperationException("This light can’t dim.");
            data["brightness"] = Raw(percent);
        }
        if (tone is { Length: 2 })
        {
            if (!modes.Contains("color_temp")) throw new InvalidOperationException("This light has no white temperature control.");
            int kelvin = (int)Math.Round(1_000_000.0 / Word(tone, 0));
            if (Number(state, "min_color_temp_kelvin") is { } low) kelvin = Math.Max(kelvin, (int)low);
            if (Number(state, "max_color_temp_kelvin") is { } high) kelvin = Math.Min(kelvin, (int)high);
            data["color_temp_kelvin"] = kelvin;
            tone = Mired(kelvin);
        }
        else if (tone != null)
        {
            if (!modes.Any(m => m is "xy" or "hs" or "rgb" or "rgbw" or "rgbww"))
                throw new InvalidOperationException("This light has no color control.");
            data["xy_color"] = new[] { Word(tone, 0) / 65535.0, Word(tone, 2) / 65535.0 };
        }
        await Call(HttpMethod.Post, "services/light/" + (on ? "turn_on" : "turn_off"), data);

        foreach (int delay in Settle)
        {
            await Task.Delay(delay, ct);
            reading = Read(await Call(HttpMethod.Get, "states/" + id));
            if (reading.Power == on
                && (level is not { } want || reading.Level is { } got && Math.Abs(Raw(got) - Raw(want)) <= 3)
                && (tone == null || Matches(reading.Tone, tone)))
                // Report the requested values: bulbs round them slightly.
                return new(on, level ?? reading.Level, tone ?? reading.Tone);
        }
        throw new InvalidOperationException("The light didn’t confirm the change. Refresh to check it.");
    }

    static Reading Read(JsonElement state)
    {
        string? value = state.ValueKind == JsonValueKind.Object && state.TryGetProperty("state", out var s) ? s.GetString() : null;
        if (value is not ("on" or "off")) throw new InvalidOperationException("Home Assistant reports this light as unavailable.");
        if (value == "off") return new(false);
        int? level = Number(state, "brightness") is { } raw ? Math.Clamp((int)Math.Round(raw / 2.55), 1, 100) : null;
        byte[]? tone = null;
        if (Attribute(state, "color_mode") is { ValueKind: JsonValueKind.String } mode && mode.GetString() == "color_temp")
        {
            if (Number(state, "color_temp_kelvin") is > 0 and var kelvin) tone = Mired((int)kelvin);
        }
        else if (Attribute(state, "xy_color") is { ValueKind: JsonValueKind.Array } xy && xy.GetArrayLength() == 2)
        {
            int x = (int)Math.Round(xy[0].GetDouble() * 65535), y = (int)Math.Round(xy[1].GetDouble() * 65535);
            if (x >= 0 && y > 0 && x + y <= 65535) tone = [(byte)x, (byte)(x >> 8), (byte)y, (byte)(y >> 8)];
        }
        return new(true, level, tone);
    }

    static JsonElement? Attribute(JsonElement state, string name) =>
        state.TryGetProperty("attributes", out var all) && all.ValueKind == JsonValueKind.Object
        && all.TryGetProperty(name, out var value) ? value : null;
    static double? Number(JsonElement state, string name) =>
        Attribute(state, name) is { ValueKind: JsonValueKind.Number } value ? value.GetDouble() : null;
    static int Raw(int percent) => Math.Clamp((int)Math.Round(percent * 2.55), 1, 255);
    static int Word(byte[] data, int i) => data[i] | data[i + 1] << 8;
    static byte[] Mired(int kelvin)
    {
        int mired = Math.Clamp((int)Math.Round(1_000_000.0 / kelvin), 153, 500);
        return [(byte)mired, (byte)(mired >> 8)];
    }
    // Loose on color: Home Assistant converts it to each bulb's own color space.
    static bool Matches(byte[]? got, byte[] want) => got?.Length == want.Length && (want.Length == 2
        ? Math.Abs(Word(got, 0) - Word(want, 0)) <= 4
        : Math.Abs(Word(got, 0) - Word(want, 0)) <= 4000 && Math.Abs(Word(got, 2) - Word(want, 2)) <= 4000);
}
