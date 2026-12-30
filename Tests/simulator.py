# CI-only fixtures. Keep device access out of simulator screenshot tests.
from pathlib import Path
p=Path("project.yml")
p.write_text(p.read_text().replace("schemes:", """  Screens:
    type: bundle.unit-test
    platform: iOS
    sources: [Tests/Screens.swift]
    dependencies:
      - target: LightSwitch
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: org.example.AtlasScreens
        CODE_SIGN_ENTITLEMENTS: ""
        TEST_HOST: "$(BUILT_PRODUCTS_DIR)/LightSwitch.app/LightSwitch"
        BUNDLE_LOADER: "$(TEST_HOST)"
schemes:""").replace("    archive:", "    test:\n      targets: [Screens]\n    archive:"))
p=Path("App/LightSwitchApp.swift")
p.write_text(p.read_text().replace("UnifiedHome(phone: hue)",'Home(hue: hue, connection: "Phone · Bluetooth", dashboardVisible: .constant(true), usePC: nil, configure: {})'))
p=Path("App/HueController.swift")
p.write_text(p.read_text().replace("var bulbs = Bulb.loadAll()", 'var bulbs = ["Reading", "Desk", "Window"].map { Bulb(id: UUID(), name: $0, isOn: $0 != "Desk", confirmed: Date(), look: LightLook()) }'))
p=Path('App/LightSwitchApp.swift')
p.write_text(p.read_text().replace('await refresh()', 'return'))
p.write_text(p.read_text().replace('.sensoryFeedback(.selection, trigger: tab)', '''.sensoryFeedback(.selection, trigger: tab)
        .onReceive(NotificationCenter.default.publisher(for: .init("Review"))) { note in
            let page = note.object as! Int
            stationOpen = page == 5
            showTV = page == 6
            galleryOpen = page == 7
            lightingOpen = page == 8
            if page < 5 { tab = page }
        }'''))
# A simulator without the signed App Group has no shared container.
p=Path("Shared/Diagnostics.swift")
print("Simulator fixtures active")
import re
p.write_text(re.sub(r'FileManager.default.containerURL\(.*\)', 'FileManager.default.temporaryDirectory', p.read_text()))
p=Path('App/LightSwitchApp.swift')
p.write_text(p.read_text().replace('@State private var stationOpen', '''@State private var largeText = false
    @State private var stationOpen''').replace('.fontDesign(.rounded).tint(Color.amber)', '''.dynamicTypeSize(largeText ? .accessibility5 : .large)
        .fontDesign(.rounded).tint(Color.amber)''').replace('if page < 5 { tab = page }','''largeText = page >= 9
            if largeText { tab = page - 9 } else if page < 5 { tab = page }'''))
# Exercise unpaired, paired and writing states without any device or model calls.
p.write_text(p.read_text().replace('largeText = page >= 9','largeText = (9...13).contains(page)').replace('stationOpen = page == 5','stationOpen = page == 5 || page == 14').replace('if page < 5 { tab = page }','''if page < 5 { tab = page }
            if (15...18).contains(page) { tab = 2 }
            if (19...23).contains(page) { tab = 3 }
            syncOpen = page == 24'''))
p=Path("App/Station.swift")
s=p.read_text().replace('    let connect:', '''    private var fixture: Bool { UserDefaults.standard.integer(forKey:"fixture") == 14 }
    let connect:''').replace('{ DesktopClient.desktopHost.map','{ fixture || (DesktopClient.desktopHost.map').replace('{ DesktopClient.coreHost.map','{ fixture || (DesktopClient.coreHost.map').replace('!= nil } ?? false }','!= nil } ?? false) }')
p.write_text(s.replace('guard phase == .active, paired else { return }','if fixture { snapshot = Snapshot(uptime:123,scripts:["Check project"]); return }; return'))
p=Path("App/Intelligence.swift")
s=p.read_text().replace('            .onAppear { chat.refresh() }', '''            .onReceive(NotificationCenter.default.publisher(for:.init("Fixture"))) { event in
                let page = event.object as! Int
                chat.stop()
                chat.open(.phone,thread:UUID())
                chat.error = ""
                chat.draft = ""
                chat.history.turns = []
                if page == 15 { chat.history.turns = [ChatTurn(thread:chat.thread,question:"How can I organize my notes?", answer:"**Start with a short title.**\\n- Keep decisions together.\\n- Add next steps.",model:.phone)] }
                if page == 16 { chat.showPendingFixture() }
                if page == 17 { chat.history.turns = [ChatTurn(thread:chat.thread,question:"Summarize my ideas",answer:"",status:.failed,failure:"Connection interrupted.",model:.phone)] }
                if page == 18 { chat.brain = .desktop }
            }
            .onAppear { chat.refresh() }''')
p.write_text(s + """
extension Conversation {
    func showPendingFixture() {
        let turn = ChatTurn(thread:thread,question:"Summarize my ideas",answer:"",status:.pending,model:.phone)
        history.turns = [turn]
        runs[thread] = Run(id:UUID(),turn:turn.id,task:Task { try? await Task.sleep(for:.seconds(30)) })
    }
}
""")
p=Path("App/Workspace.swift")
s=p.read_text().replace('            .onAppear(perform:reload)','''            .onAppear(perform:reload)
            .onReceive(NotificationCenter.default.publisher(for:.init("Fixture"))) { event in
                let page = event.object as! Int
                let sample = Memo(text:"Weekend project\\nOrganize the desk and label the cables.")
                if page == 19 { notes = [sample,Memo(text:"Reading list")] }
                if (20...23).contains(page) { editing = sample }
                if page == 0 { editing = nil }
            }''').replace('if recording != nil {\n                        Label','if UserDefaults.standard.integer(forKey:"fixture") == 21 {\n                        Label').replace('audio = note.hasAudio }','''let page = UserDefaults.standard.integer(forKey:"fixture")
                audio = page == 22
                if page == 23 { tools = true; result = "Organize the desk and label each cable." }
            }''')
p.write_text(s)

p=Path("App/LightSwitchApp.swift")
s=p.read_text().replace('@StateObject private var conversation', '''@State private var accessibilityCapture = false
    @StateObject private var conversation''').replace('.environmentObject(conversation)', '''.environmentObject(conversation)
            .dynamicTypeSize(accessibilityCapture ? .accessibility5 : .large)
            .onReceive(NotificationCenter.default.publisher(for:.init("Review"))) { event in
                accessibilityCapture = (9...13).contains(event.object as! Int)
            }''')
p.write_text(s)
# Exercise the shipping data model in an isolated simulator directory.
p=Path("Tests/Screens.swift")
model=Path("App/Memo.swift").read_text().split("struct Memo:",1)[1].split("struct ArchivedMemo",1)[0]
model=model.replace("URL.applicationSupportDirectory","FileManager.default.temporaryDirectory.appending(path: testFolder)")
checks=Path("Tests/NotebookChecks.txt").read_text()
p.write_text(p.read_text()+"""
private let testFolder = UUID().uuidString
private struct Memo:"""+model+"""
extension Screens {
    func testOfflineNotes() throws {
        defer { try? FileManager.default.removeItem(at:Memo.folder) }
"""+checks+"""
    }
}
""")
