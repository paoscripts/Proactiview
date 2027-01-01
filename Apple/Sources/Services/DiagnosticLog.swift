import Foundation

/// Do dziennika trafiają wyłącznie kody zdarzeń i czas. Błędy z sieci mogą zawierać dane użytkownika.
enum DiagnosticEvent: String, Sendable {
    case appStart, gemini4Live, geminiLive1, geminiLiveDuplex1, gptLive12
    case connectedMs, firstAudioAfterConnectMs, reconnecting, switchModel, automaticSwitch
    case callEnd, interrupted, phonePause, phoneResume, microphoneStreaming, microphoneOn, microphoneOff
    case tabPause, tabResume
    case cameraReady, cameraOff, cameraFront, cameraBack, screenOn, screenOff, audioDropped, videoDropped
    case keyError, apiError, quotaError, networkError, timeout, invalidResponse, disconnected
    case microphoneError, cameraError, screenError, audioError, historyError, otherError
    case historyReadDenied, historyReadRecovered, historyWriteDeferred, historyWriteError, historyWriteRecovered
    case voiceCatalog, voiceCacheHit, voiceCacheMiss, voiceFallback, voicePlayback, voiceError
    case echoSettingOn = "ECHO_SETTING_ON", echoSettingOff = "ECHO_SETTING_OFF"
    case echoCallOn = "ECHO_CALL_ON", echoCallOff = "ECHO_CALL_OFF"
    case echoBypassDuplex = "ECHO_BYPASS_DUPLEX", echoWebRTC = "ECHO_WEBRTC"
    case echoBlockStart = "ECHO_BLOCK_START", echoBlockEnd = "ECHO_BLOCK_END"
    case searchOn = "CALL_SEARCH_ON", searchOff = "CALL_SEARCH_OFF"

    static func failure(_ error: Error) -> Self {
        if let network = error as? URLError { return network.code == .timedOut ? .timeout : .networkError }
        guard let live = error as? GeminiLiveError else { return .otherError }
        if live.isQuotaOrBillingError { return .quotaError }
        switch live {
        case .missingAPIKey: return .keyError
        case .service(let code, _, _), .openAiService(let code, _):
            return code == 401 || code == 403 ? .keyError : .apiError
        case .invalidResponse, .openAiInvalidResponse: return .invalidResponse
        case .disconnected, .openAiDisconnected: return .disconnected
        }
    }

    var timed: Bool { self == .connectedMs || self == .firstAudioAfterConnectMs }
}

struct EchoMonitor {
    private var blocked = false

    mutating func transition(blocked: Bool) -> DiagnosticEvent? {
        guard self.blocked != blocked else { return nil }
        self.blocked = blocked
        return blocked ? .echoBlockStart : .echoBlockEnd
    }
}

/// Raport powstaje wyłącznie ze znanych opcji. Do kolejki nie przekazujemy całych ustawień.
struct DiagnosticSettings: Sendable {
    fileprivate let header: Data

    init(_ settings: AppSettings) {
        func yes(_ on: Bool) -> String { on ? "tak" : "nie" }
        let models = AppSettings.normalizedOrder(settings.modelOrder).map {
            switch $0 {
            case "openai": "GPT Live"
            case "duplex": "Duplex"
            case "live": "Gemini Live 1"
            default: "Gemini"
            }
        }.joined(separator: ", ")
        let shared = settings.duplexUseGemini
        let duplex = shared ? settings.allowGoogleSearch : settings.allowDuplexSearch
        var lines = [
            "Ustawienia w chwili zgłoszenia",
            "Dodatkowa ochrona przed echem – " + (settings.echoProtection ? "włączona" : "wyłączona"),
            "Kolejność modeli – " + models,
            "Wyszukiwanie – Gemini \(yes(settings.allowGoogleSearch)), GPT Live \(yes(settings.allowOpenAiSearch)), Duplex \(yes(duplex))"
                + (shared ? " (jak Gemini)" : "")
        ]
        #if os(iOS)
        let level = switch settings.shakeSensitivity {
        case 0: "niska czułość"
        case 2: "wysoka czułość"
        default: "standardowa czułość"
        }
        lines.append("Potrząsanie – " + (settings.shakeEnabled ? level : "wyłączone"))
        #endif
        lines.append("Wspólna lista czynności i menu – " + yes(settings.callControlListsLinked))
        lines.append("Opisowe nazwy zdjęć – \(yes(settings.friendlyCaptureNames)), data i godzina – \(yes(settings.captureNameDateTime))")
        header = Data((lines.joined(separator: "\n") + "\n\n").utf8)
    }
}

/// Kolejka obsługuje także eksport, więc odczyt uwzględnia wszystkie wcześniejsze wpisy.
final class DiagnosticLog: @unchecked Sendable {
    static let directory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Proactiview", isDirectory: true)
    static let shared = DiagnosticLog(file: directory.appendingPathComponent("events.log"))
    static let retention: TimeInterval = 24 * 60 * 60
    static let maxBytes = 1_000_000

    private let file: URL
    private let limit: Int
    private let queue = DispatchQueue(label: "pl.proactivelive.diagnostics", qos: .utility)
    private let formatter = ISO8601DateFormatter()
    private let fractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private struct Entry {
        let date: Date
        let day: String
        let row: String
    }
    private var entries = [Entry]()
    private var bytes = 0
    private var loaded = false

