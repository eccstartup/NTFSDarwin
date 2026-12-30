// SPDX-License-Identifier: GPL-2.0-or-later

import AppKit
import Darwin
import DiskArbitration
import SwiftUI

private struct Volume: Identifiable {
    let device: String
    let path: String
    let fileSystem: String
    let readOnly: Bool
    let total: UInt64
    let available: UInt64

    var id: String { path }
    var name: String { FileManager.default.displayName(atPath: path) }
    var usesLocalNFS: Bool {
        fileSystem == "nfs" && device.hasPrefix("<") &&
            device.contains("/openmacfuse.") && device.contains("/s>:/NTFS-Darwin-")
    }
    var usesDarwin: Bool { fileSystem == "ntfsdarwin" || usesLocalNFS }
    var nfsPartition: String? {
        guard usesLocalNFS, path.hasPrefix("/Volumes/NTFS-Darwin-") else { return nil }
        let id = String(path.dropFirst("/Volumes/NTFS-Darwin-".count))
        return id.wholeMatch(of: /disk[0-9]+s[0-9]+/) == nil ? nil : id
    }
    var usedFraction: Double { total == 0 ? 0 : Double(total - min(total, available)) / Double(total) }
}

@MainActor
private final class VolumeMonitor: ObservableObject {
    @Published private(set) var volumes: [Volume] = []
    @Published private(set) var unmounting: String?
    @Published private(set) var mounting: String?
    @Published private(set) var externalVolumes: [ExternalNTFSVolume] = []
    @Published private(set) var isScanning = false
    @Published private(set) var scanError: String?
    @Published var error: String?
    let nfsHelper = Bundle.main.url(forResource: "ntfsdarwin-admin", withExtension: nil)
    private let session = DASessionCreate(kCFAllocatorDefault)
    var isBusy: Bool { unmounting != nil || mounting != nil }

    var availableVolumes: [ExternalNTFSVolume] {
        externalVolumes.filter { external in
            !volumes.contains { $0.path == external.mountPath }
        }
    }

    init() {
        if let session { DASessionSetDispatchQueue(session, .main) }
    }

    func refresh() {
        refreshMounted()
        guard nfsHelper != nil, !isScanning else { return }
        isScanning = true
        Task {
            defer { isScanning = false }
            do {
                externalVolumes = try await Task.detached(priority: .utility) {
                    try NFSControl.externalVolumes()
                }.value
                scanError = nil
            } catch {
                scanError = error.localizedDescription
            }
        }
    }

