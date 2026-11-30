import Foundation

/// A bundled pet's sprite sheet as desktop's reader hands it to the chat
/// stage (`pet-sprites.json`, wave 4s; desktop `electron/matrix/pet-assets.ts:31`
/// `readMatrixBundledPet`), and the drawing rules desktop's stage and canvas
/// apply to it (`src/matrix/pet/stage.tsx:129-130,270-283,676-709`,
/// `src/components/pet/pet-sprite-canvas.tsx:76-106,219-276`,
/// `src/matrix/pet/hit-box.ts`). Pure geometry: the host decodes the pixels.
public struct PetSprite: Equatable, Sendable {
    public struct Box: Equatable, Sendable {
        public var x, y, width, height: Double
        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }
    }

    public let slug: String
    public let displayName: String
    /// The sheet inside the design export, and its digest.
    public let resource: String
    public let sha256: String
    public let sheetWidth, sheetHeight: Int
    public let frameWidth, frameHeight: Int
    public let framesPerState: Int
    public let framesByRow: [String: Int]
    public let framesByState: [String: Int]
    public let loopMs: Double
    /// The pet's own size multiplier (not the person's scale).
    public let size: Double
    public let naturalHeight: Double?
    /// Row order in the sheet.
    public let stateRows: [String]
    /// Where her feet are in a cell, in cell pixels.
    public let footY: Double
    public let bounds: [String: Box]
    public let locomotion: PetStageTuning.Locomotion?

    /// One cell to draw: a row of the sheet, how many real frames it has,
    /// and whether it is mirrored.
    public struct Paint: Equatable, Sendable {
        public var row: Int
        public var frames: Int
        public var mirrored: Bool
        public init(row: Int, frames: Int, mirrored: Bool) {
            self.row = row
            self.frames = frames
            self.mirrored = mirrored
        }
    }

    // MARK: Size (`profile.ts:58`, `lane.ts:72`)

    /// The chat stage's cell size (`stageSize(frame, sprite, 'window')`) for
    /// the account's binding `scale`: a pet with a size class keeps its
    /// natural standing height; others use the roam size around 96 pt.
    public func stageSize(scale: Double?, tuning: PetStageTuning) -> (width: Double, height: Double) {
        let w = Double(frameWidth), h = Double(frameHeight)
        let personal = scale ?? tuning.drawDefaultScale
        let drawScale = personal * size
        func roam() -> (width: Double, height: Double) {
            let natural = h * drawScale
            guard natural > 0 else { return (0, 0) }
            let height = min(tuning.roam.maxHeight,
                             tuning.roam.defaultHeight * pow(natural / tuning.roam.referenceHeight, tuning.roam.sizeExponent))
            let zoom = height / natural
            return ((w * drawScale * zoom).rounded(), (h * drawScale * zoom).rounded())
        }
        guard let naturalHeight else { return roam() }
        guard personal > 0, w > 0, h > 0, drawScale > 0 else { return (0, 0) }
        guard naturalHeight.isFinite, naturalHeight >= 40, naturalHeight <= 300 else { return roam() }
        let opaque = bounds["idle"]?.height ?? h * tuning.stage.referenceOpaqueRatio
        guard opaque > 0, opaque.isFinite else { return roam() }
        let cell = naturalHeight * pow(personal, 0.4) * tuning.stage.referenceOpaqueRatio * h / opaque
        let height = min(tuning.stage.windowMaxHeight, max(40, cell))
        return ((w * height / h).rounded(), height.rounded())
    }

    /// Her feet below the cell's top, for a cell `height` points tall (`stage.tsx:130`).
    public func footY(height: Double) -> Double {
        height * footY / Double(frameHeight)
    }

    /// The tallest standing silhouette above her feet, in points: the room the
    /// lane keeps for her. A jump draws above it.
    public func standingHeight(height: Double) -> Double {
        let tops = bounds.filter { $0.key != "jumping" && !$0.key.hasPrefix("look-") }.map(\.value.y)
        let top = tops.min() ?? 0
        return max(1, (footY - top)) * height / Double(frameHeight)
    }

    // MARK: Rows (`pet-sprite-canvas.tsx`)

    private func rowIndex(_ pose: PetStageEngine.Pose, tuning: PetStageTuning) -> Int {
        for key in tuning.aliases[pose, default: [pose.rawValue]] {
            if let index = stateRows.firstIndex(of: key) { return index }
        }
        return tuning.fallbacks[pose].map { rowIndex($0, tuning: tuning) } ?? 0
    }

    /// The cell desktop's stage paints for a pose. A walk (`direction` ±1,
    /// on screen) draws `running-right` / `running-left` facing their way,
    /// mirroring the other one or `running` when a sheet lacks it
    /// (`roamWalkRow`). A standing pose mirrors when she faces right
    /// (`intent.mirror`; desktop's sheets face left).
    public func paint(pose: PetStageEngine.Pose, direction: Int, mirror: Bool, tuning: PetStageTuning) -> Paint {
        if direction != 0 {
            let right = stateRows.contains("running-right"), left = stateRows.contains("running-left")
            let (name, mirrored): (String?, Bool) = direction > 0
                ? (right ? ("running-right", false) : left ? ("running-left", true) : (nil, true))
                : (left ? ("running-left", false) : right ? ("running-right", true) : (nil, false))
            if let name, let row = stateRows.firstIndex(of: name) {
                let frames = framesByRow[name] ?? framesByState[PetStageEngine.Pose.run.rawValue] ?? framesPerState
                return Paint(row: row, frames: max(1, frames), mirrored: mirrored)
            }
            return stateCell(.run, mirrored: mirrored, tuning: tuning)
        }
        return stateCell(pose, mirrored: mirror, tuning: tuning)
    }

    private func stateCell(_ pose: PetStageEngine.Pose, mirrored: Bool, tuning: PetStageTuning) -> Paint {
        let real = framesByState[pose.rawValue] ?? framesPerState
        if real > 0 { return Paint(row: rowIndex(pose, tuning: tuning), frames: real, mirrored: mirrored) }
        return Paint(row: rowIndex(.idle, tuning: tuning), frames: max(1, framesByState["idle"] ?? framesPerState),
                     mirrored: mirrored)
    }

    /// One frame's step: the row keeps desktop's loop whatever its count
    /// (`pet-sprite-canvas.tsx:263`). The chat stage plays at tempo 1.
    public func stepMs(frames: Int) -> Double {
        max(16, loopMs / Double(max(1, frames)))
    }

    /// Her touch area in the cell, in cell pixels: the painted pose's
    /// opaque box, mirrored with her (`hit-box.ts:4`).
    public func hitBox(pose: PetStageEngine.Pose, mirrored: Bool) -> Box {
        let alias: [PetStageEngine.Pose: String] = [.wave: "waving", .run: "running", .jump: "jumping"]
        let area = bounds[pose.rawValue] ?? alias[pose].flatMap { bounds[$0] } ?? bounds["idle"]
            ?? Box(x: 0, y: 0, width: Double(frameWidth), height: Double(frameHeight))
        return Box(x: mirrored ? Double(frameWidth) - area.x - area.width : area.x, y: area.y,
                   width: area.width, height: area.height)
    }

    /// Desktop holds the cell on its first frame when nothing moves
    /// (`stage.tsx:272`): still, away or hidden, or resting idle, or a pose
    /// with no wake (asleep) while no work runs.
    public static func paused(_ state: PetStageEngine.State, signals: PetStageEngine.Signals) -> Bool {
        signals.away || signals.reducedMotion || !state.visible
            || (signals.work == .idle && (state.intent.pose == .idle || state.wakeAt == nil))
    }
}

