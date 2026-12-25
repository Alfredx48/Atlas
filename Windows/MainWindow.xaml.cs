using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Automation;
using Forms = System.Windows.Forms;

namespace Glowharp;

public partial class MainWindow : Window
{
    readonly Library data;
    readonly HueBle ble;
    readonly Commands queue = new();
    readonly HashSet<ulong> failed = [];
    readonly Dictionary<ulong,string> found = [];
    readonly Queue<string> log = new();
    CancellationTokenSource? operation;
    Forms.NotifyIcon? tray;
    ulong? selection;
    bool syncing, compact, pairing, exiting;
    Lamp[] Selected => data.Lamps.Where(l => selection == null || l.Address == selection).ToArray();
    static SolidColorBrush Ink(string hex) => new((Color)ColorConverter.ConvertFromString(hex));
    static readonly Brush Gold = Ink("#FFCB81");

    [STAThread]
    public static int Main(string[] args)
    {
        var test = args.Contains("--self-test");
        using var gate = new Mutex(true, test ? Guid.NewGuid().ToString() : "Glowharp.Desktop", out bool first);
        if (!first) { MessageBox.Show("Open Glowharp from the notification area beside the clock."); return 0; }
        try
        {
            var app = new Application();
            var window = new MainWindow(test);
            if (test)
            {
                window.Check();
                window.ble.Dispose();
                return 0;
            }
            return app.Run(window);
        }
        catch(Exception e)
        {
            if (test) { File.WriteAllText("smoke-error.txt",e.ToString()); return 1; }
            MessageBox.Show(e.ToString(),"Glowharp");
            return 1;
        }
    }

