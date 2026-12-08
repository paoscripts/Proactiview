import Foundation

enum CallPhoto {
    struct Result: Sendable {
        let fileName: String
        let location: String
    }

    static func save(_ jpeg: Data) async throws -> Result {
        let name = "Proactiview-\(fileTimestamp())-\(UUID().uuidString.prefix(8)).jpg"
        #if os(iOS)
        return try await saveToPhotoLibrary(jpeg, fileName: name)
        #else
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        let directory = pictures.appendingPathComponent("Proactiview", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try jpeg.write(to: directory.appendingPathComponent(name), options: [.atomic])
        return Result(fileName: name, location: "Pictures/Proactiview")
        #endif
    }

    private static func fileTimestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: Date())
    }
}

#if os(iOS)
import Photos

private extension CallPhoto {
    static func saveToPhotoLibrary(_ jpeg: Data, fileName: String) async throws -> Result {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw CallPhotoError.permissionDenied }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = fileName
            request.addResource(with: .photo, data: jpeg, options: options)
        }
        return Result(fileName: fileName, location: "Photos")
    }
}
#endif

enum CallPhotoError: LocalizedError {
    case unavailable
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .unavailable: L("call.photo_failed")
        case .permissionDenied: L("call.photo_permission")
        }
    }
}
