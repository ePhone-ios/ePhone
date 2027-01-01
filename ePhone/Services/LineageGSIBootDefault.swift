//
//  LineageGSIBootDefault.swift
//  ePhone
//
//  Makes a GSI phone start with one tap on Boot. The pinned LineageOS 24 VM
//  (FirmwareCatalog.lineageVMURL and lineageVMSHA256) boots through GRUB,
//  which reads its default menu entry and the SELinux choice
//  from a 1024-byte GRUBENV file in the FAT32 PERSIST partition of the
//  primary qcow2 disk. This helper sets that file to the "Boot GSI from
//  /dev/block/vdc" entry in permissive mode, so the LineageOS boot menu
//  picks the GSI and starts it without any menu choices.
//
//  Only the data clusters of the existing GRUBENV file are overwritten in
//  place. The qcow2 header, L1/L2 tables, GPT, FAT and directory entries do
//  not change.
//

import Foundation

enum LineageGSIBootDefault {
    /// GRUB menu path that the pinned LineageOS 24 VM image saves when the
    /// "Boot GSI from /dev/block/vdc" entry is chosen.
    static let gsiEntry = "advancedoptions-virtio_common>android-virtio_common-gsifromvdc"
    /// Size of the GRUB environment block file (grub-editenv default).
    static let environmentBlockSize = 1024

    enum PatchError: LocalizedError {
        case invalidQcow2
        case unsupportedQcow2(String)
        case invalidGPT
        case persistPartitionMissing
        case invalidFAT32(String)
        case environmentFileMissing
        case environmentFileInvalid(Int)
        case unsupportedCluster(String)
        case outOfBounds

        var errorDescription: String? {
            switch self {
            case .invalidQcow2:
                return "the primary disk is not a qcow2 file"
            case .unsupportedQcow2(let detail):
                return "the qcow2 disk is not supported (\(detail))"
            case .invalidGPT:
                return "the primary disk has no valid partition table"
            case .persistPartitionMissing:
                return "the primary disk has no persist partition"
            case .invalidFAT32(let detail):
                return "the persist partition is not FAT32 (\(detail))"
            case .environmentFileMissing:
                return "the persist partition has no grubenv file"
            case .environmentFileInvalid(let size):
                return "the grubenv file is not a 1024-byte environment block (\(size) bytes)"
            case .unsupportedCluster(let detail):
                return "the disk layout is not supported (\(detail))"
            case .outOfBounds:
                return "the grubenv write is outside the disk"
            }
        }
    }

    /// Points the LineageOS boot menu at the GSI and sets SELinux permissive.
    /// Returns true when the environment block changed and false when it
    /// already had the GSI settings.
    @discardableResult
    static func apply(toDiskAt diskURL: URL) throws -> Bool {
        let handle = try FileHandle(forUpdating: diskURL)
        defer { try? handle.close() }
        let disk = try Qcow2Disk(handle: handle)
        let persist = try disk.partition(named: "persist")
        let fat = try Fat32Volume(disk: disk,
                                  offset: persist.offset,
                                  size: persist.size)
        let file = try fat.rootFile(named: "GRUBENV")
        guard file.size == UInt32(environmentBlockSize) else {
            throw PatchError.environmentFileInvalid(Int(file.size))
        }
        let old = try fat.contents(of: file)
        guard old.count == environmentBlockSize else {
            throw PatchError.environmentFileInvalid(old.count)
        }
        let updated = try updatedEnvironment(old)
        guard updated != old else { return false }
        try fat.write(updated, to: file)
        try handle.synchronize()
        return true
    }

