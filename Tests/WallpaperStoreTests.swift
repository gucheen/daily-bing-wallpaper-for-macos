import AppKit
import CoreImage
import Foundation

@main
struct WallpaperStoreTests {
    static func main() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        func date(_ day: Int, _ hour: Int) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour))!
        }
        func due(_ last: Date?, _ now: Date) -> Bool {
            WallpaperStore.refreshIsDue(lastRefresh: last, now: now, calendar: calendar)
        }
        precondition(due(nil, date(21, 8)))
        precondition(!due(date(20, 9), date(21, 8)))
        precondition(due(date(20, 9), date(21, 9)))
        precondition(due(date(21, 8), date(21, 9)))
        precondition(!due(date(21, 9), date(21, 18)))
        precondition(due(date(19, 9), date(21, 18)))

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let context = CIContext()
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        let source = CIImage(color: CIColor(red: 0.9, green: 0.8, blue: 0.7))
            .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 32))
        let data = context.pngRepresentation(of: source, format: .RGBA8, colorSpace: colorSpace)!
        let wallpaper = Wallpaper(fileName: "OHR.Test_ROW1234567890_UHD.png",
                                  url: URL(string: "https://www.bing.com/th?id=OHR.Test_ROW1234567890_UHD.png")!,
                                  date: "2026-09-21", region: "global", desc: "Test")
        let cached = try WallpaperStore.prepare(wallpaper, data: data, in: directory, now: date(21, 9))
        let savedOriginal = try Data(contentsOf: cached.imageURL(in: directory, dark: false))
        precondition(savedOriginal == data)
        precondition(cached.originalName.hasSuffix("-original.png"))
        let dark = CIImage(contentsOf: cached.imageURL(in: directory, dark: true))!
        precondition(dark.extent.size == source.extent.size)
        func pixel(_ image: CIImage) -> [UInt8] {
            var result = [UInt8](repeating: 0, count: 4)
            context.render(image, toBitmap: &result, rowBytes: 4,
                           bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: colorSpace)
            return result
        }
        let originalPixel = pixel(source)
        let darkPixel = pixel(dark)
        precondition((0..<3).allSatisfy { darkPixel[$0] < originalPixel[$0] && darkPixel[$0] > 0 })
        let restored = try JSONDecoder().decode(CachedWallpaper.self, from: JSONEncoder().encode(cached))
        precondition(restored.originalName == cached.originalName && restored.refreshedAt == cached.refreshedAt)
        precondition(!cached.originalName.contains("/"))
        do {
            _ = try WallpaperStore.prepare(wallpaper, data: Data("invalid".utf8), in: directory, now: Date())
            fatalError("Invalid image was accepted")
        } catch WallpaperError.invalidImage { }

        // Test Bing official archive JSON parsing (url truncation, urlbase fallback, title fallback, invalid cases)
        let parsedURL = try WallpaperStore.parseBingArchive(Data("""
            {"images":[{"enddate":"20260921","url":"/th?id=OHR.Sample_UHD.jpg&rf=LaDigue_UHD.jpg&pid=hp&w=3840&h=2160&rs=1&c=4","copyright":"Sample Desc (© Author)"}]}
            """.utf8))
        precondition(parsedURL.url.absoluteString == "https://www.bing.com/th?id=OHR.Sample_UHD.jpg")
        precondition(parsedURL.fileName == "OHR.Sample_UHD.jpg")
        precondition(parsedURL.date == "2026-09-21" && parsedURL.region == "global" && parsedURL.desc == "Sample Desc (© Author)")

        let parsedFallback = try WallpaperStore.parseBingArchive(Data("""
            {"images":[{"enddate":"20260922","urlbase":"/th?id=OHR.BaseOnly","title":"Fallback Title"}]}
            """.utf8))
        precondition(parsedFallback.url.absoluteString == "https://www.bing.com/th?id=OHR.BaseOnly_UHD.jpg")
        precondition(parsedFallback.fileName == "OHR.BaseOnly_UHD.jpg" && parsedFallback.desc == "Fallback Title")

        for invalidPayload in [
            #"{"images":[]}"#,
            #"{"images":[{"enddate":"20260921"}]}"#,
            #"{"images":[{"enddate":"20260921","url":"http://www.bing.com/th?id=insecure.jpg"}]}"#
        ] {
            do {
                _ = try WallpaperStore.parseBingArchive(Data(invalidPayload.utf8))
                fatalError("Invalid Bing metadata was accepted")
            } catch WallpaperError.invalidMetadata { }
        }

        func bingPayload(_ enddate: String, url: String = "/th?id=OHR.Test_ROW1234567890_UHD.png&rf=LaDigue_UHD.jpg&pid=hp&w=3840&h=2160",
                         copyright: String = "Updated") -> Data {
            let payload: [String: Any] = [
                "images": [[
                    "enddate": enddate,
                    "url": url,
                    "copyright": copyright
                ]]
            ]
            return try! JSONSerialization.data(withJSONObject: payload)
        }
        var requests: [URL] = []
        let evening = date(21, 18)
        func fetch(_ payload: Data, current: CachedWallpaper? = cached,
                   now: Date = evening, imageData: Data = data) async throws -> CachedWallpaper {
            requests = []
            return try await WallpaperStore.fetch(in: directory, current: current, now: now,
                                                 calendar: calendar) { url in
                requests.append(url)
                if url == WallpaperStore.bingArchiveURL {
                    return payload
                }
                return imageData
            }
        }
        for staleDate in ["20260920", "invalid", "20260931", "2026922"] {
            do {
                _ = try await fetch(bingPayload(staleDate))
                fatalError("Stale or invalid date was accepted")
            } catch WallpaperError.wallpaperNotUpdated { }
            precondition(requests.count == 1)
        }
        let unchanged = try await fetch(bingPayload("20260921"))
        precondition(requests.count == 1)
        precondition(unchanged.originalName == cached.originalName && unchanged.darkName == cached.darkName)
        precondition(unchanged.refreshedAt == date(21, 18) && unchanged.wallpaper.desc == "Updated")
        do {
            _ = try await fetch(bingPayload("20260922"), now: date(22, 9))
            fatalError("Changed date with old photo was accepted")
        } catch WallpaperError.wallpaperNotUpdated { }
        precondition(requests.count == 1)
        do {
            _ = try await fetch(bingPayload("20260922", url: "/th?id=OHR.New_UHD.png&rf=LaDigue_UHD.jpg"),
                                now: date(22, 9))
            fatalError("Changed URL with identical old image was accepted")
        } catch WallpaperError.wallpaperNotUpdated { }
        precondition(requests.count == 2)
        precondition(cached.refreshedAt == date(21, 9) && due(cached.refreshedAt, date(22, 9)))
        let newSource = CIImage(color: CIColor(red: 0.2, green: 0.5, blue: 0.8))
            .cropped(to: source.extent)
        let newData = context.pngRepresentation(of: newSource, format: .RGBA8, colorSpace: colorSpace)!
        let early = try await fetch(bingPayload("20260923", url: "/th?id=OHR.Early_UHD.png&rf=LaDigue_UHD.jpg"),
                                    imageData: newData)
        precondition(requests.count == 2 && early.originalName != cached.originalName)
        precondition(early.wallpaper.date == "2026-09-23" && early.refreshedAt == evening)
        for now in [evening, date(22, 9)] {
            let reused = try await fetch(bingPayload("20260923", url: "/th?id=OHR.Early_UHD.png&rf=LaDigue_UHD.jpg"),
                                         current: early, now: now, imageData: newData)
            precondition(requests.count == 1 && reused.originalName == early.originalName)
            precondition(reused.refreshedAt == now)
        }
        let earlyMoved = try await fetch(bingPayload("20260923", url: "/th?id=OHR.Moved_UHD.png&rf=LaDigue_UHD.jpg"),
                                         current: early, imageData: newData)
        precondition(requests.count == 2 && earlyMoved.originalName == early.originalName)
        for olderDate in ["20260921", "20260922"] {
            do {
                _ = try await fetch(bingPayload(olderDate), current: early)
                fatalError("Earlier wallpaper replaced a future wallpaper")
            } catch WallpaperError.wallpaperNotUpdated { }
            precondition(requests.count == 1)
        }
        let earlyFirst = try await fetch(bingPayload("20260923", url: "/th?id=OHR.Early_UHD.png&rf=LaDigue_UHD.jpg"),
                                         current: nil, imageData: newData)
        precondition(requests.count == 2 && earlyFirst.wallpaper.date == "2026-09-23")
        try FileManager.default.removeItem(at: early.imageURL(in: directory, dark: true))
        let earlyRepaired = try await fetch(bingPayload("20260923", url: "/th?id=OHR.Early_UHD.png&rf=LaDigue_UHD.jpg"),
                                            current: early, imageData: newData)
        precondition(requests.count == 2 && earlyRepaired.originalName != early.originalName)
        precondition(FileManager.default.fileExists(atPath: earlyRepaired.imageURL(in: directory, dark: true).path))
        let updated = try await fetch(bingPayload("20260922", url: "/th?id=OHR.New_UHD.png&rf=LaDigue_UHD.jpg"),
                                      now: date(22, 9), imageData: newData)
        precondition(requests.count == 2 && updated.originalName != cached.originalName)
        precondition(updated.wallpaper.date == "2026-09-22" && updated.refreshedAt == date(22, 9))
        let first = try await fetch(bingPayload("20260921"), current: nil)
        precondition(requests.count == 2 && first.wallpaper.date == "2026-09-21")
        let moved = try await fetch(bingPayload("20260921", url: "/th?id=OHR.Moved_UHD.png&rf=LaDigue_UHD.jpg"))
        precondition(requests.count == 2 && moved.originalName == cached.originalName)
        try FileManager.default.removeItem(at: cached.imageURL(in: directory, dark: true))
        let repaired = try await fetch(bingPayload("20260921"))
        precondition(requests.count == 2 && repaired.originalName != cached.originalName)
        precondition(FileManager.default.fileExists(atPath: repaired.imageURL(in: directory, dark: true).path))
        try testCacheCleanup()
        print("PASS: scheduling, rendering, cache, invalid image, bing archive parsing, date validation, photo comparison, cache repair, cache cleanup")
    }

    static func testCacheCleanup() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        func photo(_ age: Int, size: Int = 8, paired: Bool = true) throws -> [String] {
            let identifier = UUID().uuidString
            let names = ["\(identifier)-original.png"] + (paired ? ["\(identifier)-dark.jpg"] : [])
            for name in names {
                let url = directory.appendingPathComponent(name)
                try Data(repeating: 1, count: size).write(to: url)
                try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(age))],
                                          ofItemAtPath: url.path)
            }
            return names
        }
        func exists(_ names: [String]) -> Bool {
            names.allSatisfy { manager.fileExists(atPath: directory.appendingPathComponent($0).path) }
        }
        func missing(_ names: [String]) -> Bool {
            names.allSatisfy { !manager.fileExists(atPath: directory.appendingPathComponent($0).path) }
        }
        let manifest = directory.appendingPathComponent("current.json")
        let manifestData = Data("manifest".utf8)
        try manifestData.write(to: manifest)
        let unrelated = directory.appendingPathComponent("personal-original.jpg")
        try manifestData.write(to: unrelated)
        let lock = directory.appendingPathComponent("application.lock")
        try manifestData.write(to: lock)
        let subdirectory = directory.appendingPathComponent("\(UUID().uuidString)-original.jpg")
        try manager.createDirectory(at: subdirectory, withIntermediateDirectories: true)
        let symbolicLink = directory.appendingPathComponent("\(UUID().uuidString)-dark.jpg")
        try manager.createSymbolicLink(at: symbolicLink, withDestinationURL: unrelated)

        let protected = try photo(0)
        let oldest = try photo(1)
        var recent: [[String]] = []
        for age in 2...30 { recent.append(try photo(age)) }
        try WallpaperStore.cleanCache(in: directory, protecting: [protected[1]])
        precondition(exists(protected) && missing(oldest) && recent.allSatisfy(exists))

        try WallpaperStore.cleanCache(in: directory, protecting: Set(protected), maximumBytes: 32)
        precondition(exists(protected) && exists(recent.last!))
        precondition(recent.dropLast().allSatisfy(missing))
        let orphan = try photo(2, paired: false)
        try WallpaperStore.cleanCache(in: directory, protecting: Set(protected), maximumPhotos: 2)
        precondition(missing(orphan) && exists(recent.last!))

        try WallpaperStore.cleanCache(in: directory, protecting: [protected[0]], maximumPhotos: 0,
                                     maximumBytes: 0)
        precondition(exists(protected) && missing(recent.last!))
        let savedManifest = try Data(contentsOf: manifest)
        precondition(savedManifest == manifestData)
        precondition(exists([unrelated.lastPathComponent, lock.lastPathComponent,
                             subdirectory.lastPathComponent, symbolicLink.lastPathComponent]))
        try WallpaperStore.cleanCache(in: directory, protecting: [], maximumPhotos: 0, maximumBytes: 0)
        precondition(missing(protected))
        try WallpaperStore.cleanCache(in: directory, protecting: [])
    }
}