/// `pet-sprites.json`: one item per bundled pet, keyed `pet/<slug>`.
public struct PetSpriteCatalog: Equatable, Sendable {
    public let items: [String: PetSprite]

    public enum CatalogError: Error, Equatable { case invalid(String) }

    public static func decode(_ data: Data) throws -> Self {
        let wire = try JSONDecoder().decode(Wire.self, from: data)
        guard wire.schemaVersion == 1, !wire.items.isEmpty, wire.items.count <= 64 else {
            throw CatalogError.invalid("catalog")
        }
        var items = [String: PetSprite]()
        for (id, item) in wire.items {
            items[id] = try item.sprite(id: id)
        }
        return PetSpriteCatalog(items: items)
    }

    private struct Wire: Decodable {
        let schemaVersion: Int
        let items: [String: Item]
    }

    private struct Item: Decodable {
        struct Anchor: Decodable { let footY: Double }
        struct Sheet: Decodable { let width, height: Int }
        struct SizeClass: Decodable { let naturalHeightPt: Double }
        struct Box: Decodable { let x, y, width, height: Double }

        let slug, displayName, resource, sha256: String
        let sheet: Sheet
        let frameW, frameH, framesPerState: Int
        let framesByRow, framesByState: [String: Int]
        let loopMs, size: Double
        let sizeClass: SizeClass?
        let stateRows: [String]
        let anchor: Anchor
        let bounds: [String: Box]
        let locomotion: String?

        func sprite(id: String) throws -> PetSprite {
            let digest = sha256.count == 64 && sha256.unicodeScalars.allSatisfy {
                (48...57).contains($0.value) || (97...102).contains($0.value)
            }
            let widest = framesByRow.values.max() ?? framesPerState
            guard id == "pet/\(slug)", digest, resource == "pets/\(slug)/spritesheet.webp",
                  frameW > 0, frameH > 0, framesPerState > 0, loopMs > 0, size > 0,
                  !stateRows.isEmpty, Set(stateRows).count == stateRows.count,
                  sheet.width >= frameW * widest, sheet.height >= frameH * stateRows.count,
                  framesByRow.values.allSatisfy({ $0 >= 0 && $0 * frameW <= sheet.width }),
                  anchor.footY > 0, anchor.footY <= Double(frameH) else {
                throw CatalogError.invalid(id)
            }
            return PetSprite(
                slug: slug, displayName: displayName, resource: resource, sha256: sha256,
                sheetWidth: sheet.width, sheetHeight: sheet.height, frameWidth: frameW, frameHeight: frameH,
                framesPerState: framesPerState, framesByRow: framesByRow, framesByState: framesByState,
                loopMs: loopMs, size: size, naturalHeight: sizeClass?.naturalHeightPt, stateRows: stateRows,
                footY: anchor.footY,
                bounds: bounds.mapValues { PetSprite.Box(x: $0.x, y: $0.y, width: $0.width, height: $0.height) },
                locomotion: locomotion.flatMap(PetStageTuning.Locomotion.init(rawValue:)))
        }
    }
}