    /// Rebuilds the 1024-byte GRUB environment block with the GSI boot
    /// default, SELinux permissive and a 3-second menu countdown. Comment
    /// lines and the order of other variables stay; the block is padded
    /// with '#' like grub-editenv does.
    static func updatedEnvironment(_ data: Data) throws -> Data {
        let wanted: [(key: String, value: String)] = [
            ("android_selinux_permissive", "1"),
            ("grub_android_default", gsiEntry),
            ("grub_timeout", "3")
        ]
        let text = String(decoding: data, as: UTF8.self)
        var comments: [String] = []
        var pairs: [(key: String, value: String)] = []
        var seen = Set<String>()
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.isEmpty { continue }
            if line.allSatisfy({ $0 == "#" }) { continue }
            if line.hasPrefix("#") {
                comments.append(line)
                continue
            }
            guard let equals = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<equals])
            guard !key.isEmpty else { continue }
            var value = String(line[line.index(after: equals)...])
            if let replacement = wanted.first(where: { $0.key == key }) {
                value = replacement.value
                seen.insert(key)
            }
            pairs.append((key, value))
        }
        for item in wanted where !seen.contains(item.key) {
            pairs.append((item.key, item.value))
        }
        var output = comments.map { $0 + "\n" }.joined()
        for pair in pairs {
            output += pair.key + "=" + pair.value + "\n"
        }
        guard let raw = output.data(using: .ascii) else {
            throw PatchError.environmentFileInvalid(data.count)
        }
        guard raw.count <= environmentBlockSize else {
            throw PatchError.environmentFileInvalid(raw.count)
        }
        var block = raw
        block.append(Data([UInt8](repeating: 0x23, count: environmentBlockSize - raw.count)))
        return block
    }
}

// MARK: - qcow2 reader and in-place writer

private final class Qcow2Disk {
    struct Partition {
        let offset: UInt64
        let size: UInt64
    }

    /// Mask for the cluster offset bits of an L1 or L2 entry.
    private static let offsetMask: UInt64 = 0x00FF_FFFF_FFFF_FE00
    /// Bit 62 of an L2 entry marks a compressed cluster.
    private static let compressedFlag: UInt64 = 1 << 62

    let handle: FileHandle
    let clusterBits: UInt32
    let clusterSize: UInt64
    let virtualSize: UInt64
    let l1Table: [UInt64]

    init(handle: FileHandle) throws {
        self.handle = handle
        let header = try handle.readChunk(at: 0, count: 104)
        guard header.count == 104,
              header.uint8(at: 0) == 0x51, header.uint8(at: 1) == 0x46,
              header.uint8(at: 2) == 0x49, header.uint8(at: 3) == 0xFB else {
            throw LineageGSIBootDefault.PatchError.invalidQcow2
        }
        let version = header.beUInt32(at: 4)
        guard version == 2 || version == 3 else {
            throw LineageGSIBootDefault.PatchError.unsupportedQcow2("version \(version)")
        }
        guard header.beUInt64(at: 8) == 0 else {
            throw LineageGSIBootDefault.PatchError.unsupportedQcow2("backing file")
        }
        let bits = header.beUInt32(at: 20)
        guard bits >= 9, bits <= 21 else {
            throw LineageGSIBootDefault.PatchError.unsupportedQcow2("cluster size")
        }
        guard header.beUInt32(at: 32) == 0 else {
            throw LineageGSIBootDefault.PatchError.unsupportedQcow2("encryption")
        }
        let l1Size = header.beUInt32(at: 36)
        let l1Offset = header.beUInt64(at: 40)
        let size = header.beUInt64(at: 24)
        guard l1Size > 0, l1Size <= 1_048_576, l1Offset != 0 else {
            throw LineageGSIBootDefault.PatchError.unsupportedQcow2("L1 table")
        }
        let tableBytes = Int(l1Size) * 8
        let raw = try handle.readChunk(at: l1Offset, count: tableBytes)
        guard raw.count == tableBytes else {
            throw LineageGSIBootDefault.PatchError.invalidQcow2
        }
        var entries: [UInt64] = []
        entries.reserveCapacity(Int(l1Size))
        for index in 0..<Int(l1Size) {
            entries.append(raw.beUInt64(at: index * 8))
        }
        self.clusterBits = bits
        self.clusterSize = UInt64(1) << UInt64(bits)
        self.virtualSize = size
        self.l1Table = entries
    }

