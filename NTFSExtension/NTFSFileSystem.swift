// FSKit probes candidate devices without writing. Loading creates the volume
// object, and activation performs the mount after checking volume health again.
// Disk Arbitration can request a read-only check through this module.

import Foundation
import FSKit
import os

private let fsLog = Logger(subsystem: "io.github.eccstartup.NTFSDarwin.NTFSExtension", category: "FileSystem")

// MARK: - Activation / maintenance coordination

/// Serialises the three things that may touch a loaded device: an active
/// mount, a check and a format. A check against an *active* volume does not
/// take the gate (it only inspects the live mount).
final class NTFSResourceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    private var maintenance = false

    /// Claims the device for a mount. False if mounted or under maintenance.
    func beginActivation() -> Bool {
        lock.withLock {
            guard !active, !maintenance else { return false }
            active = true
            return true
        }
    }

    func endActivation() {
        lock.withLock { active = false }
    }

    /// Claims the device for check/format. False if mounted or busy.
    func beginMaintenance() -> Bool {
        lock.withLock {
            guard !active, !maintenance else { return false }
            maintenance = true
            return true
        }
    }

    func endMaintenance() {
        lock.withLock { maintenance = false }
    }
}

// MARK: - Progress reporting

/// Sendable handle to the Progress returned to FSKit. `Progress` is
/// internally synchronised; this wrapper just lets it cross into the worker
/// closure without relying on the SDK's Sendable annotation for it.
final class NTFSProgressReporter: @unchecked Sendable {
    let progress: Progress

    init() {
        progress = Progress(totalUnitCount: 100)
    }

    /// Sets the completed percentage (monotonic, clamped to 0...100).
    func update(_ percent: Double) {
        guard percent.isFinite else { return }
        let value = Int64(min(max(percent, 0), 100).rounded(.down))
        if value > progress.completedUnitCount {
            progress.completedUnitCount = value
        }
    }

    var isCancelled: Bool { progress.isCancelled }

    func finish() {
        progress.completedUnitCount = progress.totalUnitCount
    }
}

// MARK: - Option parsing

/// Options for startCheck (fsck semantics).
struct NTFSCheckOptions: Sendable {
    var quick = false
}

/// Parsers for FSTaskOptions.taskOptions (an argv-style [String]).
enum NTFSTaskOptionParser {
    /// One parsed short option.
    struct Flag {
        let letter: Character
        let value: String?
    }

    /// getopt(3)-style parse of `args` against `spec` ("ab:c" = -a, -b VALUE, -c).
    /// Supports clustered flags (-Qf), attached values (-Lname) and "--".
    /// - Parameter strict: throw EINVAL on unknown letters (format) or
    ///   accept them as value-less flags (mount, check — the system may pass
    ///   generic options we don't care about).
    static func getopt(_ args: [String], spec: String, strict: Bool) throws -> (flags: [Flag], operands: [String]) {
        var takesValue: [Character: Bool] = [:]
        let specChars = Array(spec)
        var index = 0
        while index < specChars.count {
            let letter = specChars[index]
            let hasValue = index + 1 < specChars.count && specChars[index + 1] == ":"
            takesValue[letter] = hasValue
            index += hasValue ? 2 : 1
        }

        var flags: [Flag] = []
        var operands: [String] = []
        var position = 0
        while position < args.count {
            let arg = args[position]
            position += 1
            if arg == "--" {
                operands.append(contentsOf: args[position...])
                break
            }
            guard arg.hasPrefix("-"), arg.count > 1, !arg.hasPrefix("--") else {
                operands.append(arg)
                continue
            }
            var letters = Substring(arg.dropFirst())
            while let letter = letters.first {
                letters = letters.dropFirst()
                guard let hasValue = takesValue[letter] else {
                    if strict {
                        fsLog.error("unknown option -\(String(letter), privacy: .public)")
                        throw NTFSError.posix(EINVAL)
                    }
                    flags.append(Flag(letter: letter, value: nil))
                    continue
                }
                if hasValue {
                    if !letters.isEmpty {
                        flags.append(Flag(letter: letter, value: String(letters)))
                    } else if position < args.count {
                        flags.append(Flag(letter: letter, value: args[position]))
                        position += 1
                    } else {
                        fsLog.error("option -\(String(letter), privacy: .public) requires a value")
                        throw NTFSError.posix(EINVAL)
                    }
                    break
                }
                flags.append(Flag(letter: letter, value: nil))
            }
        }
        return (flags, operands)
    }

