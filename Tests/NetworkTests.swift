import Foundation

func testNetworkLights() throws {
    for host in ["100.64.0.1", "100.100.42.0", "100.127.255.255"] {
        precondition(NetworkLight.tailscaleAddress(host) && !NetworkLight.privateAddress(host))
    }
    for host in ["100.63.255.255", "100.128.0.1", "100.064.1.1", "100.64.1.1:80", "192.168.0.1", "100.64..1.2"] {
        precondition(!NetworkLight.tailscaleAddress(host))
    }
    let wiz = NetworkLight(kind: .wiz, host: "192.168.1.23", entity: "")
    let home = NetworkLight(kind: .home, host: "https://ha.example", entity: "light.desk")
    var reply = try JSONDecoder().decode(DesktopState.self, from: Data(#"{"message":"","lamps":[],"scenes":[],"recipes":[]}"#.utf8))
    precondition(reply.networkName(fallbackHost: wiz.host) == "Home network")
    reply.contactedHost = [100,64,1,2].map(String.init).joined(separator: ".")
    precondition(reply.networkName(fallbackHost: wiz.host) == "Tailscale")
    reply.usedHomeWiFi = true
    precondition(reply.networkName(fallbackHost: wiz.host) == "Home Wi-Fi")
    precondition(home.valid && wiz.valid)
    precondition(!NetworkLight(kind: .home, host: "http://ha.example", entity: "light.desk").valid)
    precondition(!NetworkLight(kind: .lifx, host: "255.255.255.255", entity: "").valid)
    let red = LightLook(hue: 0, saturation: 1, brightness: 50)
    let state = try NetworkPackets.decode(Data(#"{"method":"getPilot","result":{"state":true,"dimming":50,"r":255,"g":0,"b":0}}"#.utf8), kind: .wiz)
    precondition(state.matches(true, red, .both) && !state.matches(false, nil, .both))
    let packets = try NetworkPackets.packets(wiz, power: true, level: 50, tone: red)
    let request = try JSONSerialization.jsonObject(with: packets[0]) as! NetworkPackets.Object
    let params = request["params"] as! NetworkPackets.Object
    precondition(params["r"] as? Int == 255 && params["temp"] == nil)
    let govee = try NetworkPackets.decode(Data(#"{"msg":{"cmd":"devStatus","data":{"onOff":1,"brightness":60,"colorTemInKelvin":2700}}}"#.utf8), kind: .govee)
    precondition(govee.matches(true, LightLook(kelvin: 2700, brightness: 60, white: true), .both))
    let ha = try NetworkPackets.decode(Data(#"{"state":"on","attributes":{"brightness":128,"supported_color_modes":["color_temp"]}}"#.utf8), kind: .home)
    precondition(ha.controls?.color == false && ha.controls?.temperature == true && ha.matches(true,red,.level))
    precondition((try? NetworkPackets.decode(Data(#"{"state":"unavailable","attributes":{}}"#.utf8), kind: .home)) == nil)
    let source: [UInt8] = [3,4,5,6]
    var fixture = NetworkPackets.lifx(107, source: source, target: [1,2,3,4,5,6,0,0], payload: Array(repeating: 0, count: 52))
    fixture[46] = 255; fixture[47] = 255; fixture[41] = 128
    let lifx = try NetworkPackets.lifxState(fixture, source: source)
    precondition(lifx.matches(true,red,.level) && lifx.target.first == 1)
    precondition((try? NetworkPackets.lifxState(fixture, source: [0,0,0,0])) == nil)
    print("Network lighting fixtures passed")
}
