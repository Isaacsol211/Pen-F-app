import Foundation

/// Which camera family the app is talking to. Each speaks its own Wi-Fi protocol; the driver for
/// each lives in its own file (OlympusDriver, Panasonic, Nikon, Canon, Sony).
enum CameraBrand: String, CaseIterable, Identifiable {
    case olympus
    case panasonic
    case nikon
    case canon
    case sony

    var id: String { rawValue }

    var title: String {
        switch self {
        case .olympus: "Olympus / OM"
        case .panasonic: "Panasonic LUMIX"
        case .nikon: "Nikon"
        case .canon: "Canon"
        case .sony: "Sony"
        }
    }

    var shortTitle: String {
        switch self {
        case .olympus: "Olympus"
        case .panasonic: "LUMIX"
        case .nikon: "Nikon"
        case .canon: "Canon"
        case .sony: "Sony"
        }
    }

    /// The camera's own address on its Wi-Fi network (with the port when it isn't 80).
    var defaultHost: String {
        switch self {
        case .olympus: "192.168.0.10"
        case .panasonic: "192.168.54.1"
        case .nikon: "192.168.1.1"
        case .canon: "192.168.1.2:8080"
        case .sony: "192.168.122.1:8080"
        }
    }

    /// Addresses to try when auto-detecting: the default, then others seen in the wild.
    var likelyHosts: [String] {
        switch self {
        case .canon: ["192.168.1.2:8080", "192.168.1.1:8080"]   // shown on the camera as the "CCAPI top URL"
        case .sony: ["192.168.122.1:8080", "192.168.122.1:10000"]
        case .panasonic: ["192.168.54.1", "192.168.0.1"]          // the GH3's access point is 192.168.0.1
        default: [defaultHost]
        }
    }

    /// The likely addresses on the phone's own /24 (a camera's access point puts both on one), or all
    /// of them when none is.
    func likelyHosts(forWiFi wifi: String?) -> [String] {
        let near = wifi.map { wifi in likelyHosts.filter { NetworkInfo.otherNetwork(wifi, host: $0) == nil } } ?? []
        return near.isEmpty ? likelyHosts : near
    }

    /// Where the camera should be on the network the phone is on: 192.168.0.1 for a LUMIX when the
    /// phone is on 192.168.0.x (a GH3), else `defaultHost`.
    func host(forWiFi wifi: String?) -> String {
        likelyHosts(forWiFi: wifi).first ?? defaultHost
    }

    /// The usual address, for the Connect screen.
    var usualAddress: String {
        switch self {
        case .panasonic: "192.168.54.1 (a GH3: 192.168.0.1)"
        default: defaultHost
        }
    }

    /// What the camera's Wi-Fi network is called, for instructions and errors.
    var ssidHint: String {
        switch self {
        case .olympus: "the camera's network (E-M10-P-…, PEN-F-P-…, OM-1-P-…)"
        case .panasonic: "the camera's network (GH5-…, G9-…, the camera's name)"
        case .nikon: "the camera's network (Nikon_WU2_…, Z_50_…, the camera's name)"
        case .canon: "the camera's network (EOSR6-…, the camera's name)"
        case .sony: "the camera's network (DIRECT-xxxx:ILCE-…)"
        }
    }

    /// Live-view sizes to offer before connecting (the camera's own list replaces these).
    var defaultLiveViewSizes: [String] {
        switch self {
        case .olympus: ["0320x0240", "0640x0480", "0800x0600", "1024x0768", "1280x0960"]
        case .panasonic: ["0320x0240", "0640x0480"]   // LUMIX: qvga or vga
        case .nikon, .canon, .sony: []                 // one size, chosen by the camera
        }
    }

    /// What to expect before connecting; the driver's own list replaces it once connected.
    var defaultCapabilities: CameraCapabilities {
        switch self {
        case .olympus:
            CameraCapabilities(liveViewSizes: defaultLiveViewSizes, movie: true, lastShotReview: true, clockSync: true,
                               highResShot: true, powerOff: true)
        case .panasonic:
            CameraCapabilities(liveViewSizes: defaultLiveViewSizes, movie: true, videoSwitch: true, powerOff: true)
        case .nikon: CameraCapabilities()
        case .canon, .sony: CameraCapabilities(movie: true, videoSwitch: true)
        }
    }

    /// Which bodies this covers, under the brand's name when adding a camera.
    var coverage: String {
        switch self {
        case .olympus: "OM-D, PEN, Tough and OM System bodies with Wi-Fi"
        case .panasonic: "G, GH, GX, GF, S and compact bodies with Wi-Fi"
        case .nikon: "Z bodies and DSLRs with Wi-Fi"
        case .canon: "EOS bodies with Canon's CCAPI unlocked"
        case .sony: "Alpha and RX bodies with Smart Remote, up to about 2019"
        }
    }

    /// Only tried against test cameras so far, not real bodies: marked Beta wherever a brand is picked
    /// and on the unlock screen.
    var isBeta: Bool { [.nikon, .canon, .sony].contains(self) }

    /// How far the app gets with this brand, shown on the Connect screen.
    var supportNote: String? {
        switch self {
        case .olympus, .panasonic: nil
        case .nikon: "Newer in Shutterlink. What you can change depends on the body; if something doesn't work with yours, please tell us."
        case .canon: "Needs Canon's CCAPI unlocked on the camera first. Newer in Shutterlink; if something doesn't work with your body, please tell us."
        case .sony: "Bodies with Smart Remote Control, up to about 2019. Newer in Shutterlink; if something doesn't work with yours, please tell us."
        }
    }
}
