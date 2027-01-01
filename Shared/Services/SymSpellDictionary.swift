import Foundation

/// Memory-mapped reader for the bundled `symspell_en_25k.txt` frequency list (MIT, Wolf Garbe).
enum SymSpellDictionary {
    static func forEachEntry(_ body: (UnsafeBufferPointer<UInt8>, UInt64) -> Void) {
        let url: URL?
        if let bundled = Bundle.main.url(forResource: "symspell_en_25k", withExtension: "txt") {
            url = bundled
        } else {
            #if DEBUG || !os(iOS)
            url = [
                URL(fileURLWithPath: "Shared/Resources/symspell_en_25k.txt"),
                URL(fileURLWithPath: "symspell_en_25k.txt"),
                URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("symspell_en_25k.txt")
            ].first(where: { FileManager.default.fileExists(atPath: $0.path) })
            #else
            url = nil
            #endif
        }
        guard let url,
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return }
        data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let total = rawBuf.count
            // Skip optional UTF-8 BOM.
            var pos = (total >= 3 && base[0] == 0xEF && base[1] == 0xBB && base[2] == 0xBF) ? 3 : 0

            while pos < total {
                while pos < total && (base[pos] == 0x0A || base[pos] == 0x0D) { pos += 1 }
                if pos >= total { break }

                let wordStart = pos
                while pos < total && base[pos] != 0x20 && base[pos] != 0x0A && base[pos] != 0x0D { pos += 1 }
                let wordEnd = pos

                while pos < total && base[pos] == 0x20 { pos += 1 }
                var freq: UInt64 = 0
                var hasDigit = false
                while pos < total && base[pos] >= 0x30 && base[pos] <= 0x39 {
                    hasDigit = true
                    freq = freq &* 10 &+ UInt64(base[pos] - 0x30)
                    pos += 1
                }
                while pos < total && base[pos] != 0x0A && base[pos] != 0x0D { pos += 1 }

                let wLen = wordEnd - wordStart
                guard wLen > 0, hasDigit else { continue }
                body(UnsafeBufferPointer(start: base + wordStart, count: wLen), freq)
            }
        }
    }
}