    /// Finds a GPT partition by its name (for example "persist").
    func partition(named name: String) throws -> Partition {
        let header = try readVirtual(at: 512, count: 92)
        guard header.count == 92,
              header.uint8(at: 0) == 0x45, header.uint8(at: 1) == 0x46,
              header.uint8(at: 2) == 0x49, header.uint8(at: 3) == 0x20,
              header.uint8(at: 4) == 0x50, header.uint8(at: 5) == 0x41,
              header.uint8(at: 6) == 0x52, header.uint8(at: 7) == 0x54 else {
            throw LineageGSIBootDefault.PatchError.invalidGPT
        }
        let entryLBA = header.beUInt64(at: 72)
        let entryCount = Int(header.beUInt32(at: 80))
        let entrySize = Int(header.beUInt32(at: 84))
        guard entryCount > 0, entryCount <= 4096,
              entrySize >= 128, entrySize <= 1024 else {
            throw LineageGSIBootDefault.PatchError.invalidGPT
        }
        let tableBytes = entryCount * entrySize
        let (tableOffset, tableOverflow) = entryLBA.multipliedReportingOverflow(by: 512)
        guard !tableOverflow else {
            throw LineageGSIBootDefault.PatchError.invalidGPT
        }
        let table = try readVirtual(at: tableOffset, count: tableBytes)
        guard table.count == tableBytes else {
            throw LineageGSIBootDefault.PatchError.invalidGPT
        }
        let wanted = name.lowercased()
        for index in 0..<entryCount {
            let base = index * entrySize
            let entry = table.subdata(in: base..<(base + entrySize))
            guard entry.prefix(16).contains(where: { $0 != 0 }) else { continue }
            let firstLBA = entry.beUInt64(at: 32)
            let lastLBA = entry.beUInt64(at: 40)
            guard lastLBA >= firstLBA else { continue }
            var units: [UInt16] = []
            for unit in 0..<36 {
                let value = entry.leUInt16(at: 56 + unit * 2)
                if value == 0 { break }
                units.append(value)
            }
            let partitionName = String(decoding: units, as: UTF16.self)
            guard partitionName.lowercased() == wanted else { continue }
            // LBAs come from the disk image, so every multiply and add below
            // must reject overflow instead of trapping on a damaged header.
            let (offset, offsetOverflow) = firstLBA.multipliedReportingOverflow(by: 512)
            let (sectors, sectorOverflow) = (lastLBA - firstLBA).addingReportingOverflow(1)
            let (size, sizeOverflow) = sectors.multipliedReportingOverflow(by: 512)
            guard !offsetOverflow, !sectorOverflow, !sizeOverflow,
                  offset <= virtualSize, size <= virtualSize - offset else {
                throw LineageGSIBootDefault.PatchError.invalidGPT
            }
            return Partition(offset: offset, size: size)
        }
        throw LineageGSIBootDefault.PatchError.persistPartitionMissing
    }

    /// Reads bytes at a virtual disk offset. Unallocated clusters read as zero.
    func readVirtual(at offset: UInt64, count: Int) throws -> Data {
        guard offset <= virtualSize, UInt64(count) <= virtualSize - offset else {
            throw LineageGSIBootDefault.PatchError.outOfBounds
        }
        var result = Data()
        result.reserveCapacity(count)
        var position = offset
        var remaining = count
        while remaining > 0 {
            let inCluster = position & (clusterSize - 1)
            let take = Int(min(UInt64(remaining), clusterSize - inCluster))
            if let fileCluster = try fileOffset(ofClusterAt: position) {
                let chunk = try handle.readChunk(at: fileCluster + inCluster, count: take)
                guard chunk.count == take else {
                    throw LineageGSIBootDefault.PatchError.invalidQcow2
                }
                result.append(chunk)
            } else {
                result.append(Data(count: take))
            }
            position += UInt64(take)
            remaining -= take
        }
        return result
    }