    MainWindow(bool test)
    {
        InitializeComponent();
        data = test ? new() : Library.Load();
        CollectionFilter.ItemsSource = new[] { "All scenes", "Originals", "Nature", "At home", "Electric" };
        CollectionFilter.SelectedIndex = 0;
        CollectionFilter.SelectionChanged += (_,_) => DrawGallery();
        ble = new HueBle(Log);
        Level.ValueChanged += (_,_) => {
            if (syncing) return;
            Percent.Text = $"Setting {Level.Value:0}%";
            Send("Brightness", new(true,(int)Level.Value),true);
        };
        foreach (var hex in new[]{"#FF585D","#FF912D","#FFD765","#50E58A","#36DDFF","#5678FF","#BA71FF","#FF67CC"})
        {
            var b = Btn("",()=>Send("Color",new(true,Tone:Palette.FromHex(hex)),true));
            b.Background = Ink(hex); b.Width = b.Height = 32; b.Padding = new(0);
            b.ToolTip = hex; AutomationProperties.SetName(b,"Color "+hex); Colors.Children.Add(b);
        }
        Colors.Children.Add(Btn("More colors",()=>{
            using var dlg = new Forms.ColorDialog { FullOpen=true };
            if (dlg.ShowDialog()==Forms.DialogResult.OK)
                Send("Color",new(true,Tone:Palette.FromHex($"#{dlg.Color.ToArgb() & 0xffffff:X6}")),true);
        }));
        foreach (int k in new[]{2200,2700,4000,6500})
        {
            var tone=Palette.White(k);
            var preset=Btn($"{k} K",()=>Send("White",new(true,Tone:tone),true));
            preset.Background=Ink(Palette.ToHex(tone));
            preset.Foreground=Brushes.Black;
            preset.Padding=new Thickness(8,8,8,8);
            Colors.Children.Add(preset);
        }
        Draw(); DrawGallery();
        Say(data.Lamps.Count==0 ? "Switch on the wall power, then scan for Bluetooth Hue bulbs or add a network light." : "Showing last known readings. Refresh to check the bulbs.");
        if (test) return;
        Application.Current.Activated += (_,_)=>PrepareLights();
        MouseEnter += (_,_)=>{ if (IsActive) PrepareLights(); };
        Hero.MouseEnter += (_,_)=>{ if (IsActive) PrepareLights(); };
        StateChanged += (_,_)=>{ if (WindowState==WindowState.Minimized) ble.CancelPrewarm(); };
        Application.Current.Deactivated += (_,_)=>ble.CancelPrewarm();
        var menu = new Forms.ContextMenuStrip();
        menu.Items.Add("Open Glowharp",null,(_,_)=>Restore());
        menu.Items.Add("All on",null,(_,_)=>All(true));
        menu.Items.Add("All off",null,(_,_)=>All(false));
        menu.Items.Add("Quit",null,(_,_)=>{exiting=true;Close();});
        tray = new Forms.NotifyIcon { Text="Glowharp",Icon=System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!),ContextMenuStrip=menu,Visible=true };
        menu.Opened += (_,_)=>PrepareLights();
        tray.Click += (_,e)=>{ if (e is Forms.MouseEventArgs {Button:Forms.MouseButtons.Left}) Restore(); };
        Closing += (_,e)=>{ if (!exiting) {e.Cancel=true; ble.CancelPrewarm(); Hide();} };
        Closed += (_,_)=>{ Cancel(); tray.Dispose(); ble.Dispose(); };
    }

    void PrepareLights()
    {
        if (!exiting && operation==null && data.Lamps.Count>0)
            ble.Prewarm(data.Lamps.Where(l=>l.IsBluetooth).Select(l=>l.Address).ToArray());
    }

    void Restore() { Show(); WindowState=WindowState.Normal; Activate(); }
    void All(bool on) { selection=null; Draw(); Send(on?"All on":"All off",new(on)); }
    void Log(string text)
    {
        if (!Dispatcher.CheckAccess()) { Dispatcher.InvokeAsync(()=>Log(text)); return; }
        log.Enqueue($"{DateTime.Now:HH:mm:ss.fff}  {text}");
        while(log.Count>400) log.Dequeue();
    }
    void Say(string message) { Notice.Text=message; Notice.ToolTip=message; Log(message); }
    void Persist()
    {
        try { data.Save(); }
        catch(Exception e) { Say("Could not save changes: "+e.Message); }
    }
    static Button Btn(string title, Action click, bool accent=false)
    {
        var b = new Button {Content=title};
        if(accent) { b.Background=Gold; b.Foreground=Brushes.Black; }
        b.Click+=(_,_)=>click();
        return b;
    }
    void Draw()
    {
        var lamps = Selected;
        Target.Text=selection==null?"All lights":lamps.FirstOrDefault()?.Name;
        int lit=lamps.Count(l=>l.Power==true);
        bool unknown=lamps.Any(l=>l.Power==null || failed.Contains(l.Address));
        Summary.Text=lamps.Length==0?"No lights paired":$"{lit} of {lamps.Length} on · last known"+(unknown?" · check connection":"");
        Controls.IsEnabled=Power.IsEnabled=lamps.Length>0 && !pairing;
        Power.Children.Clear();
        foreach(bool on in new[]{false,true})
            if (unknown || (on ? lit<lamps.Length : lit>0))
                Power.Children.Add(Btn(on?"Turn on":"Turn off",()=>Send(on?"On":"Off",new(on)),true));
        var levels=lamps.Where(l=>l.Power==true).Select(l=>l.Level).Distinct().ToArray();
        if (!Level.IsMouseCaptureWithin && operation==null)
        {
            syncing=true; Level.Value=levels.FirstOrDefault()??1; syncing=false;
            Percent.Text=lit==0?"—":levels.Length>1?"Mixed":levels[0] is int n?$"{n}%":"Unknown";
        }
        Devices.Children.Clear();
        Devices.Children.Add(Btn("All lights",()=>{selection=null;Draw();},selection==null));
        foreach(var lamp in data.Lamps)
        {
            var item=new StackPanel {Margin=new Thickness(0,10,0,0)};
            var name=Btn(lamp.Name,()=>{selection=lamp.Address;Draw();},selection==lamp.Address);
            name.Content=new TextBlock {Text=lamp.Name,TextTrimming=TextTrimming.CharacterEllipsis,MaxWidth=190};
            item.Children.Add(name);
            item.Children.Add(new TextBlock {Text=(failed.Contains(lamp.Address)?"Unreachable · ":"")+lamp.Status,Foreground=lamp.Power==true && lamp.Tone!=null?Ink(Palette.ToHex(lamp.Tone)):Brushes.LightGray,TextWrapping=TextWrapping.Wrap,Margin=new(6)});
            var row=new WrapPanel();
            foreach(bool on in new[]{true,false}) row.Children.Add(Btn(on?"On":"Off",()=>Submit(lamp.Name,new(){{lamp.Address,new(on)}})));
            row.Children.Add(Btn("Edit",()=>Edit(lamp)));
            item.Children.Add(row); Devices.Children.Add(item);
        }
        foreach(var (address,name) in found.Where(p=>data.Lamps.All(l=>l.Address!=p.Key)))
            Devices.Children.Add(Btn($"+ {name} · {address & 65535:X4}",()=>_ = Pair(address)));
        Custom.Children.Clear();
        foreach(var (name,scene) in data.Saved)
        {
            var b=Btn(name,()=>Submit(name,scene.Where(p=>Selected.Any(l=>l.Address==p.Key)).ToDictionary(p=>p.Key,p=>p.Value)));
            var menu=new ContextMenu();
            var remove=new MenuItem {Header="Delete saved scene"};
            remove.Click+=(_,_)=>{if(Confirm($"Delete {name}?")) {data.Saved.Remove(name);Persist();Draw();}};
            menu.Items.Add(remove); b.ContextMenu=menu; Custom.Children.Add(b);
        }
    }

    void DrawGallery()
    {
        Gallery.Children.Clear();
        foreach(var recipe in Palette.Recipes.Where(r=>compact ? data.Pins.Contains(r.Id)
            : CollectionFilter.SelectedIndex == 0 || r.Collection == CollectionFilter.SelectedItem as string))
        {
            var b=Btn(recipe.Name,()=>{
                var lamps=Selected;
                var values=new Dictionary<ulong,Change>();
                for(int i=0;i<lamps.Length;i++) values[lamps[i].Address]=new(true,recipe.Percent,recipe.Tone(i,lamps.Length));
                Submit(recipe.Name,values);
            });
            b.Width=compact?145:170; b.Height=compact?66:105; b.Padding=new(0);
            var path=Path.Combine(AppContext.BaseDirectory,"Art",$"gallery{recipe.Id}.imageset","cover.jpg");
            Brush art=File.Exists(path)?new ImageBrush(new BitmapImage(new Uri(path))) {Stretch=Stretch.UniformToFill}:
                new LinearGradientBrush(new GradientStopCollection(recipe.Colors.Select((hex,i) =>
                    new GradientStop(Ink(hex).Color, (double)i / Math.Max(1,recipe.Colors.Length-1)))),35);
            b.ToolTip = $"{recipe.Name} · {recipe.Percent}%";
            var cover=new Border {Width=b.Width,Height=b.Height,CornerRadius=new(12),Background=art};
            cover.Child=new Border {CornerRadius=new(12),Background=new LinearGradientBrush(ColorsTransparent,Color.FromArgb(220,0,0,0),90),
                Child=new TextBlock {Text=recipe.Name,VerticalAlignment=VerticalAlignment.Bottom,Margin=new(10),TextWrapping=TextWrapping.Wrap}};
            b.Content=cover; AutomationProperties.SetName(b,recipe.Name);
            var pin=new MenuItem { Header=data.Pins.Contains(recipe.Id)?"Remove from mini panel":"Pin to mini panel" };
            pin.Click+=(_,_)=>{if(!data.Pins.Remove(recipe.Id)) data.Pins.Add(recipe.Id); Persist(); DrawGallery();};
            b.ContextMenu=new ContextMenu(); b.ContextMenu.Items.Add(pin);
            Gallery.Children.Add(b);
        }
    }
    static Color ColorsTransparent => Color.FromArgb(0,0,0,0);

    void Send(string title,Change change,bool live=false) =>
        Submit(title,Selected.ToDictionary(l=>l.Address,_=>change),live);

    void Submit(string name,Dictionary<ulong,Change> values,bool live=false)
    {
        if(pairing) {Say("Finish scanning or pairing first.");return;}
        if(values.Count==0) {Say("No matching lights. Choose All lights or add a bulb.");return;}
        queue.Add(new(name,values,live));
        if(operation==null) _=Drain();
    }
    void Cancel() { queue.Clear(); operation?.Cancel(); }
    void StopClick(object sender,RoutedEventArgs e) => Cancel();
    void RefreshClick(object sender,RoutedEventArgs e) => Send("Refresh",new());
    void ScanClick(object sender,RoutedEventArgs e) => _=Pair(null);
    CancellationToken Begin()
    {
        operation=new(); Stop.Visibility=Visibility.Visible;
        Scan.IsEnabled=Add.IsEnabled=Refresh.IsEnabled=false;
        return operation.Token;
    }
    void End()
    {
        operation?.Dispose(); operation=null;
        Stop.Visibility=Visibility.Collapsed;
        Scan.IsEnabled=Add.IsEnabled=Refresh.IsEnabled=true;
        pairing=false; Draw();
    }
    async Task Drain()
    {
        var token=Begin();
        try
        {
            while(queue.Pop() is {} job)
            {
                Say(job.Name+" · contacting lights…");
                var targets=data.Lamps.Where(l=>job.Values.ContainsKey(l.Address)).ToArray();
                var batch=new WriteGate(targets.Count(l=>l.IsBluetooth));
                var errors=await Task.WhenAll(targets.Select(async lamp=>{
                    try
                    {
                        if(lamp.IsBluetooth)
                            await ble.ApplyAsync(lamp.Address,job.Values[lamp.Address],
                                r=>Dispatcher.Invoke(()=>lamp.Confirm(r)),token,batch);
                        else
                        {
                            var reading=await NetworkAsync(lamp,job.Values[lamp.Address],token);
                            Dispatcher.Invoke(()=>lamp.Confirm(reading));
                        }
                        failed.Remove(lamp.Address);
                        return null;
                    }
                    catch(OperationCanceledException) when(token.IsCancellationRequested) {throw;}
                    catch(Exception ex) {failed.Add(lamp.Address);return lamp.Name+" · "+ex.Message;}
                }));
                token.ThrowIfCancellationRequested();
                string[] issues=errors.OfType<string>().ToArray();
                Say($"{job.Name} · {targets.Length-issues.Length} of {targets.Length} confirmed  "+string.Join("  ",issues));
                Persist();
            }
        }
        catch(OperationCanceledException) {Say("Stopped. Refresh to check changes already sent."); Persist();}
        catch(Exception e) {Say(e.Message); queue.Clear();}
        finally {End();}
    }

    async Task Pair(ulong? address)
    {
        if(operation!=null) return;
        ble.CancelPrewarm();
        pairing=true;
        var ct=Begin();
        try
        {
            if(address is not ulong id)
            {
                Say("Scanning nearby Bluetooth lights…");
                found.Clear(); Draw();
                foreach(var p in await ble.ScanAsync(ct)) found[p.Key]=p.Value;
                Say(found.Keys.Any(k=>data.Lamps.All(l=>l.Address!=k))?"In Hue, open Settings → Voice assistants → Alexa or Google Home → Make discoverable. Then choose a bulb here.":"No new bulbs found. Close Hue on your phone and move closer.");
                return;
            }
            Say("Accept the Windows pairing prompt for your bulb.");
            await ble.PairAsync(id,ct);
            var lamp=new Lamp {Address=id,Name="Lamp "+(data.Lamps.Count+1)};
            await ble.ApplyAsync(id,new(),r=>Dispatcher.Invoke(()=>lamp.Confirm(r)),ct);
            ct.ThrowIfCancellationRequested();
            if(lamp.Power==null) throw new InvalidOperationException("No power reading received.");
            data.Lamps.Add(lamp); found.Remove(id);
            Say(lamp.Name+" added. Use Edit to rename it."); Persist();
        }
        catch(OperationCanceledException) {Say("Stopped.");}
        catch(Exception ex) {Say(ex.Message);}
        finally {End();}
    }

    bool Confirm(string title) => MessageBox.Show(this,title,"Glowharp",MessageBoxButton.YesNo)==MessageBoxResult.Yes;
    Window Dialog(string title,StackPanel content) => new() {Title=title, Owner=this,Width=400,SizeToContent=SizeToContent.Height,
        WindowStartupLocation=WindowStartupLocation.CenterOwner,Background=Background,Foreground=Foreground,Resources=Resources,Content=content};
    void Edit(Lamp lamp)
    {
        var box=new TextBox {Text=lamp.Name,MaxLength=48};
        var body=new StackPanel {Margin=new(18)};
        var win=Dialog("Edit light",body);
        body.Children.Add(box);
        body.Children.Add(Btn("Save name",()=>{
            if(box.Text.Trim().Length==0) return;
            lamp.Name=box.Text.Trim();Persist(); Draw();win.Close();
        },true));
        body.Children.Add(Btn("Remove from Glowharp",()=>{
            if(operation!=null) {MessageBox.Show(win,"Wait until the current operation ends.");return;}
            if(MessageBox.Show(win,"Remove this light from this PC’s Glowharp library?","Glowharp",MessageBoxButton.YesNo)!=MessageBoxResult.Yes)return;
            if(lamp.IsBluetooth) ble.Forget(lamp.Address);data.Lamps.Remove(lamp);selection=null;Persist();Draw();win.Close();
        }));
        win.ShowDialog();
    }
    void SaveClick(object sender,RoutedEventArgs e)
    {
        var lamps=Selected;
        if(operation!=null || lamps.Length==0 || lamps.Any(l=>l.Power==null || failed.Contains(l.Address)))
        {Say("Refresh your lights and wait for confirmation before saving.");return;}
        var snapshot=lamps.ToDictionary(l=>l.Address,l=>l.Power==true?new Change(true,l.Level,l.Tone):new Change(false));
        var box=new TextBox {MaxLength=48};
        var body=new StackPanel {Margin=new(18)};
        var win=Dialog("Save last confirmed settings",body);
        body.Children.Add(box);
        body.Children.Add(Btn("Save scene",()=>{
            string name=box.Text.Trim();
            if(name.Length==0)return;
            if(data.Saved.ContainsKey(name) && MessageBox.Show(win,"Replace this saved scene?","Glowharp",MessageBoxButton.YesNo)!=MessageBoxResult.Yes)return;
            data.Saved[name]=snapshot;Persist();Draw();win.Close();
        },true));
        win.ShowDialog();
    }
    void LogClick(object sender,RoutedEventArgs e)
    {
        var body=new StackPanel {Margin=new(14)};
        var win=Dialog("Glowharp · debug log",body);win.Width=660;
        var box=new TextBox {Text=string.Join(Environment.NewLine,log.Reverse()),IsReadOnly=true,Height=370,VerticalScrollBarVisibility=ScrollBarVisibility.Auto,TextWrapping=TextWrapping.Wrap};
        body.Children.Add(box);
        body.Children.Add(Btn("Copy",()=>{try{Clipboard.SetText(box.Text);}catch(Exception ex){MessageBox.Show(win,ex.Message);}},true));
        win.ShowDialog();
    }
    void MiniClick(object sender,RoutedEventArgs e)
    {
        compact=!compact; Topmost=compact; WindowState=WindowState.Normal;
        Sidebar.Visibility=Logs.Visibility=Refresh.Visibility=ScenesHeader.Visibility=Controls.Visibility=compact?Visibility.Collapsed:Visibility.Visible;
        Gallery.Margin=new Thickness(0,compact?12:0,0,0);
        Mini.Content=compact?"Expand":"Mini panel";
        MinWidth=compact?390:780;MinHeight=compact?350:560;
        Width=compact?420:1090;Height=compact?555:790;
        selection=null;Draw();DrawGallery();
    }
    void Check()
    {
        static void Require(bool ok) { if(!ok)throw new Exception("Desktop self-test failed"); }
        Require(Palette.Recipes.Select(r=>r.Id).Order().SequenceEqual(Enumerable.Range(0,194)));
        for (int i=1;i<=4;i++) {
            CollectionFilter.SelectedIndex=i;
            Require(Gallery.Children.Count==(i==1?44:50));
        }
        CollectionFilter.SelectedIndex=0;
        Require(Gallery.Children.Count==194 && Directory.GetFiles(Path.Combine(AppContext.BaseDirectory,"Art"),"*.jpg",SearchOption.AllDirectories).Length==24);
        foreach(var r in Palette.Recipes)
            for(int i=0;i<3;i++)Require(Palette.ToHex(r.Tone(i,3)).StartsWith('#'));
        var whites=Colors.Children.OfType<Button>().Where(b=>b.Content is string t && t.EndsWith(" K")).ToArray();
        Require(whites.Length==4 && whites.Select(b=>b.Background.ToString()).Distinct().Count()==4);
        Require(Palette.White(2700).SequenceEqual(new byte[]{114,1}));
        data.Lamps.Add(new Lamp {Address=1,Name="A",Power=true,Level=90});
        data.Lamps.Add(new Lamp {Address=2,Name="B",Power=false});
        Draw(); Require(Power.Children.Count==2);
        var panel=(FrameworkElement)Content;
        panel.Measure(new Size(1060,740)); panel.Arrange(new Rect(0,0,1060,740)); panel.UpdateLayout();
        if(Environment.GetEnvironmentVariable("GLOWHARP_RENDER_TEST")=="1")
        {
            var image=new RenderTargetBitmap(1060,740,96,96,PixelFormats.Pbgra32);
            image.Render(panel);
            var png=new PngBitmapEncoder(); png.Frames.Add(BitmapFrame.Create(image));
            using var file=File.Create("Glowharp-test.png");png.Save(file);
        }
        selection=1;Draw();Require(((Button)Power.Children[0]).Content.ToString()=="Turn off");
        MiniClick(this,new());Require(Gallery.Children.Count==6 && Topmost);
        queue.Add(new("a",new(){{1,new(true,10)}},true));
        queue.Add(new("a",new(){{1,new(true,45)}},true));
        queue.Add(new("all",new(){{1,new(true,80)},{2,new(true,80)}},true));
        Require(queue.Pop()!.Values[1].Level==45 && queue.Pop()!.Values.Count==2 && queue.Pop()==null);
        CheckNetwork(Require);
        DirectLan.SelfTest();
    }
}
