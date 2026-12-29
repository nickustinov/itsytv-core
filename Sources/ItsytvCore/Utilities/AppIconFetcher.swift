import Foundation
import os.log

private let log = CoreLog(category: "AppIcons")

/// Fetches tvOS app icon image data from the iTunes Lookup API.
/// Platform-agnostic – returns raw Data that callers convert to NSImage/UIImage.
public enum AppIconFetcher {

    /// SF Symbols for Apple's built-in tvOS apps, which the App Store doesn't list under these IDs.
    public static let builtInSymbols: [String: String] = [
        "com.apple.TVAppStore": "bag",
        "com.apple.Arcade": "gamecontroller.fill",
        "com.apple.TVHomeSharing": "rectangle.inset.filled.on.rectangle",
        "com.apple.TVMovies": "film",
        "com.apple.TVMusic": "music.note",
        "com.apple.TVPhotos": "photo.fill",
        "com.apple.TVSearch": "magnifyingglass",
        "com.apple.TVSettings": "gearshape.fill",
        "com.apple.TVWatchList": "tv.fill",
        "com.apple.TVShows": "tv",
        "com.apple.Sing": "music.mic",
        "com.apple.facetime": "video.fill",
        "com.apple.Fitness": "figure.run",
        "com.apple.podcasts": "antenna.radiowaves.left.and.right",
    ]

    /// Built-in apps whose icon is on the App Store after all, under another ID.
    private static let builtInAppStoreIDs = ["com.apple.TVWatchList": "com.apple.tv"]

    /// The ID to look an app's icon up under on the App Store, nil for one without an icon there.
    public static func appStoreID(for bundleID: String) -> String? {
        builtInAppStoreIDs[bundleID] ?? (builtInSymbols[bundleID] == nil ? bundleID : nil)
    }

    /// Fetch icon image data for a bundle ID, trying tvSoftware, software, then name search.
    /// Calls completion on main queue with Data on success, nil on failure.
    public static func fetchIconData(
        bundleID: String,
        name: String,
        completion: @escaping (Data?) -> Void
    ) {
        guard let storeID = appStoreID(for: bundleID) else {
            completion(nil)
            return
        }

        let country = Locale.current.region?.identifier.lowercased() ?? "us"
        let entities = ["tvSoftware", "software"]
        // Built-in apps have names like "TV": searching for that finds somebody else's app.
        let searchName = storeID == bundleID ? name : nil
        fetchWithEntities(bundleID: storeID, name: searchName, country: country, entities: entities, completion: completion)
    }

    private static func fetchWithEntities(
        bundleID: String,
        name: String?,
        country: String,
        entities: [String],
        completion: @escaping (Data?) -> Void
    ) {
        guard let entity = entities.first else {
            guard let name else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            searchByName(bundleID: bundleID, name: name, country: country, completion: completion)
            return
        }

        guard let url = URL(string: "https://itunes.apple.com/lookup?bundleId=\(bundleID)&entity=\(entity)&country=\(country)&limit=1") else {
            fetchWithEntities(bundleID: bundleID, name: name, country: country, entities: Array(entities.dropFirst()), completion: completion)
            return
        }

        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data,
                  let iconURL = parseIconURL(from: data) else {
                fetchWithEntities(bundleID: bundleID, name: name, country: country, entities: Array(entities.dropFirst()), completion: completion)
                return
            }
            downloadImageData(from: iconURL, completion: completion)
        }.resume()
    }

    private static func searchByName(
        bundleID: String,
        name: String,
        country: String,
        completion: @escaping (Data?) -> Void
    ) {
        guard let encodedName = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "https://itunes.apple.com/search?term=\(encodedName)&entity=software&country=\(country)&limit=1") else {
            DispatchQueue.main.async { completion(nil) }
            return
        }

        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data,
                  let iconURL = parseIconURL(from: data) else {
                log.debug("No icon found for \(bundleID) (\(name))")
                DispatchQueue.main.async { completion(nil) }
                return
            }
            downloadImageData(from: iconURL, completion: completion)
        }.resume()
    }

    private static func parseIconURL(from data: Data) -> URL? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = json["results"] as? [[String: Any]],
              let first = results.first,
              let urlString = first["artworkUrl512"] as? String
                  ?? first["artworkUrl100"] as? String else {
            return nil
        }
        return URL(string: urlString)
    }

    private static func downloadImageData(from url: URL, completion: @escaping (Data?) -> Void) {
        URLSession.shared.dataTask(with: url) { data, _, _ in
            DispatchQueue.main.async {
                completion(data)
            }
        }.resume()
    }
}
