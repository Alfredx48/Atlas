import Foundation
import CryptoKit
import Security

func testApproval() throws {
    try testAutomationWire()
    let invite = try DesktopInvitation()
    let other = try DesktopInvitation()
    precondition(invite.bytes.count == 270 && invite.bytes != other.bytes)
    let expected = SHA256.hash(data:invite.bytes).prefix(5).map { String(format:"%02X",$0) }.joined()
    precondition(invite.number.replacingOccurrences(of:" ",with:"") == expected)
    let attributes: [CFString:Any] = [kSecAttrKeyType:kSecAttrKeyTypeRSA,kSecAttrKeyClass:kSecAttrKeyClassPublic]
    let pub = SecKeyCreateWithData(invite.bytes as CFData, attributes as CFDictionary,nil)!
    let mockKey = Data((0..<16).map { _ in UInt8.random(in:0...255) })
    let tail: [UInt8] = [100,64,1,2]
    let payload = mockKey + Data(tail)
    let box = SecKeyCreateEncryptedData(pub,.rsaEncryptionOAEPSHA256,payload as CFData,nil)! as Data
    let (decoded,address) = try invite.unpack(box)
    precondition(decoded == mockKey && address == tail.map { String($0) }.joined(separator:"."))
    precondition((try? other.unpack(box)) == nil)
    print("Nearby approval round trip passed")
}

func testAutomationWire() throws {
    let request=DesktopRequest(action:"automations",automation:.init(op:"save",item:CoreRoutine()))
    let data=try JSONEncoder().encode(request)
    let json=try JSONSerialization.jsonObject(with:data) as! [String:Any]
    let schedule=json["automation"] as! [String:Any]
    let item=schedule["item"] as! [String:Any]
    precondition(item["next"]==nil && item["dryRun"] as? Bool == true)
    for code in ["forbidden","unavailable"] {
        let reply = #"{"ok":false,"error":"\#(code)","message":"Unavailable","settings":null,"items":[],"history":[],"options":{"scenes":[],"shows":[],"devices":[],"tv":[]},"status":{"running":false,"clock":"waiting","watch":"stale","storage":"ok"}}"#
        let value=try JSONDecoder().decode(ScheduleReply.self,from:Data(reply.utf8))
        precondition(value.error==code && !value.status.warnings.isEmpty)
    }
}
