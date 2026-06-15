import Foundation

struct WiFiNetwork: Identifiable {
    let id: String
    let ssid: String
    let bssid: String
    let channel: Int
    let rssi: Int
    let band: WiFiBand
    let channelWidth: WiFiChannelWidth
    let isSecure: Bool

    init(
        id: String? = nil,
        ssid: String,
        bssid: String,
        channel: Int,
        rssi: Int,
        band: WiFiBand,
        channelWidth: WiFiChannelWidth,
        isSecure: Bool
    ) {
        self.ssid = ssid
        self.bssid = bssid
        self.channel = channel
        self.rssi = rssi
        self.band = band
        self.channelWidth = channelWidth
        self.isSecure = isSecure
        self.id = id ?? "\(bssid)-\(channel)-\(ssid)-\(isSecure)"
    }

    var signalQuality: Int {
        switch rssi {
        case -50...0: return 4
        case -60 ..< -50: return 3
        case -70 ..< -60: return 2
        default: return 1
        }
    }

    var congestionWeight: Double {
        1.0 + signalWeight * 2.0
    }

    private var signalWeight: Double {
        min(1.0, max(0.05, (Double(rssi) + 90.0) / 50.0))
    }
}

enum WiFiChannelWidth: Int {
    case unknown = 0
    case mhz20 = 20
    case mhz40 = 40
    case mhz80 = 80
    case mhz160 = 160

    var displayName: String {
        switch self {
        case .unknown: return "未知"
        default: return "\(rawValue) MHz"
        }
    }
}

enum WiFiBand: String, CaseIterable {
    case band2_4GHz = "2.4 GHz"
    case band5GHz = "5 GHz"
    case band6GHz = "6 GHz"
    case unknown = "未知"

    var channels: ClosedRange<Int> {
        switch self {
        case .band2_4GHz: return 1...14
        case .band5GHz: return 36...165
        case .band6GHz: return 1...233
        case .unknown: return 0...0
        }
    }
}

struct ChannelInfo: Identifiable {
    let channel: Int
    let band: WiFiBand
    let networks: [WiFiNetwork]

    var id: String { "\(band.rawValue)-\(channel)" }

    var apCount: Int { networks.count }

    var averageRSSI: Double {
        guard !networks.isEmpty else { return 0 }
        return Double(networks.reduce(0) { $0 + $1.rssi }) / Double(networks.count)
    }

    var congestionScore: Double {
        guard !networks.isEmpty else { return 0 }
        return networks.reduce(0.0) { $0 + $1.congestionWeight }
    }
}

struct ChannelRecommendation: Identifiable {
    let band: WiFiBand
    let channel: Int
    let reason: String
    let congestionScore: Double

    var id: String { "\(band.rawValue)-\(channel)" }
}
