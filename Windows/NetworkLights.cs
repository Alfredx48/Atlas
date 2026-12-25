using System.Net;
using System.Net.Http;
using System.Net.Sockets;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;

namespace Glowharp;

public partial class MainWindow
{
    static bool PrivateAddress(byte[] ip) => ip[3] is > 0 and < 255 &&
        (ip[0] == 10 || ip[0] == 192 && ip[1] == 168 || ip[0] == 172 && ip[1] is >= 16 and <= 31);

    static string Ip(string text)
    {
        text = text.Trim();
        // The round trip rejects shorthand such as "1" or "010.0.0.1".
        if (!IPAddress.TryParse(text, out var ip) || ip.AddressFamily != AddressFamily.InterNetwork || ip.ToString() != text
            || !PrivateAddress(ip.GetAddressBytes()))
            throw new ArgumentException("Enter the light’s IPv4 address, such as 192.168.1.40.");
        return text;
    }

    static async Task<Reading> NetworkAsync(Lamp lamp, Change change, CancellationToken ct, HttpClient? http = null)
    {
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(ct);
        limit.CancelAfter(TimeSpan.FromSeconds(30));
        try
        {
            return lamp.Kind switch
            {
                Lamp.Assistant => await HomeAssistant.ApplyAsync(lamp.Endpoint!, lamp.Entity!, lamp.Secret!, change, limit.Token, http),
                "WiZ" or "LIFX" or "Govee" => await DirectLan.ApplyAsync(lamp.Kind, Ip(lamp.Endpoint!), change, limit.Token),
                _ => throw new InvalidOperationException("This version can’t control this type of light.")
            };
        }
        catch (OperationCanceledException) when (!ct.IsCancellationRequested) { throw new TimeoutException("The light timed out."); }
    }

    void AddClick(object sender, RoutedEventArgs e)
    {
        if (operation != null) { Say("Wait until the current operation ends."); return; }
        var body = new StackPanel { Margin = new(18) };
        var win = Dialog("Add network light", body);
        body.Children.Add(new TextBlock { Text = "Experimental · Add each bulb only once. Use a trusted network and a dedicated account for Home Assistant.", TextWrapping = TextWrapping.Wrap });
        T Field<T>(StackPanel panel, string label, T input) where T : Control
        {
            panel.Children.Add(new TextBlock { Text = label, Margin = new(0, 9, 0, 3), TextWrapping = TextWrapping.Wrap });
            AutomationProperties.SetName(input, label);
            panel.Children.Add(input);
            return input;
        }
        var kind = Field(body, "Connect through", new ComboBox { Foreground = Brushes.Black, Padding = new(8, 5, 8, 5),
            ItemsSource = new[] { "Home Assistant (Hue Bridge, Matter and more)", "WiZ", "LIFX", "Govee" }, SelectedIndex = 0 });
        var name = Field(body, "Name", new TextBox { MaxLength = 48 });
        var assistant = new StackPanel();
        var url = Field(assistant, "Home Assistant address (https://)", new TextBox());
        var entity = Field(assistant, "Light entity ID (light.kitchen)", new TextBox());
        var token = Field(assistant, "Long-lived access token (stored encrypted for this Windows user)",
            new PasswordBox { Padding = new(9, 6, 9, 6) });
        var direct = new StackPanel { Visibility = Visibility.Collapsed };
        var ip = Field(direct, "Light’s IPv4 address on this network", new TextBox());
        direct.Children.Add(new TextBlock { Text = "For Govee, first turn on LAN Control in the Govee Home app.",
            Margin = new(0, 6, 0, 0), TextWrapping = TextWrapping.Wrap });
        body.Children.Add(assistant); body.Children.Add(direct);
        kind.SelectionChanged += (_, _) =>
        {
            assistant.Visibility = kind.SelectedIndex == 0 ? Visibility.Visible : Visibility.Collapsed;
            direct.Visibility = kind.SelectedIndex == 0 ? Visibility.Collapsed : Visibility.Visible;
        };
        var error = new TextBlock { Foreground = Ink("#FFD69F"), TextWrapping = TextWrapping.Wrap, Margin = new(0, 8, 0, 8) };
        body.Children.Add(error);
        Button add = null!;
        add = Btn("Check and add", async () =>
        {
            if (operation != null) return;
            Lamp lamp;
            try
            {
                lamp = kind.SelectedIndex == 0
                    ? new() { Kind = Lamp.Assistant, Endpoint = HomeAssistant.Url(url.Text), Entity = HomeAssistant.Entity(entity.Text),
                        Secret = HomeAssistant.Protect(token.Password) }
                    : new() { Kind = (string)kind.SelectedItem, Endpoint = Ip(ip.Text) };
                if (data.Lamps.Any(l => l.Kind == lamp.Kind && l.Endpoint == lamp.Endpoint && l.Entity == lamp.Entity))
                    throw new ArgumentException("That light is already added.");
            }
            catch (Exception ex) { error.Text = ex.Message; return; }
            lamp.Address = Lamp.NewNetworkAddress();
            lamp.Name = name.Text.Trim() is { Length: > 0 } given ? given : "Lamp " + (data.Lamps.Count + 1);
            pairing = true; add.IsEnabled = false; error.Text = "Checking the light…";
            var ct = Begin();
            Draw();
            try
            {
                var reading = await NetworkAsync(lamp, new(), ct);
                ct.ThrowIfCancellationRequested();
                if (reading.Power == null) throw new InvalidOperationException("No power reading received.");
                lamp.Confirm(reading);
                data.Lamps.Add(lamp);
                try { data.Save(); }
                catch { data.Lamps.Remove(lamp); throw new IOException("Could not save the network light."); }
                Say(lamp.Name + " added."); win.Close();
            }
            catch (OperationCanceledException) { Say("Stopped."); }
            catch (Exception ex) { error.Text = ex.Message; Say(ex.Message); }
            finally { End(); add.IsEnabled = true; }
        }, true);
        body.Children.Add(add);
        win.Closed += (_, _) => { if (pairing) operation?.Cancel(); };
        win.ShowDialog();
    }

