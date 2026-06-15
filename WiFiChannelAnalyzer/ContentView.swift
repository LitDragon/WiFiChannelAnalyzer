import SwiftUI

struct ContentView: View {
    @StateObject private var scanner = WiFiScanner()
    @State private var selectedBand: WiFiBand = .band2_4GHz

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                bandPicker
                recommendationCard
                channelList
            }
            .navigationTitle("WiFi 信道分析")
        } detail: {
            detailView
        }
        .frame(minWidth: 800, minHeight: 500)
        .task { scanner.requestLocationAndScan() }
        .alert("错误", isPresented: Binding(
            get: { scanner.errorMessage != nil },
            set: { if !$0 { scanner.errorMessage = nil } }
        )) {
            Button("好的") { scanner.errorMessage = nil }
        } message: {
            Text(scanner.errorMessage ?? "")
        }
    }

    // MARK: - Band Picker

    private var bandPicker: some View {
        Picker("频段", selection: $selectedBand) {
            ForEach([WiFiBand.band2_4GHz, .band5GHz, .band6GHz], id: \.self) { band in
                Text(band.rawValue).tag(band)
            }
        }
        .pickerStyle(.segmented)
        .padding()
    }

    // MARK: - Recommendation

    @ViewBuilder
    private var recommendationCard: some View {
        if let rec = scanner.recommendChannel(for: selectedBand) {
            VStack(spacing: 6) {
                Label("推荐信道", systemImage: "checkmark.seal.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(rec.channel)")
                    .font(.system(size: 42, weight: .bold, design: .rounded))
                    .foregroundStyle(.green)
                Text(rec.reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding()
            .frame(maxWidth: .infinity)
            .background(.green.opacity(0.08))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal)
        }
    }

    // MARK: - Channel List

    private var channelList: some View {
        List {
            Section("信道拥塞") {
                let analysis = scanner.channelAnalysis(for: selectedBand)
                if analysis.isEmpty {
                    Text("未发现网络")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(analysis) { info in
                        ChannelRow(info: info, maxAP: maxAPCount)
                    }
                }
            }
        }
        .listStyle(.inset)
    }

    private var maxAPCount: Int {
        scanner.channelAnalysis(for: selectedBand).map(\.apCount).max() ?? 1
    }

    // MARK: - Detail

    @ViewBuilder
    private var detailView: some View {
        if scanner.networks.isEmpty {
            ContentUnavailableView {
                Label("未发现网络", systemImage: "wifi.slash")
            } description: {
                Text(scanner.isScanning ? "正在搜索附近的 WiFi 网络" : "点击「扫描」搜索附近的 WiFi 网络")
            } actions: {
                HStack {
                    if scanner.isScanning {
                        ProgressView()
                            .controlSize(.small)
                    }
                    scanButton
                }
            }
        } else if filteredNetworks.isEmpty {
            VStack(spacing: 0) {
                headerBar
                Divider()
                ContentUnavailableView {
                    Label("当前频段未发现网络", systemImage: "wifi.slash")
                } description: {
                    Text("可以切换频段或重新扫描")
                }
            }
        } else {
            VStack(spacing: 0) {
                headerBar
                Divider()
                networkTable
            }
        }
    }

    private var headerBar: some View {
        HStack {
            Text("已发现 \(scanner.networks.count) 个网络")
                .font(.headline)
            Spacer()
            if scanner.isScanning {
                ProgressView()
                    .controlSize(.small)
            }
            scanButton
        }
        .padding()
    }

    private var scanButton: some View {
        Button {
            scanner.requestLocationAndScan()
        } label: {
            Label("扫描", systemImage: "arrow.clockwise")
        }
        .disabled(scanner.isScanning)
    }

    private var networkTable: some View {
        Table(filteredNetworks) {
            TableColumn("SSID") { net in
                HStack(spacing: 6) {
                    Image(systemName: net.isSecure ? "lock.fill" : "lock.open")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(net.ssid).fontWeight(.medium)
                }
            }
            TableColumn("BSSID", value: \.bssid)
                .width(min: 140, max: 160)
            TableColumn("信道") { net in
                Text("\(net.channel)")
            }
            .width(min: 60, max: 80)
            TableColumn("带宽") { net in
                Text(net.channelWidth.displayName)
            }
            .width(min: 80, max: 100)
            TableColumn("信号") { net in
                SignalBar(rssi: net.rssi)
            }
            .width(min: 80, max: 100)
            TableColumn("RSSI") { net in
                Text("\(net.rssi) dBm")
                    .monospacedDigit()
            }
            .width(min: 80, max: 100)
        }
    }

    private var filteredNetworks: [WiFiNetwork] {
        scanner.networks.filter { $0.band == selectedBand }
    }
}

// MARK: - Subviews

struct ChannelRow: View {
    let info: ChannelInfo
    let maxAP: Int

    var body: some View {
        HStack {
            Text("信道 \(info.channel)")
                .monospacedDigit()
                .frame(width: 60, alignment: .leading)
            CongestionBar(count: info.apCount, max: maxAP)
            Text("\(info.apCount) 个 AP")
                .foregroundStyle(.secondary)
                .frame(width: 70, alignment: .trailing)
        }
        .padding(.vertical, 2)
    }
}

struct CongestionBar: View {
    let count: Int
    let max: Int

    private var ratio: CGFloat {
        guard max > 0 else { return 0 }
        return CGFloat(count) / CGFloat(max)
    }

    private var color: Color {
        switch ratio {
        case 0..<0.33: return .green
        case 0.33..<0.66: return .orange
        default: return .red
        }
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(.quaternary)
                RoundedRectangle(cornerRadius: 3)
                    .fill(color.gradient)
                    .frame(width: geo.size.width * ratio)
            }
        }
        .frame(height: 8)
    }
}

struct SignalBar: View {
    let rssi: Int

    private var strength: Int {
        switch rssi {
        case -50...0: return 4
        case -60 ..< -50: return 3
        case -70 ..< -60: return 2
        default: return 1
        }
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...4, id: \.self) { level in
                RoundedRectangle(cornerRadius: 1)
                    .fill(level <= strength ? Color.green : Color.secondary.opacity(0.2))
                    .frame(width: 4, height: CGFloat(4 + level * 3))
            }
        }
    }
}

#Preview {
    ContentView()
}
