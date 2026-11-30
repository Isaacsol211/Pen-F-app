import Foundation

/// What a save from the card brings over: the camera's smaller JPEG (quick, for sharing), the
/// full-size JPEG, or the RAW (slowest, for editing). The card browser and the photo viewer ask.
enum SaveKind: String, CaseIterable, Identifiable, Sendable {
    case quick, jpeg, raw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quick: "Quick"
        case .jpeg: "Full-size JPEG"
        case .raw: "RAW"
        }
    }

    var purpose: String {
        switch self {
        case .quick: "For sharing · about 2,000 px"
        case .jpeg: "Every pixel the camera saved"
        case .raw: "For editing · the slowest"
        }
    }
}

/// One file to fetch: the original, or with `quick` the camera's smaller JPEG of it.
struct SaveItem: Hashable, Sendable {
    let image: CameraImage
    let quick: Bool
}

/// A save worked out for one kind: what to fetch, what's left out and why, and how much it is.
struct SavePlan {
    let kind: SaveKind
    let items: [SaveItem]
    /// Photos this kind can't bring (no RAW, no JPEG, no smaller copy).
    let left: Int
    /// Why, when some are left (or why the choice can't be used at all).
    let note: String?
    /// Bytes to download, nil when the camera doesn't list sizes.
    let bytes: Int?

    var available: Bool { !items.isEmpty }
}

extension CameraModel {
    static let photoExtensions: Set<String> = ["JPG", "JPEG", "HIF", "HEIF", "HEIC"]

    /// A RAW file's JPEG (or HEIF) twin from RAW+JPEG shooting, or the photo itself.
    func jpegCompanion(of image: CameraImage) -> CameraImage? {
        if Self.photoExtensions.contains(image.fileExtension) { return image }
        let base = (image.name as NSString).deletingPathExtension
        return images.first {
            $0.directory == image.directory && Self.photoExtensions.contains($0.fileExtension)
                && ($0.name as NSString).deletingPathExtension == base
        }
    }

    /// About what one quick copy weighs (a 2,000 px JPEG; 0.4–0.7 MB from the PEN-F), for estimates.
    static let quickCopyBytes = 650_000

    /// What saving `images` as `kind` would fetch. A RAW+JPEG pair counts once, whichever of the two
    /// was picked; videos come full size (Quick and JPEG) or not at all (RAW).
    func planSave(_ images: [CameraImage], as kind: SaveKind) -> SavePlan {
        var items: [SaveItem] = []
        var seen = Set<String>()
        var left = 0
        var noSmall = 0
        var bytes = 0, sized = true
        func add(_ item: SaveItem) {
            guard seen.insert(item.image.path + (item.quick ? "#quick" : "")).inserted else { return }
            items.append(item)
            if item.quick {
                // Never more than the original it's made from.
                bytes += item.image.size > 0 ? min(item.image.size, Self.quickCopyBytes) : Self.quickCopyBytes
            } else if item.image.size > 0 {
                bytes += item.image.size
            } else {
                sized = false
            }
        }
        // One entry per shot: the JPEG and RAW of a pair are the same photo.
        var shots: [CameraImage] = []
        var shotKeys = Set<String>()
        for image in images {
            let key = image.directory + "/" + (image.name as NSString).deletingPathExtension + (image.isVideo ? "#video" : "")
            if shotKeys.insert(key).inserted { shots.append(image) }
        }
        for image in shots {
            if image.isVideo {
                if kind == .raw { left += 1 } else { add(SaveItem(image: image, quick: false)) }
                continue
            }
            switch kind {
            case .quick:
                let source = jpegCompanion(of: image) ?? image
                if driver?.canMakeQuickCopy(of: source) == true {
                    add(SaveItem(image: source, quick: true))
                } else {
                    left += 1
                    if jpegCompanion(of: image) != nil { noSmall += 1 }
                }
            case .jpeg:
                if let jpeg = jpegCompanion(of: image) { add(SaveItem(image: jpeg, quick: false)) } else { left += 1 }
            case .raw:
                if let raw = rawCompanion(of: image) { add(SaveItem(image: raw, quick: false)) } else { left += 1 }
            }
        }
        var note: String?
        if left > 0 {
            let all = items.isEmpty
            switch kind {
            case .quick:
                note = !all ? "\(left) of \(shots.count) can't be made smaller and are left out."
                    : noSmall > 0 ? "This camera only sends full-size files."
                    : "Shot as RAW only: this camera can't make a smaller copy of a RAW."
            case .jpeg:
                note = all ? "Shot as RAW only: there's no JPEG." : "\(left) of \(shots.count) have no JPEG and are left out."
            case .raw:
                note = all ? (shots.count == 1 ? "This photo has no RAW file. Shoot RAW+JPEG to have one."
                                               : "None of these has a RAW file. Shoot RAW+JPEG to have one.")
                    : "\(left) of \(shots.count) have no RAW file and are left out."
            }
        }
        return SavePlan(kind: kind, items: items, left: left, note: note, bytes: sized ? bytes : nil)
    }

