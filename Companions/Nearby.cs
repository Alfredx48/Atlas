using System.Net;
using System.Net.NetworkInformation;
using System.Security.Cryptography;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;
using Windows.Networking;
using Windows.Networking.ServiceDiscovery.Dnssd;
using Windows.Networking.Sockets;
using Windows.Storage.Streams;
using Profiles = Windows.Networking.Connectivity.NetworkInformation;

namespace Glowharp;

public partial class MainWindow
{
    StreamSocketListener? nearby;
    DnssdServiceInstance? service;
    DateTime nextInvite;
    int inviteBusy;
    static readonly string TrustedFile=Path.Combine(Library.Folder,"trusted-network.txt");

    // Follow DHCP only on the adapter and Windows network profile the user selected.
    static IPAddress? TrustedAddress(IPAddress? selected,bool enroll=false)
    {
        if(selected==null) return null;
        try {
            var profiles=Profiles.GetConnectionProfiles();
            foreach(var nic in NetworkInterface.GetAllNetworkInterfaces()) {
                if(nic.OperationalStatus!=OperationalStatus.Up || !Guid.TryParse(nic.Id,out var id)) continue;
                var profile=profiles.FirstOrDefault(p=>p.NetworkAdapter?.NetworkAdapterId==id);
                if(profile==null || string.IsNullOrWhiteSpace(profile.ProfileName)) continue;
                var tag=id.ToString()+"\n"+profile.ProfileName;
                var ips=nic.GetIPProperties().UnicastAddresses.Select(x=>x.Address).Where(PrivateAddress).ToList();
                if(enroll && ips.Contains(selected)) { File.WriteAllText(TrustedFile,tag); return selected; }
                if(!enroll && File.Exists(TrustedFile) && File.ReadAllText(TrustedFile)==tag)
                    return ips.FirstOrDefault(x=>x.GetAddressBytes().Take(3).SequenceEqual(selected.GetAddressBytes().Take(3)));
            }
            if(!enroll && !File.Exists(TrustedFile) && Addresses(false).Contains(selected)) return TrustedAddress(selected,true);
        } catch(Exception) { return null; }
        return null;
    }

    void StopNearby() {
        nearby?.Dispose();
        nearby=null;
        service=null;
    }

    async void StartNearby(IPAddress ip) {
        if(nearby!=null || homePhone==null) return;
        var listener=new StreamSocketListener();
        nearby=listener;
        try {
            listener.ConnectionReceived+=OnInvite;
            await listener.BindEndpointAsync(new HostName(ip.ToString()),"43822");
            if(nearby!=listener) return;
            var registration=new DnssdServiceInstance("Atlas Desktop._atlas-pair._tcp.local.",null,43822);
            var adapter=Profiles.GetHostNames().FirstOrDefault(h=>h.CanonicalName==ip.ToString())?.IPInformation?.NetworkAdapter;
            if(adapter==null) throw new IOException();
            var result=await registration.RegisterStreamSocketListenerAsync(listener,adapter);
            if(nearby!=listener) return;
            if(result.Status!=DnssdRegistrationStatus.Success) throw new IOException(result.Status.ToString());
            service=registration;
            Log("Nearby pairing ready.");
        } catch(Exception e) {
            if(nearby==listener){ StopNearby(); Log("Discovery unavailable: "+e.GetType().Name+" "+e.HResult); }
        }
    }

    async void OnInvite(StreamSocketListener sender,StreamSocketListenerConnectionReceivedEventArgs args) {
        using var socket=args.Socket;
        if(Interlocked.Exchange(ref inviteBusy,1)!=0) return;
        try {
            using var deadline=new CancellationTokenSource(TimeSpan.FromSeconds(70));
            using var reader=new DataReader(socket.InputStream);
            if(await reader.LoadAsync(270).AsTask(deadline.Token).WaitAsync(TimeSpan.FromSeconds(5))!=270) return;
            var pub=new byte[270];
            reader.ReadBytes(pub);
            using var rsa=RSA.Create();
            rsa.ImportRSAPublicKey(pub,out int length);
            if(length!=270 || rsa.KeySize!=2048 || !rsa.ExportRSAPublicKey().SequenceEqual(pub)) return;
            var number=Convert.ToHexString(SHA256.HashData(pub))[..10];
            var payload=await Dispatcher.InvokeAsync(()=>Invite(sender,number),DispatcherPriority.Normal,deadline.Token);
            if(payload==null || sender!=nearby || deadline.IsCancellationRequested) return;
            using var writer=new DataWriter(socket.OutputStream);
            writer.WriteBytes(rsa.Encrypt(payload,RSAEncryptionPadding.OaepSHA256));
            await writer.StoreAsync().AsTask(deadline.Token);
        } catch(Exception) { /* An interrupted or invalid invitation grants no access. */ }
        finally { Interlocked.Exchange(ref inviteBusy,0); }
    }

    byte[]? Invite(StreamSocketListener listener,string number) {
        if(listener!=nearby || phoneKey==null || homePhone==null || DateTime.UtcNow<nextInvite || exiting) return null;
        nextInvite=DateTime.UtcNow.AddSeconds(12);
        var key=phoneKey;
        var panel=new StackPanel { Margin=new Thickness(24) };
        var window=new Window {Title="Pair with Atlas Desktop",Width=425,SizeToContent=SizeToContent.Height,
            WindowStartupLocation=WindowStartupLocation.CenterScreen,Content=panel,Topmost=true,ResizeMode=ResizeMode.NoResize};
        panel.Children.Add(new TextBlock { Text="Approve only if this code matches the one on your iPhone.",TextWrapping=TextWrapping.Wrap });
        panel.Children.Add(new TextBlock { Text=number.Insert(5," "),FontSize=34,Margin=new Thickness(0,12,0,12) });
        panel.Children.Add(new TextBlock { Text="This grants control of lights, PC power, approved scripts and desktop AI. Deny unexpected requests.",TextWrapping=TextWrapping.Wrap });
        var buttons=new StackPanel {Orientation=Orientation.Horizontal,HorizontalAlignment=HorizontalAlignment.Right};
        panel.Children.Add(buttons);
        var deny=new Button {Content="Deny",IsCancel=true,IsDefault=true,Padding=new Thickness(12,6,12,6),Margin=new Thickness(5)};
        var grant=new Button {Content="Approve",Padding=new Thickness(12,6,12,6),Margin=new Thickness(5)};
        buttons.Children.Add(deny); buttons.Children.Add(grant);
        grant.Click+=(_,_)=>window.DialogResult=true;
        var timer=new DispatcherTimer {Interval=TimeSpan.FromSeconds(55)};
        timer.Tick+=(_,_)=>window.Close();
        timer.Start();
        try {
            if(window.ShowDialog()!=true || key!=phoneKey || listener!=nearby || homePhone==null || exiting) return null;
            return key.Concat(phone?.Endpoint.Address.GetAddressBytes() ?? new byte[4]).ToArray();
        } finally { timer.Stop(); }
    }
}