    /// Writes bytes at a virtual disk offset. Every cluster on the way must
    /// already be allocated, so the qcow2 metadata stays untouched.
    func writeVirtual(at offset: UInt64, data: Data) throws {
        guard !data.isEmpty else { return }
        guard offset <= virtualSize, UInt64(data.count) <= virtualSize - offset else {
            throw LineageGSIBootDefault.PatchError.outOfBounds
        }
        var position = offset
        var index = 0
        while index < data.count {
            let inCluster = position & (clusterSize - 1)
            let take = min(data.count - index, Int(clusterSize - inCluster))
            guard let fileCluster = try fileOffset(ofClusterAt: position) else {
                throw LineageGSIBootDefault.PatchError.unsupportedCluster("unallocated cluster")
            }
            let chunk = data.subdata(in: index..<(index + take))
            try handle.writeChunk(chunk, at: fileCluster + inCluster)
            position += UInt64(take)
            index += take
        }
    }

    /// File offset of the qcow2 data cluster that holds the virtual cluster
    /// for the given virtual byte offset, or nil when it is unallocated.
    private func fileOffset(ofClusterAt offset: UInt64) throws -> UInt64? {
        let cluster = offset >> UInt64(clusterBits)
        let entriesPerL2 = clusterSize / 8
        let l1Index = Int(cluster / entriesPerL2)
        guard l1Index < l1Table.count else {
            throw LineageGSIBootDefault.PatchError.unsupportedCluster("offset past L1 table")
        }
        let l1Entry = l1Table[l1Index]
        let l2Offset = l1Entry & Qcow2Disk.offsetMask
        guard l2Offset != 0 else { return nil }
        let l2Index = Int(cluster % entriesPerL2)
        let entry = try handle.readChunk(at: l2Offset + UInt64(l2Index) * 8, count: 8)
        guard entry.count == 8 else {
            throw LineageGSIBootDefault.PatchError.invalidQcow2
        }
        let l2Entry = entry.beUInt64(at: 0)
        guard l2Entry & Qcow2Disk.compressedFlag == 0 else {
            throw LineageGSIBootDefault.PatchError.unsupportedCluster("compressed cluster")
        }
        let dataOffset = l2Entry & Qcow2Disk.offsetMask
        return dataOffset != 0 ? dataOffset : nil
    }
}

// MARK: - FAT32 reader and in-place file writer

private final class Fat32Volume {
    struct FileEntry {
        let firstCluster: UInt32
        let size: UInt32
    }

    let disk: Qcow2Disk
    let partitionOffset: UInt64
    let partitionSize: UInt64
    let clusterSize: UInt64
    let fatOffset: UInt64
    let dataOffset: UInt64
    let rootCluster: UInt32

    init(disk: Qcow2Disk, offset: UInt64, size: UInt64) throws {
        self.disk = disk
        self.partitionOffset = offset
        self.partitionSize = size
        let boot = try disk.readVirtual(at: offset, count: 512)
        guard boot.count == 512 else {
            throw LineageGSIBootDefault.PatchError.invalidFAT32("boot sector missing")
        }
        let bytesPerSector = UInt32(boot.leUInt16(at: 11))
        let sectorsPerCluster = UInt32(boot.uint8(at: 13))
        let reserved = UInt32(boot.leUInt16(at: 14))
        let fats = UInt32(boot.uint8(at: 16))
        let fatSize = boot.leUInt32(at: 36)
        let root = boot.leUInt32(at: 44)
        guard bytesPerSector == 512 || bytesPerSector == 1024
                || bytesPerSector == 2048 || bytesPerSector == 4096,
              sectorsPerCluster > 0, sectorsPerCluster <= 128,
              sectorsPerCluster & (sectorsPerCluster - 1) == 0,
              reserved > 0, fats == 1 || fats == 2, fatSize > 0, root >= 2 else {
            throw LineageGSIBootDefault.PatchError.invalidFAT32("bad boot sector")
        }
        let cluster = UInt64(bytesPerSector) * UInt64(sectorsPerCluster)
        let (reservedBytes, reservedOverflow) = UInt64(reserved).multipliedReportingOverflow(by: UInt64(bytesPerSector))
        let (fat, fatOverflow) = offset.addingReportingOverflow(reservedBytes)
        let (fatBytes, fatBytesOverflow) = UInt64(fatSize).multipliedReportingOverflow(by: UInt64(bytesPerSector))
        let (allFats, allFatsOverflow) = fatBytes.multipliedReportingOverflow(by: UInt64(fats))
        let (data, dataOverflow) = fat.addingReportingOverflow(allFats)
        guard !reservedOverflow, !fatOverflow, !fatBytesOverflow, !allFatsOverflow, !dataOverflow else {
            throw LineageGSIBootDefault.PatchError.invalidFAT32("bad layout")
        }
        guard cluster >= 512, cluster <= 65_536,
              fat > offset, data > fat, data <= offset + size else {
            throw LineageGSIBootDefault.PatchError.invalidFAT32("bad layout")
        }
        self.clusterSize = cluster
        self.fatOffset = fat
        self.dataOffset = data
        self.rootCluster = root
    }

