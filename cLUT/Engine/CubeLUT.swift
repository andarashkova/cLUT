import Foundation

nonisolated struct CubeLUT {
    let size: Int
    let data: NSData

    enum LoadError: Error {
        case notFound(String)
        case badFormat(String)
    }

    static func load(slug: String) throws -> CubeLUT {
        guard let url = Bundle.main.url(forResource: slug, withExtension: "cube") else {
            throw LoadError.notFound(slug)
        }
        let text = try String(contentsOf: url, encoding: .utf8)

        var size = 0
        var values: [Float] = []
        values.reserveCapacity(33 * 33 * 33 * 4)

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("TITLE") || line.hasPrefix("DOMAIN_") {
                continue
            }
            if line.hasPrefix("LUT_3D_SIZE") {
                size = Int(line.split(separator: " ").last ?? "") ?? 0
                continue
            }
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 3,
                  let r = Float(parts[0]), let g = Float(parts[1]), let b = Float(parts[2]) else {
                throw LoadError.badFormat("\(slug): \(line)")
            }
            values.append(contentsOf: [r, g, b, 1])
        }

        guard size > 1, values.count == size * size * size * 4 else {
            throw LoadError.badFormat("\(slug): size \(size), \(values.count / 4) entries")
        }
        let data = values.withUnsafeBufferPointer {
            NSData(bytes: $0.baseAddress, length: $0.count * MemoryLayout<Float>.size)
        }
        return CubeLUT(size: size, data: data)
    }
}
