import Foundation
import CoreWLAN
import CoreLocation
import Dispatch

@MainActor
final class WiFiScanner: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published var networks: [WiFiNetwork] = []
    @Published var isScanning = false
    @Published var errorMessage: String?
    @Published var currentInterface: String?
    @Published var locationAuthorized = false

    private var iface: CWInterface?
    private let locationManager = CLLocationManager()
    private var pendingScan = false
    private var scanHistory: [String: (network: WiFiNetwork, lastSeen: Date)] = [:]
    private let historyTimeout: TimeInterval = 30

    private enum ScanError: LocalizedError {
        case interfaceUnavailable

        var errorDescription: String? {
            switch self {
            case .interfaceUnavailable: return "未找到 WiFi 接口"
            }
        }
    }

    override init() {
        super.init()
        iface = CWWiFiClient.shared().interface()
        currentInterface = iface?.interfaceName
        locationManager.delegate = self
    }

    func requestLocationAndScan() {
        handleAuthorizationStatus(locationManager.authorizationStatus)
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            handleAuthorizationStatus(manager.authorizationStatus)
        }
    }

    private func handleAuthorizationStatus(_ status: CLAuthorizationStatus) {
        switch status {
        case .authorizedAlways, .authorized:
            locationAuthorized = true
            guard !isScanning else { return }
            Task { await scan() }
        case .notDetermined:
            pendingScan = true
            locationManager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            pendingScan = false
            locationAuthorized = false
            errorMessage = "位置权限被拒绝，请在「系统设置 → 隐私与安全性 → 定位服务」中为本 App 开启权限。"
        @unknown default:
            break
        }
    }

    func scan() async {
        guard !isScanning else { return }
        guard locationAuthorized else {
            requestLocationAndScan()
            return
        }
        guard refreshInterface() != nil else {
            errorMessage = "未找到 WiFi 接口"
            return
        }
        let interfaceName = currentInterface
        isScanning = true
        errorMessage = nil
        defer { isScanning = false }

        do {
            let newNetworks = try await Self.scanNetworks(interfaceName: interfaceName)
            networks = mergeNetworks(newNetworks)
        } catch {
            errorMessage = "扫描失败：\(error.localizedDescription)"
        }
    }

    private func mergeNetworks(_ newNetworks: [WiFiNetwork]) -> [WiFiNetwork] {
        let now = Date()

        for network in newNetworks {
            scanHistory[network.bssid] = (network, now)
        }

        scanHistory = scanHistory.filter { now.timeIntervalSince($0.value.lastSeen) < historyTimeout }

        return scanHistory.values
            .map(\.network)
            .sorted { $0.rssi > $1.rssi }
    }

    func channelAnalysis(for band: WiFiBand) -> [ChannelInfo] {
        let filtered = networks.filter { $0.band == band }
        let grouped = Dictionary(grouping: filtered, by: \.channel)
        return grouped.map { ChannelInfo(channel: $0.key, band: band, networks: $0.value) }
            .sorted { $0.channel < $1.channel }
    }

    func recommendChannel(for band: WiFiBand) -> ChannelRecommendation? {
        let allChannels = Self.preferredChannels(for: band)
        guard !allChannels.isEmpty else { return nil }
        let bandNetworks = networks.filter { $0.band == band && $0.channel > 0 }

        var candidates = allChannels.map { ch -> (channel: Int, score: Double) in
            (ch, Self.congestionScore(for: ch, band: band, networks: bandNetworks))
        }

        candidates.sort {
            if $0.score == $1.score { return $0.channel < $1.channel }
            return $0.score < $1.score
        }
        guard let best = candidates.first else { return nil }

        let reason: String
        let sameChannelNetworks = bandNetworks.filter { $0.channel == best.channel }
        if bandNetworks.isEmpty {
            reason = "该频段未检测到 AP"
        } else if sameChannelNetworks.isEmpty {
            reason = "同信道未检测到 AP，邻近/宽信道影响评分 \(Self.scoreText(best.score))"
        } else {
            let averageRSSI = sameChannelNetworks.reduce(0) { $0 + $1.rssi } / sameChannelNetworks.count
            reason = "\(sameChannelNetworks.count) 个同信道 AP，平均 RSSI \(averageRSSI) dBm，影响评分 \(Self.scoreText(best.score))"
        }

        return ChannelRecommendation(
            band: band,
            channel: best.channel,
            reason: reason,
            congestionScore: best.score
        )
    }

    private func refreshInterface() -> CWInterface? {
        iface = CWWiFiClient.shared().interface()
        currentInterface = iface?.interfaceName
        return iface
    }

    private nonisolated static func scanNetworks(interfaceName: String?) async throws -> [WiFiNetwork] {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[WiFiNetwork], Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let client = CWWiFiClient.shared()
                    guard let iface = client.interface(withName: interfaceName) ?? client.interface() else {
                        throw ScanError.interfaceUnavailable
                    }
                    let results = try iface.scanForNetworks(withName: nil, includeHidden: true)
                    let networks = results.map(Self.makeNetwork(from:))
                        .sorted { $0.rssi > $1.rssi }
                    continuation.resume(returning: networks)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private nonisolated static func makeNetwork(from network: CWNetwork) -> WiFiNetwork {
        let channel = network.wlanChannel
        let ssid: String
        if let networkSSID = network.ssid, !networkSSID.isEmpty {
            ssid = networkSSID
        } else {
            ssid = "隐藏网络"
        }
        let bssid = network.bssid ?? "未知 BSSID"
        return WiFiNetwork(
            id: network.bssid ?? UUID().uuidString,
            ssid: ssid,
            bssid: bssid,
            channel: channel?.channelNumber ?? 0,
            rssi: network.rssiValue,
            band: band(for: channel),
            channelWidth: channelWidth(for: channel?.channelWidth ?? .widthUnknown),
            isSecure: isSecure(network)
        )
    }

    private nonisolated static func band(for channel: CWChannel?) -> WiFiBand {
        guard let channel else { return .unknown }
        switch channel.channelBand {
        case .band2GHz: return .band2_4GHz
        case .band5GHz: return .band5GHz
        case .band6GHz: return .band6GHz
        default: return .unknown
        }
    }

    private nonisolated static func channelWidth(for width: CWChannelWidth) -> WiFiChannelWidth {
        switch width {
        case .width20MHz: return .mhz20
        case .width40MHz: return .mhz40
        case .width80MHz: return .mhz80
        case .width160MHz: return .mhz160
        default: return .unknown
        }
    }

    private nonisolated static func isSecure(_ network: CWNetwork) -> Bool {
        let secureTypes: [CWSecurity] = [
            .WEP, .wpaPersonal, .wpaPersonalMixed, .wpa2Personal, .personal,
            .dynamicWEP, .wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .enterprise,
            .wpa3Personal, .wpa3Enterprise, .wpa3Transition, .OWE, .oweTransition
        ]
        return secureTypes.contains { network.supportsSecurity($0) }
    }

    private enum CongestionConstants {
        static let minOverlapWeight: Double = 0.2
        static let channelSpreadOffset: Int = 4
        static let bandwidth2_4GHzMaxDistance: Int = 4
        static let bandwidth2_4GHzDivisor: Double = 5.0
        static let bandwidth40MHzDistance: Int = 4
        static let bandwidth80MHzDistance: Int = 12
        static let bandwidth160MHzDistance: Int = 28
    }

    private static func congestionScore(for channel: Int, band: WiFiBand, networks: [WiFiNetwork]) -> Double {
        networks.reduce(0.0) { score, network in
            score + overlapWeight(candidateChannel: channel, network: network, band: band) * network.congestionWeight
        }
    }

    private static func overlapWeight(candidateChannel: Int, network: WiFiNetwork, band: WiFiBand) -> Double {
        let distance = abs(candidateChannel - network.channel)
        switch band {
        case .band2_4GHz:
            guard distance <= CongestionConstants.bandwidth2_4GHzMaxDistance else { return 0 }
            return 1.0 - Double(distance) / CongestionConstants.bandwidth2_4GHzDivisor
        case .band5GHz, .band6GHz:
            let coveredDistance = occupiedChannelDistance(for: network.channelWidth)
            guard distance <= coveredDistance else { return 0 }
            if coveredDistance == 0 { return distance == 0 ? 1.0 : 0 }
            return max(CongestionConstants.minOverlapWeight, 1.0 - Double(distance) / Double(coveredDistance + CongestionConstants.channelSpreadOffset))
        case .unknown:
            return 0
        }
    }

    private static func occupiedChannelDistance(for width: WiFiChannelWidth) -> Int {
        switch width {
        case .unknown, .mhz20: return 0
        case .mhz40: return CongestionConstants.bandwidth40MHzDistance
        case .mhz80: return CongestionConstants.bandwidth80MHzDistance
        case .mhz160: return CongestionConstants.bandwidth160MHzDistance
        }
    }

    private static func scoreText(_ score: Double) -> String {
        String(format: "%.1f", score)
    }

    private static func preferredChannels(for band: WiFiBand) -> [Int] {
        switch band {
        case .band2_4GHz: return [1, 6, 11]
        case .band5GHz:
            return [36, 40, 44, 48, 149, 153, 157, 161, 165]
        case .band6GHz: return Array(stride(from: 1, through: 233, by: 4))
        case .unknown: return []
        }
    }
}