    /// Finds a file in the root directory by its 8.3 short name (the
    /// LineageOS image stores GRUBENV without a long name).
    func rootFile(named shortName: String) throws -> FileEntry {
        let wanted = shortName.uppercased()
        let clusters = try clusterChain(startingAt: rootCluster, maxClusters: 256)
        for cluster in clusters {
            let data = try disk.readVirtual(at: try clusterOffset(cluster),
                                            count: Int(clusterSize))
            var index = 0
            while index + 32 <= data.count {
                let entry = data.subdata(in: index..<(index + 32))
                index += 32
                let first = entry.uint8(at: 0)
                if first == 0x00 {
                    throw LineageGSIBootDefault.PatchError.environmentFileMissing
                }
                if first == 0xE5 { continue }
                let attributes = entry.uint8(at: 11)
                if attributes == 0x0F { continue }
                guard attributes & 0x08 == 0, attributes & 0x10 == 0 else { continue }
                let base = String(decoding: entry.subdata(in: 0..<8), as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)
                let ext = String(decoding: entry.subdata(in: 8..<11), as: UTF8.self)
                    .trimmingCharacters(in: .whitespaces)
                let name = ext.isEmpty ? base : base + "." + ext
                guard name.uppercased() == wanted else { continue }
                let high = UInt32(entry.leUInt16(at: 20)) << 16
                let low = UInt32(entry.leUInt16(at: 26))
                return FileEntry(firstCluster: high | low, size: entry.leUInt32(at: 28))
            }
        }
        throw LineageGSIBootDefault.PatchError.environmentFileMissing
    }

    /// Reads a file through its cluster chain, cut to its directory size.
    func contents(of file: FileEntry) throws -> Data {
        let clusters = try clusterChain(startingAt: file.firstCluster, maxClusters: 1024)
        var result = Data()
        for cluster in clusters {
            if result.count >= Int(file.size) { break }
            let data = try disk.readVirtual(at: try clusterOffset(cluster),
                                            count: Int(clusterSize))
            result.append(data)
        }
        guard result.count >= Int(file.size) else {
            throw LineageGSIBootDefault.PatchError.environmentFileInvalid(result.count)
        }
        return result.subdata(in: 0..<Int(file.size))
    }

    /// Overwrites a file's data clusters. The size must not grow, so the FAT
    /// chain and directory entry stay valid.
    func write(_ data: Data, to file: FileEntry) throws {
        guard data.count == Int(file.size) else {
            throw LineageGSIBootDefault.PatchError.outOfBounds
        }
        let clusters = try clusterChain(startingAt: file.firstCluster, maxClusters: 1024)
        var written = 0
        for cluster in clusters {
            if written >= data.count { break }
            let take = min(data.count - written, Int(clusterSize))
            let chunk = data.subdata(in: written..<(written + take))
            try disk.writeVirtual(at: try clusterOffset(cluster), data: chunk)
            written += take
        }
        guard written == data.count else {
            throw LineageGSIBootDefault.PatchError.outOfBounds
        }
    }