    // MARK: Mount

    /// Applies mount options to `options`.
    ///
    /// Accepted forms: `-o list`, `-olist`, bare `list` operands (some
    /// callers pass options without `-o`), `-r` (read-only), `-w`
    /// (read-write), `-u uid`, `-g gid`. A list is comma separated:
    ///
    ///   rdonly | ro            read-only mount
    ///   rw                     read-write mount (default)
    ///   norecover              leave the NTFS journal intact (default)
    ///   show_sys_files         expose $MFT etc. | hide_sys_files
    ///   ignore_case            case-insensitive lookups (default)
    ///   case_sensitive | noignore_case
    ///   uid=N, gid=N           owner/group reported for every item
    ///   fmask=OCT, dmask=OCT, umask=OCT
    ///
    /// Unknown list entries (nosuid, nodev, nobrowse, ...) are ignored; they
    /// are handled by the kernel / mount(8). Malformed numbers throw EINVAL.
    static func applyMountOptions(_ args: [String], to options: inout NTFSMountOptions) throws {
        let parsed = try getopt(args, spec: "o:rwu:g:", strict: false)
        for flag in parsed.flags {
            switch flag.letter {
            case "o":
                try applyMountList(flag.value ?? "", to: &options)
            case "r":
                options.readOnly = true
            case "w":
                options.readOnly = false
            case "u":
                options.uid = try decimal(flag.value, name: "uid")
            case "g":
                options.gid = try decimal(flag.value, name: "gid")
            default:
                fsLog.debug("ignoring mount flag -\(String(flag.letter), privacy: .public)")
            }
        }
        for operand in parsed.operands {
            try applyMountList(operand, to: &options)
        }
    }

    private static func applyMountList(_ list: String, to options: inout NTFSMountOptions) throws {
        for rawItem in list.split(separator: ",") {
            let item = rawItem.trimmingCharacters(in: .whitespaces)
            guard !item.isEmpty else { continue }
            let key: String
            let value: String?
            if let equals = item.firstIndex(of: "=") {
                key = String(item[..<equals]).lowercased()
                value = String(item[item.index(after: equals)...])
            } else {
                key = item.lowercased()
                value = nil
            }
            switch key {
            case "rdonly", "ro":
                options.readOnly = true
            case "rw":
                options.readOnly = false
            case "remove_hiberfile", "recover":
                throw NTFSError.posix(ENOTSUP)
            case "norecover":
                options.recover = false
            case "show_sys_files":
                options.showSystemFiles = true
            case "hide_sys_files":
                options.showSystemFiles = false
            case "ignore_case":
                options.ignoreCase = true
            case "case_sensitive", "noignore_case":
                options.ignoreCase = false
            case "uid":
                options.uid = try decimal(value, name: "uid")
            case "gid":
                options.gid = try decimal(value, name: "gid")
            case "fmask":
                options.fmask = try octalMask(value, name: "fmask")
            case "dmask":
                options.dmask = try octalMask(value, name: "dmask")
            case "umask":
                let mask = try octalMask(value, name: "umask")
                options.fmask = mask
                options.dmask = mask
            default:
                fsLog.debug("ignoring mount option '\(item, privacy: .public)'")
            }
        }
    }

    private static func decimal(_ value: String?, name: String) throws -> UInt32 {
        guard let value, let number = UInt32(value) else {
            fsLog.error("invalid \(name, privacy: .public) value '\(value ?? "", privacy: .public)'")
            throw NTFSError.posix(EINVAL)
        }
        return number
    }

