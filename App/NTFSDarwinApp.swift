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
    var usedFraction: Double { total == 0 ? 0 : Double(total - min(total, available)) / Double(total) }
}

@MainActor
private final class VolumeMonitor: ObservableObject {
    @Published private(set) var volumes: [Volume] = []
    @Published private(set) var unmounting: String?
    @Published var error: String?
    private let session = DASessionCreate(kCFAllocatorDefault)

    init() {
        if let session { DASessionSetDispatchQueue(session, .main) }
    }

    func refresh() {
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
        refresh()
        guard volumes.contains(where: { $0.id == volume.id && $0.device == volume.device }) else {
            error = "该卷已卸载。"
            return
        }
        if !NSWorkspace.shared.open(URL(fileURLWithPath: volume.path, isDirectory: true)) {
            error = "Finder 无法打开该卷。"
        }
    }

    func unmount(_ volume: Volume) {
        guard unmounting == nil else { return }
        refresh()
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
    private let nfsMountTool = Bundle.main.url(forResource: "NTFS-Darwin", withExtension: "command")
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
            if monitor.volumes.isEmpty {
                Label("没有已挂载的 NTFS 卷", systemImage: "externaldrive.badge.xmark")
                if nfsMountTool != nil {
                    Text("连接 NTFS 移动硬盘后，选择「挂载或卸载」。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if hasExtensionProfile {
                    Text("启用文件系统扩展后，请安全弹出并重新连接测试盘。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(monitor.volumes) { volume in
                            volumeRow(volume)
                        }
                    }
                }
                .frame(maxHeight: 330)
            }
            if let error = monitor.error {
                Text(error).font(.callout).foregroundStyle(.red)
            }
            if nfsMountTool == nil && !hasExtensionProfile {
                Label("当前构建缺少 FSKit 签名描述文件。安装已签名版后才能启用 NTFS-Darwin 扩展。",
                      systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                if let nfsMountTool {
                    Button("挂载或卸载", systemImage: "externaldrive") {
                        if !NSWorkspace.shared.open(nfsMountTool) {
                            monitor.error = "无法打开终端挂载工具。"
                        }
                    }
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
                if !volume.usesLocalNFS {
                    Button(monitor.unmounting == volume.id ? "正在卸载…" : "卸载卷") {
                        monitor.unmount(volume)
                    }
                    .disabled(monitor.unmounting != nil)
                }
            }
        }
    }
}
