import Foundation

public struct AgentScreenFrame: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// Top-down, tightly packed rows of RGBX (8 bits per component).
    public let pixels: Data

    /// Already decoded RGBX rows. Public for the UI fixtures' synthetic source;
    /// the decoder and the page both expect `pixels.count == width * height * 4`.
    public init(width: Int, height: Int, pixels: Data) {
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

public enum AgentScreenInput: Sendable {
    /// RFB button bit mask and framebuffer coordinates.
    case pointer(x: UInt16, y: UInt16, buttons: UInt8)
    /// X11 keysym. A caller sends both press and release.
    case key(keysym: UInt32, down: Bool)

    var bytes: Data {
        var value: Data
        switch self {
        case let .pointer(x, y, buttons):
            value = Data([5, buttons])
            value.appendNetwork(x)
            value.appendNetwork(y)
        case let .key(keysym, down):
            value = Data([4, down ? 1 : 0, 0, 0])
            value.appendNetwork(keysym)
        }
        return value
    }
}

protocol AgentScreenRFBWire: Sendable {
    func receiveBytes() async throws -> Data
    func sendBytes(_ data: Data) async throws
}

/// The managed gateway offers RFB 3.8 after its own authentication. Request
/// only the RFC's mandatory Raw encoding and the DesktopSize extension.
actor AgentScreenRFB {
    private let wire: any AgentScreenRFBWire
    private var chunk = Data()
    private var offset = 0
    private var width = 0
    private var height = 0
    private var pixels = Data()
    private var needsHandshake = true

    init(wire: any AgentScreenRFBWire) { self.wire = wire }

    func connect() async throws {
        if needsHandshake {
            try await handshake()
            needsHandshake = false
        }
    }

    func nextFrame() async throws -> AgentScreenFrame {
        try await connect()
        while true {
            try Task.checkCancellation()
            let type = try await read(1).first
            switch type {
            case 0:
                let resized = try await update()
                try await requestFrame(incremental: !resized)
                return AgentScreenFrame(width: width, height: height, pixels: pixels)
            case 2:
                break // Bell
            case 3:
                // The server clipboard stays on the agent. Drain, never expose it.
                let length = Int(try await read(7).network32(at: 3))
                guard length <= 65_536 else { throw AgentScreenFailure.unavailable }
                _ = try await read(length)
            default:
                throw AgentScreenFailure.unavailable
            }
        }
    }

    private func handshake() async throws {
        let version = Data("RFB 003.008\n".utf8)
        guard try await read(12) == version else { throw AgentScreenFailure.unavailable }
        try await wire.sendBytes(version)
        let count = Int(try await read(1).first ?? 0)
        guard count > 0, try await read(count).contains(1) else { throw AgentScreenFailure.unavailable }
        try await wire.sendBytes(Data([1])) // None, after authenticated redeem
        guard try await read(4).network32(at: 0) == 0 else { throw AgentScreenFailure.forbidden }
        try await wire.sendBytes(Data([1])) // Shared viewer
        let initHeader = try await read(24)
        try resize(width: initHeader.network16(at: 0), height: initHeader.network16(at: 2))
        let nameLength = Int(initHeader.network32(at: 20))
        guard nameLength <= 4096 else { throw AgentScreenFailure.unavailable }
        _ = try await read(nameLength)

        // 32 bits per pixel, 24 bits of little-endian true color, R/G/B shifts 0/8/16.
        try await wire.sendBytes(Data([0, 0, 0, 0, 32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 0, 8, 16, 0, 0, 0]))
        // SetEncodings: Raw (0), DesktopSize (-223).
        try await wire.sendBytes(Data([2, 0, 0, 2, 0, 0, 0, 0, 255, 255, 255, 33]))
        try await requestFrame(incremental: false)
    }

    private func resize(width: Int, height: Int) throws {
        guard (1...4096).contains(width), (1...4096).contains(height),
              width * height <= 4_194_304 else { throw AgentScreenFailure.unavailable }
        self.width = width
        self.height = height
        pixels = Data(count: width * height * 4)
    }

    private func update() async throws -> Bool {
        let count = try await read(3).network16(at: 1)
        guard count <= 4096 else { throw AgentScreenFailure.unavailable }
        var bytesRemaining = pixels.count * 2
        for index in 0..<count {
            let header = try await read(12)
            let x = header.network16(at: 0)
            let y = header.network16(at: 2)
            let w = header.network16(at: 4)
            let h = header.network16(at: 6)
            let encoding = Int32(bitPattern: header.network32(at: 8))
            if encoding == -223, index == count - 1 {
                try resize(width: w, height: h)
                return true
            }
            guard encoding == 0, w > 0, h > 0, x + w <= width, y + h <= height,
                  w * h * 4 <= bytesRemaining else { throw AgentScreenFailure.unavailable }
            bytesRemaining -= w * h * 4
            let rowBytes = w * 4
            let rectangle = try await read(rowBytes * h)
            for row in 0..<h {
                let destination = ((y + row) * width + x) * 4
                pixels.replaceSubrange(destination..<(destination + rowBytes),
                                       with: rectangle[(row * rowBytes)..<((row + 1) * rowBytes)])
            }
        }
        return false
    }

    private func requestFrame(incremental: Bool) async throws {
        var request = Data([3, incremental ? 1 : 0, 0, 0, 0, 0])
        request.appendNetwork(UInt16(width))
        request.appendNetwork(UInt16(height))
        try await wire.sendBytes(request)
    }

    /// A WebSocket binary message can split or coalesce RFB messages.
    private func read(_ length: Int) async throws -> Data {
        var bytes = Data(capacity: length)
        while bytes.count < length {
            if offset == chunk.count {
                try Task.checkCancellation()
                chunk = try await wire.receiveBytes()
                offset = 0
                guard !chunk.isEmpty, chunk.count <= 256 * 1024 else {
                    throw AgentScreenFailure.unavailable
                }
            }
            let count = min(length - bytes.count, chunk.count - offset)
            let from = chunk.startIndex + offset
            bytes.append(contentsOf: chunk[from..<(from + count)])
            offset += count
        }
        return bytes
    }
}

private extension Data {
    mutating func appendNetwork<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    func network16(at offset: Int) -> Int {
        let index = startIndex + offset
        return (Int(self[index]) << 8) | Int(self[index + 1])
    }

    func network32(at offset: Int) -> UInt32 {
        let index = startIndex + offset
        return self[index..<(index + 4)].reduce(0) { ($0 << 8) | UInt32($1) }
    }
}