    init(file: URL, limit: Int = DiagnosticLog.maxBytes) {
        self.file = file
        self.limit = limit
    }

    func record(_ event: DiagnosticEvent, elapsed: TimeInterval = 0, at date: Date = Date()) {
        queue.async {
            do {
                if event == .appStart {
                    // Dawne dzienniki deweloperskie były oddzielnymi, nieograniczonymi plikami.
                    let directory = self.file.deletingLastPathComponent()
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent("voice-preview-diagnostic.log"))
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent("Proactiview.txt"))
                    try? FileManager.default.removeItem(at: directory.deletingLastPathComponent()
                        .appendingPathComponent("proactiview-audio-diagnostic.log"))
                }
                let milliseconds = Int(min(max(elapsed, 0), Self.retention) * 1_000)
                try self.update(event, milliseconds, at: date)
            } catch {
                self.loaded = false
            }
        }
    }

    func report(at date: Date = Date(), settings: DiagnosticSettings? = nil) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    try self.update(nil, 0, at: date)
                    continuation.resume(returning: self.data(header: settings?.header ?? Data()))
                } catch {
                    self.loaded = false
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func data(header: Data = Data()) -> Data {
        var result = header.count <= limit ? header : Data()
        var size = bytes
        var first = 0
        while size + result.count > limit && first < entries.count {
            size -= removalSize(at: first)
            first += 1
        }
        result.reserveCapacity(result.count + size)
        var day = ""
        for entry in entries.dropFirst(first) {
            if entry.day != day {
                day = entry.day
                result.append(contentsOf: day.utf8)
            }
            result.append(contentsOf: entry.row.utf8)
        }
        return result
    }

    private func removalSize(at index: Int) -> Int {
        let entry = entries[index]
        let endsDay = index + 1 == entries.count || entries[index + 1].day != entry.day
        return entry.row.utf8.count + (endsDay ? entry.day.utf8.count : 0)
    }

    private func entry(_ date: Date, _ event: DiagnosticEvent, _ duration: Int) -> Entry {
        let stamp = formatter.string(from: date)
        let row = String(stamp.dropFirst(11).dropLast()) + " " + event.rawValue + (event.timed ? " \(duration)" : "") + "\n"
        return Entry(date: date, day: String(stamp.prefix(10)) + " UTC\n", row: row)
    }

    private func append(_ item: Entry) {
        if entries.last?.day != item.day { bytes += item.day.utf8.count }
        entries.append(item)
        bytes += item.row.utf8.count
    }

    private func load(at now: Date) throws {
        entries.removeAll(keepingCapacity: true)
        bytes = 0
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: file.path) {
            let input = try Data(contentsOf: file, options: .mappedIfSafe)
            var tail = input.suffix(limit)
            var day = ""
            if input.count > limit, let newline = tail.firstIndex(of: 0x0A) {
                // Po odcięciu początku pliku zachowaj datę pierwszego pełnego wpisu.
                let start = newline + 1
                tail = input[start...]
                if let marker = input.range(of: Data(" UTC\n".utf8), options: .backwards, in: 0..<start) {
                    let index = marker.lowerBound - 10
                    if index == 0 || (index > 0 && input[index - 1] == 0x0A) {
                        day = String(decoding: input[index..<marker.lowerBound], as: UTF8.self)
                    }
                }
            }
            for raw in String(decoding: tail, as: UTF8.self).split(separator: "\n") {
                if raw.hasSuffix(" UTC") {
                    day = raw.utf8.count == 14 ? String(raw.prefix(10)) : ""
                    continue
                }
                let fields = raw.split(separator: " ")
                guard fields.count == 2 || fields.count == 3 else { continue }
                let legacy = fields[0].hasSuffix("Z")
                let stamp = legacy ? String(fields[0]) : "\(day)T\(fields[0])Z"
                let reader = stamp.contains(".") ? fractionalFormatter : formatter
                guard let date = reader.date(from: stamp), reader.string(from: date) == stamp,
                      date >= (entries.last?.date ?? .distantPast),
                      date <= now, now.timeIntervalSince(date) < Self.retention,
                      let event = DiagnosticEvent(rawValue: String(fields[1])) else { continue }
                let duration = fields.count == 3 ? Int(fields[2]) ?? -1 : 0
                guard (0...86_400_000).contains(duration) else { continue }
                let item = entry(date, event, duration)
                let expected = String(fields[0]) + item.row.drop(while: { $0 != " " })
                guard expected.dropLast() == raw else { continue }
                append(item)
            }
        }
        loaded = true
    }

    private func update(_ event: DiagnosticEvent?, _ milliseconds: Int, at now: Date) throws {
        var rewrite = !loaded || (entries.last?.date ?? .distantPast) > now
        if rewrite { try load(at: now) }
        var row: String?
        if let event {
            let item = entry(now, event, milliseconds)
            row = entries.last?.day == item.day ? item.row : item.day + item.row
            append(item)
        }
        var expired = 0
        for item in entries {
            guard bytes > limit || now.timeIntervalSince(item.date) >= Self.retention else { break }
            bytes -= removalSize(at: expired)
            expired += 1
        }
        if expired > 0 {
            entries.removeFirst(expired)
            rewrite = true
        }
        if rewrite || !FileManager.default.fileExists(atPath: file.path) {
            try data().write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } else if let row {
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            try output.seekToEnd()
            try output.write(contentsOf: Data(row.utf8))
        }
    }
}