    /// Bytes per second to plan with: this camera's last measured speed (kept between launches), what
    /// this model was measured at, or a typical 2.4 GHz camera link.
    var plannedTransferRate: Double {
        measuredTransferRate ?? rememberedTransferRate ?? profile?.transferRate ?? 2_500_000
    }

    private var transferRateKey: String { "transferRate." + (cameraName ?? brand.rawValue) }

    /// The speed this camera managed last time, from an earlier launch.
    var rememberedTransferRate: Double? {
        let value = UserDefaults.standard.double(forKey: transferRateKey)
        return value > 0 ? value : nil
    }

    func rememberTransferRate(_ rate: Double) {
        UserDefaults.standard.set(rate, forKey: transferRateKey)
    }

    /// "about 5 s", "about 2 min".
    func estimatedTime(for plan: SavePlan) -> String? {
        guard let bytes = plan.bytes, plan.available else { return nil }
        // Each file also costs a moment to ask for, and a quick copy longer while the camera makes it
        // (0.6–0.8 s on the PEN-F).
        let seconds = Double(bytes) / plannedTransferRate + plan.items.reduce(0) { $0 + ($1.quick ? 0.7 : 0.3) }
        if seconds < 10 { return "about \(max(1, Int(seconds.rounded()))) s" }
        if seconds < 60 { return "about \(Int((seconds / 5).rounded()) * 5) s" }
        let minutes = seconds / 60
        return minutes < 10 ? String(format: "about %.0f min", minutes.rounded()) : "about \(Int(minutes.rounded())) min"
    }

    static func sizeText(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// "2.4 MB/s"
    static func rateText(_ bytesPerSecond: Double) -> String {
        String(format: bytesPerSecond >= 10_000_000 ? "%.0f MB/s" : "%.1f MB/s", bytesPerSecond / 1_000_000)
    }

    /// How a save went.
    struct SaveOutcome {
        var photos = 0
        /// RAW files Photos couldn't open, put in Files ▸ Shutterlink ▸ RAW instead.
        var files = 0
        var geotagged = 0
        var failures: [Error] = []
        var saved: Int { photos + files }
    }

    /// Saves a plan to Photos, each file going in while the next one downloads. A RAW that Photos
    /// can't open goes to Files instead, as the starred RAWs do.
    func saveToPhotos(_ plan: SavePlan, willStart: (Int) -> Void = { _ in }) async -> SaveOutcome {
        let results = await transfer(plan.items, willStart: willStart) { file, item -> RawDestination in
            if item.quick {
                let date: Date? = item.image.date != .distantPast ? item.image.date : nil
                return .photos(geotagged: try await self.addToPhotos(fileAt: file, for: item.image, creationDate: date))
            }
            guard Self.rawExtensions.contains(item.image.fileExtension) else {
                return .photos(geotagged: try await self.addToPhotos(fileAt: file, for: item.image))
            }
            if let tagged = try? await self.addToPhotos(fileAt: file, for: item.image, move: false) {
                return .photos(geotagged: tagged)
            }
            try Self.saveToFiles(fileAt: file, name: item.image.name)
            return .files
        }
        var outcome = SaveOutcome()
        for (item, result) in zip(plan.items, results) {
            switch result {
            case .success(.photos(let tagged)):
                outcome.photos += 1
                if tagged { outcome.geotagged += 1 }
            case .success(.files), .success(.folder):
                outcome.files += 1
            case .failure(let error):
                debugLog("save \(item.image.name)\(item.quick ? " (quick)" : ""): \(error.localizedDescription)")
                outcome.failures.append(error)
            }
        }
        return outcome
    }

    /// What to say after a save: "Saved 12 quick copies to Photos." and what didn't make it.
    static func saveMessage(_ outcome: SaveOutcome, plan: SavePlan) -> String {
        let n = outcome.photos
        let what: String = switch plan.kind {
        case .quick: n == 1 ? "a quick copy" : "\(n) quick copies"
        case .jpeg: n == 1 ? "the full-size photo" : "\(n) full-size photos"
        case .raw: n == 1 ? "the RAW file" : "\(n) RAW files"
        }
        var parts: [String] = []
        if n > 0 { parts.append("\(what) to Photos\(outcome.geotagged > 0 ? (outcome.geotagged == n ? ", with locations" : " (\(outcome.geotagged) with locations)") : "")") }
        if outcome.files > 0 { parts.append("\(outcome.files) to Files ▸ Shutterlink ▸ RAW") }
        var message = parts.isEmpty ? "Nothing was saved." : "Saved " + parts.joined(separator: ", ") + "."
        if !outcome.failures.isEmpty { message += " \(outcome.failures.count) couldn't be downloaded." }
        if plan.left > 0, let note = plan.note { message += " " + note }
        return message
    }
}