    private static func octalMask(_ value: String?, name: String) throws -> UInt32 {
        guard let value, let number = UInt32(value, radix: 8), number <= 0o7777 else {
            fsLog.error("invalid \(name, privacy: .public) value '\(value ?? "", privacy: .public)'")
            throw NTFSError.posix(EINVAL)
        }
        return number
    }

    // MARK: Format

    /// Parses check options (FSCheckOptionSyntax "nqyfl"). Unknown flags are
    /// ignored so that a new DiskArbitration flag can never block automount.
    static func parseCheckOptions(_ args: [String]) -> NTFSCheckOptions {
        var options = NTFSCheckOptions()
        guard let parsed = try? getopt(args, spec: "nqyfl", strict: false) else {
            return options
        }
        for flag in parsed.flags {
            switch flag.letter {
            case "q": options.quick = true
            default:
                fsLog.debug("check: ignoring flag -\(String(flag.letter), privacy: .public)")
            }
        }
        return options
    }
}

// MARK: - Check / format workers

/// Runs on a background queue; communicates only through Sendable values.
private enum NTFSMaintenance {
    /// FSKit error used when a check finds a problem it can't (or may not) fix.
    static func damaged() -> any Error {
        FSError(.resourceDamaged)
    }

    /// Check of an unmounted device.
    static func check(io: BlockDeviceIO, options: NTFSCheckOptions,
                      task: FSTask, reporter: NTFSProgressReporter) throws {
        func say(_ message: String) {
            fsLog.notice("check: \(message, privacy: .public)")
            task.logMessage(message)
        }

        reporter.update(5)
        let info = try NTFSBridge.probe(io: io)
        guard info.isNTFS else {
            say("The device does not contain an NTFS file system.")
            throw FSError(.resourceUnrecognized)
        }
        say("""
            NTFS volume "\(info.label)", serial \(String(format: "%016llX", info.serial)), \
            \(info.totalSectors) sectors of \(info.bytesPerSector) bytes, cluster \(info.clusterSize) bytes.
            """)
        reporter.update(15)

        if info.hibernated {
            say("""
                WARNING: Windows is hibernated or used Fast Startup. The volume will be mounted \
                read-only to protect the hibernated session. Shut Windows down fully before reconnecting it.
                """)
        }
        if info.dirty {
            say("The volume is marked dirty (Windows requested a consistency check).")
        }

        // Activation repeats the health check and opens a questionable volume
        // read-only. A failed read-only mount still rejects the volume.
        if options.quick {
            reporter.finish()
            if info.dirty || info.hibernated {
                say("Quick check complete. Only a read-only mount will be attempted.")
            } else {
                say("Quick check passed.")
            }
            return
        }

        // Structural sanity check through a read-only libntfs-3g mount.
        // NOTE: libntfs-3g has no equivalent of Windows chkdsk; this verifies
        // that the boot sector, $MFT, $Volume, $Bitmap and the root index are
        // readable and consistent enough to mount, and that the root
        // directory's entries resolve. It does not scan every MFT record.
        var readOnlyOptions = NTFSMountOptions()
        readOnlyOptions.readOnly = true
        readOnlyOptions.recover = false
        let mount: NTFSMount
        do {
            mount = try NTFSMount(io: io, options: readOnlyOptions)
        } catch {
            say("The volume cannot be mounted read-only: \(error.localizedDescription)")
            throw damaged()
        }

        var unreadable = 0
        do {
            let volume = try mount.volumeInfo()
            say("""
                NTFS version \(volume.majorVersion).\(volume.minorVersion); \
                \(volume.freeClusters) of \(volume.totalClusters) clusters free; \
                \(volume.totalMFTRecords - min(volume.freeMFTRecords, volume.totalMFTRecords)) MFT records in use.
                """)
            reporter.update(35)

            let root = try mount.getattr(ntfsRootIno)
            guard root.type == .directory else {
                say("The root directory record is not a directory.")
                throw damaged()
            }

            // Collect first, then stat: the readdir body runs under the
            // bridge's volume lock and must not re-enter the bridge.
            var entries: [(name: String, ino: UInt64)] = []
            _ = try mount.readdir(dir: ntfsRootIno, cookie: 0) { name, ino, _, _ in
                if name != "." && name != ".." {
                    entries.append((name, ino))
                }
                return entries.count < 512
            }
            reporter.update(50)
            for (index, entry) in entries.enumerated() {
                do {
                    _ = try mount.getattr(entry.ino)
                } catch {
                    unreadable += 1
                    say("Cannot read \"\(entry.name)\" (MFT record \(entry.ino)): \(error.localizedDescription)")
                }
                if !entries.isEmpty {
                    reporter.update(50 + 20 * Double(index + 1) / Double(entries.count))
                }
            }
        } catch {
            try? mount.unmount(force: true)
            throw error
        }
        try? mount.unmount(force: true)
        reporter.update(70)

        if unreadable > 0 {
            say("\(unreadable) root directory entries are unreadable; run chkdsk /f on Windows.")
            throw damaged()
        }

        if info.dirty && !info.hibernated {
            say("The volume needs a consistency check in Windows.")
            throw damaged()
        }

        reporter.finish()
        say("Check complete.")
    }