    private func refreshMounted() {
        var entries: UnsafeMutablePointer<statfs>?
        let count = Int(getmntinfo(&entries, MNT_NOWAIT))
        guard let entries, count > 0 else { return }
        volumes = UnsafeBufferPointer(start: entries, count: count).compactMap { entry in
            let fileSystem = Self.string(from: entry.f_fstypename)
            let size = UInt64(entry.f_bsize)
            let volume = Volume(
                device: Self.string(from: entry.f_mntfromname),
                path: Self.string(from: entry.f_mntonname),
                fileSystem: fileSystem,
                readOnly: entry.f_flags & UInt32(MNT_RDONLY) != 0,
                total: entry.f_blocks.multipliedReportingOverflow(by: size).partialValue,
                available: entry.f_bavail.multipliedReportingOverflow(by: size).partialValue
            )
            return fileSystem.lowercased().contains("ntfs") || volume.usesLocalNFS ? volume : nil
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func reveal(_ volume: Volume) {
        refreshMounted()
        guard volumes.contains(where: { $0.id == volume.id && $0.device == volume.device }) else {
            error = "该卷已卸载。"
            return
        }
        if !NSWorkspace.shared.open(URL(fileURLWithPath: volume.path, isDirectory: true)) {
            error = "Finder 无法打开该卷。"
        }
    }

    func unmount(_ volume: Volume) {
        guard !isBusy else { return }
        refreshMounted()
        guard volumes.contains(where: { $0.id == volume.id && $0.device == volume.device }) else {
            error = "该卷已卸载。"
            return
        }
        if let nfsHelper, let partition = volume.nfsPartition {
            unmounting = volume.id
            runNFSAction(helper: nfsHelper, arguments: ["unmount", partition, volume.device])
            return
        }
        guard volumes.contains(where: { $0.id == volume.id && $0.device == volume.device }),
              let session,
              let disk = volume.device.withCString({ DADiskCreateFromBSDName(kCFAllocatorDefault, session, $0) }) else {
            error = "无法找到该卷。"
            return
        }

        error = nil
        unmounting = volume.id
        let context = Unmanaged.passRetained(self).toOpaque()
        DADiskUnmount(disk, DADiskUnmountOptions(kDADiskUnmountOptionDefault), { _, dissenter, context in
            guard let context else { return }
            let monitor = Unmanaged<VolumeMonitor>.fromOpaque(context).takeRetainedValue()
            let reason: String? = dissenter.map {
                if let message = DADissenterGetStatusString($0) { return message as String }
                return "请关闭正在使用此卷的文件后重试。"
            }
            Task { @MainActor in
                monitor.unmounting = nil
                monitor.error = reason.map { "卸载失败。\($0)" }
                monitor.refresh()
            }
        }, context)
    }

    func mount(_ volume: ExternalNTFSVolume) {
        guard !isBusy, let nfsHelper else { return }
        refreshMounted()
        guard !volumes.contains(where: { $0.path == volume.mountPath }) else { return }
        mounting = volume.id
        runNFSAction(helper: nfsHelper, arguments: [
            "mount", volume.id, volume.fingerprint, String(getuid()), String(getgid())
        ])
    }

    private func runNFSAction(helper: URL, arguments: [String]) {
        error = nil
        Task {
            defer {
                mounting = nil
                unmounting = nil
                refresh()
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try NFSControl.run(helper: helper, arguments: arguments)
                }.value
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private static func string<T>(from field: T) -> String {
        withUnsafeBytes(of: field) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

@main
struct NTFSDarwinApp: App {
    @StateObject private var monitor = VolumeMonitor()

    var body: some Scene {
        MenuBarExtra("NTFS-Darwin", systemImage: "externaldrive") {
            VolumePanel(monitor: monitor)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct VolumePanel: View {
    @ObservedObject var monitor: VolumeMonitor
    private let timer = Timer.publish(every: 2, on: .main, in: .common).autoconnect()
    private let hasExtensionProfile = FileManager.default.fileExists(
        atPath: Bundle.main.bundleURL.appendingPathComponent(
            "Contents/Extensions/NTFSExtension.appex/Contents/embedded.provisionprofile"
        ).path
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if let icon = NSApplication.shared.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                }
                Text("NTFS-Darwin").font(.headline)
            }
            if monitor.volumes.isEmpty && monitor.nfsHelper == nil {
                Label("没有已挂载的 NTFS 卷", systemImage: "externaldrive.badge.xmark")
                if hasExtensionProfile {
                    Text("启用文件系统扩展后，请安全弹出并重新连接测试盘。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else if !monitor.volumes.isEmpty || !monitor.availableVolumes.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(monitor.volumes) { volume in
                            volumeRow(volume)
                        }
                        ForEach(monitor.availableVolumes) { volume in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Label(volume.name, systemImage: "externaldrive")
                                        .lineLimit(1)
                                    Text(volume.id).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(monitor.mounting == volume.id ? "正在挂载…" : "读写挂载") {
                                    monitor.mount(volume)
                                }
                                .disabled(monitor.isBusy)
                            }
                        }
                    }
                }
                .frame(maxHeight: 330)
            } else if let scanError = monitor.scanError {
                Label(scanError, systemImage: "exclamationmark.circle")
            } else {
                Label("接入 NTFS 移动硬盘后即可选择读写挂载。", systemImage: "externaldrive.badge.xmark")
                    .foregroundStyle(.secondary)
            }
            if let error = monitor.error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            if monitor.nfsHelper == nil && !hasExtensionProfile {
                Label("当前构建缺少 FSKit 签名描述文件。安装已签名版后才能启用 NTFS-Darwin 扩展。",
                      systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                if monitor.nfsHelper != nil {
                    Button("刷新", systemImage: "arrow.clockwise") { monitor.refresh() }
                        .disabled(monitor.isScanning)
                } else if hasExtensionProfile {
                    Button("扩展设置", systemImage: "gearshape") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
                Spacer()
                Button("退出") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(16)
        .frame(width: 350)
        .onAppear { monitor.refresh() }
        .onReceive(timer) { _ in monitor.refresh() }
    }

    private func volumeRow(_ volume: Volume) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(volume.name, systemImage: "externaldrive")
                .font(.headline)
                .lineLimit(1)
            Text("\(volume.readOnly ? "只读" : "可读写") · \(volume.usesLocalNFS ? "本机 NFS" : volume.usesDarwin ? "NTFS-Darwin" : volume.fileSystem)")
                .font(.caption)
                .foregroundStyle(.secondary)
            if volume.total > 0 {
                ProgressView(value: volume.usedFraction)
                    .accessibilityLabel("已用空间")
            }
            HStack {
                Button("在 Finder 中打开") { monitor.reveal(volume) }
                Spacer()
                if !volume.usesLocalNFS || volume.nfsPartition != nil {
                    Button(monitor.unmounting == volume.id ? "正在卸载…" : "卸载卷") {
                        monitor.unmount(volume)
                    }
                    .disabled(monitor.isBusy)
                }
            }
        }
    }
}
