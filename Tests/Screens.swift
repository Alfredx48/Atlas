import XCTest
import UIKit

final class Screens: XCTestCase {
    @MainActor func testScreens() async throws {
        try await Task.sleep(for:.seconds(2))
        let window = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first?.keyWindow)
        let names = ["Home","Devices","Intelligence","Workspace","More","PC","TV","Scenes","Assistant","HomeAX","DevicesAX","IntelligenceAX","WorkspaceAX","MoreAX"]
        for (index,name) in names.enumerated() {
            NotificationCenter.default.post(name:.init("Review"),object:index)
            try await Task.sleep(for:.seconds(1))
            let image = UIGraphicsImageRenderer(bounds:window.bounds).image { _ in
                window.drawHierarchy(in:window.bounds,afterScreenUpdates:true)
            }
            let shot = XCTAttachment(image:image,quality:.original)
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
            if (5...8).contains(index) {
                NotificationCenter.default.post(name:.init("Review"),object:0)
                try await Task.sleep(for:.milliseconds(750))
            }
        }
    }
}
