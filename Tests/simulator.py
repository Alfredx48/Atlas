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
