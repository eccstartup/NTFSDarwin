// SPDX-License-Identifier: GPL-2.0-or-later

import Darwin
import Foundation
import Security

struct ExternalNTFSVolume: Identifiable, Sendable {
    let id: String
    let name: String
    let fingerprint: String

    var mountPath: String { "/Volumes/NTFS-Darwin-\(id)" }
}

enum NFSControl {
    enum Failure: LocalizedError {
        case diskList
        case authorization(OSStatus)
        case cancelled
        case helper(String)

        var errorDescription: String? {
            switch self {
            case .diskList: "无法读取外接磁盘列表。请重新连接磁盘后重试。"
            case .authorization(let code): "无法请求管理员授权（\(code)）。"
            case .cancelled: "已取消管理员授权。"
            case .helper(let message): message
            }
        }
    }

    static func externalVolumes() throws -> [ExternalNTFSVolume] {
        let list = try diskutil(["list", "-plist", "external", "physical"])
        guard let disks = list["AllDisks"] as? [String] else { throw Failure.diskList }
        return disks.compactMap { id in
            guard id.wholeMatch(of: /disk[0-9]+s[0-9]+/) != nil,
                  let disk = try? diskutil(["info", "-plist", id]),
                  let type = disk["FilesystemType"] as? String, type.lowercased().contains("ntfs"),
                  let fingerprint = ["DiskUUID", "VolumeUUID", "DeviceTreePath"]
                    .compactMap({ disk[$0] as? String }).first(where: { !$0.isEmpty })
            else { return nil }
            let name = disk["VolumeName"] as? String ?? id
            return ExternalNTFSVolume(id: id, name: name, fingerprint: fingerprint)
        }
    }

    private static func diskutil(_ arguments: [String]) throws -> [String: Any] {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let plist = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { throw Failure.diskList }
        return plist
    }

    // This one-shot Authorization Services call shows the macOS administrator
    // prompt. It does not install a privileged service or read credentials.
    // Only the fixed helper bundled with the app is passed to Security.framework.
    static func run(helper: URL, arguments: [String]) throws {
        var authorization: AuthorizationRef?
        let create = AuthorizationCreate(nil, nil, [], &authorization)
        guard create == errAuthorizationSuccess, let authorization else {
            throw Failure.authorization(create)
        }
        defer { AuthorizationFree(authorization, [.destroyRights]) }

        let status = "system.privilege.admin".withCString { right in
            var item = AuthorizationItem(name: right, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { items in
                var rights = AuthorizationRights(count: 1, items: items)
                return AuthorizationCopyRights(authorization, &rights, nil,
                                               [.interactionAllowed, .extendRights, .preAuthorize], nil)
            }
        }
        if status == errAuthorizationCanceled { throw Failure.cancelled }
        guard status == errAuthorizationSuccess else { throw Failure.authorization(status) }

        var argv = arguments.map { strdup($0) }
        defer { for value in argv { free(value) } }
        guard argv.allSatisfy({ $0 != nil }) else { throw Failure.helper("无法准备挂载参数。") }
        argv.append(nil)
        var stream: UnsafeMutablePointer<FILE>?
        let execute = helper.path.withCString { path in
            argv.withUnsafeMutableBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return errAuthorizationInternal }
                return ntfsdarwin_execute_authorized(authorization, path, base, &stream)
            }
        }
        if execute == errAuthorizationCanceled { throw Failure.cancelled }
        guard execute == errAuthorizationSuccess, let stream else {
            throw Failure.authorization(execute)
        }
        defer { fclose(stream) }

        let output = FileHandle(fileDescriptor: fileno(stream), closeOnDealloc: false)
            .readDataToEndOfFile()
        let lines = String(decoding: output, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.last == "NTFSDARWIN_OK" else {
            throw Failure.helper(lines.suffix(4).joined(separator: "\n").isEmpty
                                 ? "挂载工具未返回结果。" : lines.suffix(4).joined(separator: "\n"))
        }
    }
}
