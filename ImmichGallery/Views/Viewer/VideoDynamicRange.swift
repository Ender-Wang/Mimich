import AVFoundation

/// Describes the selected track's signalling. Neither a wide gamut nor HEVC alone implies HDR.
enum VideoDynamicRange: Equatable {
    case unknown, sdr, hdr, hlg, pq, dolbyVision

    var label: String? {
        switch self {
        case .unknown: nil
        case .sdr: "SDR"
        case .hdr: "HDR"
        case .hlg: "HDR · HLG"
        case .pq: "HDR · PQ"
        case .dolbyVision: "HDR · Dolby Vision"
        }
    }

    @MainActor static func read(_ track: AVAssetTrack) async -> Self {
        let formats = try? await track.load(.formatDescriptions)
        guard !Task.isCancelled else { return .unknown }
        let traits = try? await track.load(.mediaCharacteristics)
        return classify(formats ?? [], containsHDR: traits?.contains(.containsHDRVideo) == true)
    }

    static func classify(_ formats: [CMFormatDescription], containsHDR: Bool) -> Self {
        // Several sample descriptions can belong to the same track. Don't guess which one is in use.
        let ranges = Set(formats.map(classify))
        if ranges.count == 1, let range = ranges.first, range != .unknown {
            return range == .sdr && containsHDR ? .unknown : range
        }
        if ranges.contains(.sdr) { return .unknown }
        return containsHDR || (!ranges.isEmpty && !ranges.contains(.unknown)) ? .hdr : .unknown
    }

    private static func classify(_ format: CMFormatDescription) -> Self {
        func value(_ key: CFString) -> Any? { CMFormatDescriptionGetExtension(format, extensionKey: key) }
        let codec = CMFormatDescriptionGetMediaSubType(format)
        let atoms = value(kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any]
        // iPhones can signal Dolby Vision with a backward-compatible hvc1 sample entry.
        if codec == kCMVideoCodecType_DolbyVisionHEVC || codec == 0x64766865 /* dvhe */
            || ["dvcC", "dvvC", "dvwC"].contains(where: { atoms?[$0] != nil }) {
            return .dolbyVision
        }
        guard value(kCMFormatDescriptionExtension_LogTransferFunction) == nil else { return .unknown }
        let transfer = value(kCMFormatDescriptionExtension_AlternativeTransferCharacteristics)
            ?? value(kCMFormatDescriptionExtension_TransferFunction)
        guard let transfer = transfer as? String else { return .unknown }
        if transfer == kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String { return .hlg }
        if transfer == kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String { return .pq }
        let sdr = [kCMFormatDescriptionTransferFunction_ITU_R_709_2, kCMFormatDescriptionTransferFunction_ITU_R_2020,
                   kCMFormatDescriptionTransferFunction_sRGB, kCMFormatDescriptionTransferFunction_SMPTE_240M_1995]
        return sdr.contains(where: { $0 as String == transfer }) ? .sdr : .unknown
    }
}

enum VideoDisplayRange {
    case unknown, sdr, edr

    init(headroom: CGFloat?) {
        guard let headroom, headroom.isFinite, headroom >= 1 else { self = .unknown; return }
        self = headroom > 1 ? .edr : .sdr
    }
}
