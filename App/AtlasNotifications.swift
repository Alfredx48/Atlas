import SwiftUI
import UserNotifications
import UIKit

@MainActor final class AtlasNotifications: NSObject, UIApplicationDelegate, ObservableObject {
    @Published var status = ""
    @Published var saving = false
    private var pending: (host:String, id:String, kinds:[String])?
    private var timeout: Task<Void,Never>?
    private static let subscription = "watchSubscribedClient"

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey:Any]? = nil) -> Bool {
        if UserDefaults.standard.string(forKey:Self.subscription) != nil {
            application.registerForRemoteNotifications()
        }
        return true
    }

    func enable(_ kinds:[String], id:String) async {
        guard let host=DesktopClient.coreHost, !saving else { return }
        saving=true
        status="Checking notification permission…"
        do {
            guard try await UNUserNotificationCenter.current().requestAuthorization(options:[.alert]) else {
                finish("Allow alerts for Atlas in iPhone Settings.")
                return
            }
            pending=(host,id,kinds)
            status="Registering with Apple…"
            timeout=Task {
                do { try await Task.sleep(for:.seconds(30)) } catch { return }
                finish("Apple didn’t respond. Try again later.")
            }
            UIApplication.shared.registerForRemoteNotifications()
        } catch { finish("Unable to request notification access.") }
    }

    private func finish(_ message:String) {
        timeout?.cancel()
        pending=nil
        saving=false
        status=message
    }

    func disable(id:String) async {
        guard let host=DesktopClient.coreHost,!saving else {return}
        saving=true
        await apply(host:host,id:id,kinds:[],token:nil)
    }

    func application(_ application:UIApplication,didFailToRegisterForRemoteNotificationsWithError error:Error) {
        finish("Apple registration failed. Check the signed app and connection.")
    }

    func application(_ application:UIApplication,didRegisterForRemoteNotificationsWithDeviceToken deviceToken:Data) {
        let token=deviceToken.map { String(format:"%02x",$0) }.joined()
        if let request=pending {
            timeout?.cancel()
            pending=nil
            Task { await apply(host:request.host,id:request.id,kinds:request.kinds,token:token) }
        } else if !saving, let host=DesktopClient.coreHost, let id=UserDefaults.standard.string(forKey:Self.subscription) {
            saving=true
            Task { await apply(host:host,id:id,kinds:nil,token:token) }
        }
    }

    private func apply(host:String,id:String,kinds:[String]?,token:String?) async {
        do {
            guard DesktopClient.coreHost==host, let key=DesktopClient.savedKey(for:host) else {throw LinkError.auth}
            let info=try await DesktopClient.send(.init(action:"watchStatus"),host:host,key:key,allowFallback:false)
            guard info.isCore,info.access?.id==id,id != "shared" else { throw LinkError.auth }
            let chosen=kinds ?? info.kinds ?? []
            if chosen.isEmpty && kinds==nil { finish(""); return }
            let reply=try await DesktopClient.send(.init(action:"setAlerts",token:token,kinds:chosen),host:host,key:key,allowFallback:false)
            guard reply.isCore,reply.kinds==chosen else { throw LinkError.response }
            if chosen.isEmpty {
                UserDefaults.standard.removeObject(forKey:Self.subscription)
                UIApplication.shared.unregisterForRemoteNotifications()
            } else {
                UserDefaults.standard.set(id,forKey:Self.subscription)
            }
            finish(chosen.isEmpty ? "Alerts off." : "Alerts saved.")
        } catch { finish("Couldn’t confirm alerts. Check Core and try again.") }
    }
}

struct WatchSubscription: View {
    @EnvironmentObject private var notifications:AtlasNotifications
    let snapshot:DesktopState
    let refresh:() async -> Void
    @State private var chosen=Set<String>()
    private let choices=[("internet","Internet"),("pi","Pi health"),("pc","Desktop"),("tv","TV"),("lights","Lights")]
    var body: some View {
        Section("Apple notifications") {
            if snapshot.access?.id=="shared" {
                Text("Give this phone its own key to choose alerts.")
            } else if let id=snapshot.access?.id {
                if snapshot.pushReady==true {
                    ForEach(choices,id:\.0) { key,title in
                        Toggle(title,isOn:Binding(get:{chosen.contains(key)},set:{ value in
                            if value {chosen.insert(key)} else {chosen.remove(key)}
                        }))
                    }
                    Button("Save alerts for this iPhone") { Task {await notifications.enable(chosen.sorted(),id:id)} }
                        .disabled(chosen.isEmpty)
                } else { Text("Apple alerts aren’t set up on Core yet.") }
                if !(snapshot.kinds ?? []).isEmpty {
                    Button("Turn off alerts") { Task {await notifications.disable(id:id)} }
                }
                if !notifications.status.isEmpty { Text(notifications.status) }
                Text("Apple receives a generic alert. Open Atlas for details. Core can’t send alerts during a power outage.").font(.footnote)
            }
        }
        .disabled(notifications.saving)
        .onChange(of:snapshot.kinds,initial:true) { _,new in chosen=Set(new ?? []) }
        .onChange(of:notifications.saving) { _,saving in if !saving { Task {await refresh()} } }
    }
}