    private func clusterOffset(_ cluster: UInt32) throws -> UInt64 {
        guard cluster >= 2 else {
            throw LineageGSIBootDefault.PatchError.invalidFAT32("bad cluster number")
        }
        let (relative, relativeOverflow) = UInt64(cluster - 2).multipliedReportingOverflow(by: clusterSize)
        let (start, startOverflow) = dataOffset.addingReportingOverflow(relative)
        let (partitionEnd, endOverflow) = partitionOffset.addingReportingOverflow(partitionSize)
        guard !relativeOverflow, !startOverflow, !endOverflow,
              start >= dataOffset, start <= partitionEnd,
              clusterSize <= partitionEnd - start else {
            throw LineageGSIBootDefault.PatchError.invalidFAT32("cluster outside partition")
        }
        return start
    }

    private func nextCluster(after cluster: UInt32) throws -> UInt32 {
        let (relative, relativeOverflow) = UInt64(cluster).multipliedReportingOverflow(by: 4)
        let (entryOffset, offsetOverflow) = fatOffset.addingReportingOverflow(relative)
        guard !relativeOverflow, !offsetOverflow else {
            throw LineageGSIBootDefault.PatchError.invalidFAT32("bad cluster in chain")
        }
        let entry = try disk.readVirtual(at: entryOffset, count: 4)
        guard entry.count == 4 else {
            throw LineageGSIBootDefault.PatchError.invalidFAT32("FAT entry missing")
        }
        return entry.leUInt32(at: 0) & 0x0FFF_FFFF
    }

    private func clusterChain(startingAt start: UInt32, maxClusters: Int) throws -> [UInt32] {
        var chain: [UInt32] = []
        var seen = Set<UInt32>()
        var current = start
        while current >= 2 && current < 0x0FFF_FFF8 {
            guard current != 0x0FFF_FFF7 else {
                throw LineageGSIBootDefault.PatchError.invalidFAT32("bad cluster in chain")
            }
            guard chain.count < maxClusters, seen.insert(current).inserted else {
                throw LineageGSIBootDefault.PatchError.invalidFAT32("cluster chain loop")
            }
            chain.append(current)
            current = try nextCluster(after: current)
        }
        guard !chain.isEmpty else {
            throw LineageGSIBootDefault.PatchError.invalidFAT32("empty cluster chain")
        }
        return chain
    }
}

// MARK: - Byte and file helpers

private extension Data {
    func uint8(at offset: Int) -> UInt8 {
        return self[startIndex + offset]
    }

    func leUInt16(at offset: Int) -> UInt16 {
        let index = startIndex + offset
        let low = UInt16(self[index])
        let high = UInt16(self[index + 1]) << 8
        return low | high
    }

    func leUInt32(at offset: Int) -> UInt32 {
        let index = startIndex + offset
        let b0 = UInt32(self[index])
        let b1 = UInt32(self[index + 1]) << 8
        let b2 = UInt32(self[index + 2]) << 16
        let b3 = UInt32(self[index + 3]) << 24
        return b0 | b1 | b2 | b3
    }

    func beUInt32(at offset: Int) -> UInt32 {
        let index = startIndex + offset
        let b0 = UInt32(self[index]) << 24
        let b1 = UInt32(self[index + 1]) << 16
        let b2 = UInt32(self[index + 2]) << 8
        let b3 = UInt32(self[index + 3])
        return b0 | b1 | b2 | b3
    }

    func beUInt64(at offset: Int) -> UInt64 {
        let index = startIndex + offset
        var value: UInt64 = 0
        for step in 0..<8 {
            value = (value << 8) | UInt64(self[index + step])
        }
        return value
    }
}

private extension FileHandle {
    func readChunk(at offset: UInt64, count: Int) throws -> Data {
        try seek(toOffset: offset)
        return try read(upToCount: count) ?? Data()
    }

    func writeChunk(_ data: Data, at offset: UInt64) throws {
        try seek(toOffset: offset)
        try write(contentsOf: data)
    }
}