    // Answers like a Home Assistant light that applies each service call.
    sealed class FakeAssistant : HttpMessageHandler
    {
        public readonly List<string> Calls = [];
        public string State = "off";
        public HttpStatusCode Status = HttpStatusCode.OK;
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken ct)
        {
            if (request.Headers.Authorization?.ToString() != "Bearer test-token") return new(HttpStatusCode.Unauthorized);
            if (Status != HttpStatusCode.OK) return new(Status);
            if (request.Method == HttpMethod.Post)
            {
                Calls.Add(request.RequestUri!.AbsolutePath + " " + await request.Content!.ReadAsStringAsync(ct));
                State = request.RequestUri.AbsolutePath.EndsWith("turn_on") ? "on" : "off";
                return new(HttpStatusCode.OK) { Content = new StringContent("[]") };
            }
            return new(HttpStatusCode.OK) { Content = new StringContent($$"""
                {"state":"{{State}}","attributes":{"supported_color_modes":["color_temp","xy"],"color_mode":"color_temp",
                "brightness":102,"color_temp_kelvin":2703} }
                """) };
        }
    }

    void CheckNetwork(Action<bool> require)
    {
        static bool Rejects(Action action) { try { action(); return false; } catch (ArgumentException) { return true; } }
        require(HomeAssistant.Url("https://ha.example:8123/") == "https://ha.example:8123");
        foreach (var bad in new[] { "http://ha.example", "https://user:pw@ha.example", "https://ha.example?a=1", "ha.example" })
            require(Rejects(() => HomeAssistant.Url(bad)));
        require(Rejects(() => HomeAssistant.Entity("switch.a")) && Rejects(() => HomeAssistant.Entity("light.a/../b")));
        require(Ip(" 192.168.1.4 ") == "192.168.1.4");
        foreach (var bad in new[] { "1", "010.0.0.1", "0.0.0.0", "255.255.255.255", "8.8.8.8", "192.168.1.255", "::1", "bulb.local" })
            require(Rejects(() => Ip(bad)));

        var lamp = new Lamp { Address = Lamp.NewNetworkAddress(), Kind = Lamp.Assistant, Endpoint = "https://ha.example",
            Entity = "light.desk", Secret = HomeAssistant.Protect("test-token") };
        require(!lamp.IsBluetooth && new Lamp { Address = 0xFFFFFFFFFFFF }.IsBluetooth);
        var saved = System.Text.Json.JsonSerializer.Serialize(lamp);
        require(!saved.Contains("test-token") && System.Text.Json.JsonSerializer.Deserialize<Lamp>(saved) is { IsBluetooth: false });

        var fake = new FakeAssistant();
        using var http = HomeAssistant.Client(fake);
        Reading Run(Change change) => Task.Run(() => NetworkAsync(lamp, change, default, http)).GetAwaiter().GetResult();
        require(Run(new()) is { Power: false } && fake.Calls.Count == 0);
        require(Run(new(true, 40, Palette.White(2700))) is { Power: true, Level: 40, Tone.Length: 2 });
        require(fake.Calls[0].StartsWith("/api/services/light/turn_on ") && fake.Calls[0].Contains("\"brightness\":102"));
        require(Run(new(false)) is { Power: false } && fake.Calls[1].StartsWith("/api/services/light/turn_off "));
        void CheckRejected(string expected)
        {
            try { Run(new(true)); }
            catch (InvalidOperationException e) when (e.Message.Contains(expected) && !e.Message.Contains("test-token"))
            {
                require(fake.Calls.Count == 2);
                return;
            }
            throw new Exception("Invalid status accepted");
        }
        fake.State = "unavailable";
        CheckRejected("unavailable");
        fake.Status = HttpStatusCode.Unauthorized;
        CheckRejected("rejected");
        fake.Status = HttpStatusCode.Redirect;
        CheckRejected("redirected");
    }
}