    /// Check while the volume is mounted: report status from the live mount
    /// without opening a second libntfs-3g instance on the same device.
    static func checkLive(mount: NTFSMount, task: FSTask, reporter: NTFSProgressReporter) throws {
        let volume = try mount.volumeInfo()
        reporter.update(50)
        let root = try mount.getattr(ntfsRootIno)
        guard root.type == .directory else { throw damaged() }
        let message = """
            Volume "\(volume.label)" is mounted (\(volume.readOnly ? "read-only" : "read-write")); \
            NTFS \(volume.majorVersion).\(volume.minorVersion), \(volume.freeClusters) of \
            \(volume.totalClusters) clusters free. Unmount it for a full check.
            """
        fsLog.notice("check: \(message, privacy: .public)")
        task.logMessage(message)
        reporter.finish()
    }
}

// MARK: - NTFSFileSystem

final class NTFSFileSystem: FSUnaryFileSystem, FSUnaryFileSystemOperations,
                            FSManageableResourceMaintenanceOperations {

    /// Everything that belongs to the currently loaded resource.
    private struct Loaded {
        let resource: FSBlockDeviceResource
        let io: BlockDeviceIO
        let volume: NTFSVolume
        let gate: NTFSResourceGate
    }

    private let lock = NSLock()
    private var loaded: Loaded?

    // MARK: FSUnaryFileSystemOperations

    func didFinishLoading() {
        fsLog.notice("NTFS module loaded (libntfs-3g \(NTFSBridge.libraryVersion, privacy: .public))")
    }

    func probeResource(resource: FSResource,
                       replyHandler reply: @escaping @Sendable (FSProbeResult?, (any Error)?) -> Void) {
        guard let device = resource as? FSBlockDeviceResource else {
            reply(FSProbeResult.notRecognized, nil)
            return
        }
        do {
            let info = try NTFSBridge.probe(io: BlockDeviceIO(resource: device, readOnly: true))
            guard info.isNTFS else {
                reply(FSProbeResult.notRecognized, nil)
                return
            }
            let containerID = FSContainerIdentifier(uuid: info.uuid)
            fsLog.info("""
                probe \(device.bsdName, privacy: .public): NTFS "\(info.label, privacy: .public)" \
                dirty=\(info.dirty, privacy: .public) hibernated=\(info.hibernated, privacy: .public)
                """)
            if info.hibernated || info.dirty {
                // Mountable, but only read-only until Windows is shut down fully.
                reply(FSProbeResult.usableButLimited(name: info.label, containerID: containerID), nil)
            } else {
                reply(FSProbeResult.usable(name: info.label, containerID: containerID), nil)
            }
        } catch {
            fsLog.error("probe \(device.bsdName, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            reply(nil, error)
        }
    }

    func loadResource(resource: FSResource, options: FSTaskOptions,
                      replyHandler reply: @escaping @Sendable (FSVolume?, (any Error)?) -> Void) {
        do {
            guard let device = resource as? FSBlockDeviceResource else {
                throw FSError(.resourceUnrecognized)
            }
            if let existing = lock.withLock({ loaded }), existing.volume.liveMount() != nil {
                fsLog.error("load refused: a volume is already active")
                throw NTFSError.posix(EBUSY)
            }

            var mountOptions = NTFSMountOptions()
            try NTFSTaskOptionParser.applyMountOptions(options.taskOptions, to: &mountOptions)

            let ntfs = try NTFSBridge.probe(io: BlockDeviceIO(resource: device, readOnly: true))
            guard ntfs.isNTFS else { throw FSError(.resourceUnrecognized) }
            let volumeUUID = ntfs.uuid
            let label = ntfs.label
            let gate = NTFSResourceGate()
            let io = BlockDeviceIO(resource: device, readOnly: false)
            let volume = NTFSVolume(volumeID: FSVolume.Identifier(uuid: volumeUUID),
                                    volumeName: FSFileName(string: label.isEmpty ? "Untitled" : label),
                                    io: io,
                                    options: mountOptions,
                                    gate: gate,
                                    isNTFS: true)
            lock.withLock {
                loaded = Loaded(resource: device, io: io, volume: volume, gate: gate)
            }
            containerStatus = FSContainerStatus.ready
            fsLog.notice("loaded \(device.bsdName, privacy: .public) (writable=\(device.isWritable, privacy: .public))")
            reply(volume, nil)
        } catch {
            fsLog.error("load failed: \(error.localizedDescription, privacy: .public)")
            reply(nil, error)
        }
    }

    func unloadResource(resource: FSResource, options: FSTaskOptions,
                        replyHandler reply: @escaping @Sendable ((any Error)?) -> Void) {
        let previous: Loaded? = lock.withLock {
            let current = loaded
            loaded = nil
            return current
        }
        // Normally FSKit deactivated the volume already; make sure no
        // libntfs-3g instance outlives the resource.
        previous?.volume.forceShutdown()
        fsLog.notice("unloaded resource")
        reply(nil)
    }

    // MARK: FSManageableResourceMaintenanceOperations

    func startCheck(task: FSTask, options: FSTaskOptions) throws -> Progress {
        let checkOptions = NTFSTaskOptionParser.parseCheckOptions(options.taskOptions)
        guard let current = lock.withLock({ loaded }) else {
            fsLog.error("check requested without a loaded resource")
            throw NTFSError.posix(ENXIO)
        }
        let io = current.io
        let gate = current.gate
        let liveMount = current.volume.liveMount()
        if liveMount == nil {
            guard gate.beginMaintenance() else { throw NTFSError.posix(EBUSY) }
        }

        let reporter = NTFSProgressReporter()
        fsLog.notice("""
            check \(current.resource.bsdName, privacy: .public) started \
            (quick=\(checkOptions.quick, privacy: .public) live=\(liveMount != nil, privacy: .public))
            """)

        DispatchQueue.global(qos: .utility).async {
            var failure: (any Error)?
            do {
                if let liveMount {
                    try NTFSMaintenance.checkLive(mount: liveMount, task: task, reporter: reporter)
                } else {
                    try NTFSMaintenance.check(io: io, options: checkOptions, task: task, reporter: reporter)
                }
            } catch {
                failure = error
                fsLog.error("check failed: \(error.localizedDescription, privacy: .public)")
            }
            if liveMount == nil {
                gate.endMaintenance()
            }
            task.didComplete(error: failure)
        }
        return reporter.progress
    }

    func startFormat(task: FSTask, options: FSTaskOptions) throws -> Progress {
        throw NTFSError.posix(ENOTSUP)
    }
}
