import Foundation

struct SiteLocationOverride: Codable, Equatable {
    var latitude: Double
    var longitude: Double
    var enabled: Bool

    static let defaultLatitude = 31.2304
    static let defaultLongitude = 121.4737

    init(latitude: Double, longitude: Double, enabled: Bool = true) throws {
        guard Self.isValid(latitude: latitude, longitude: longitude) else {
            throw LocationOverrideError.invalidCoordinate
        }
        self.latitude = latitude
        self.longitude = longitude
        self.enabled = enabled
    }

    static func isValid(latitude: Double, longitude: Double) -> Bool {
        latitude.isFinite && longitude.isFinite &&
        (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
}

enum LocationOverrideError: Error, Equatable, LocalizedError {
    case invalidCoordinate
    case invalidHost
    case notFound

    var errorDescription: String? {
        switch self {
        case .invalidCoordinate:
            return "Latitude must be -90...90 and longitude -180...180."
        case .invalidHost:
            return "Enter a valid site host, for example example.com."
        case .notFound:
            return "No location override exists for this site."
        }
    }
}

/// 站点位置覆盖。所有值通过空间 defaults 隔离，不含 URL 凭据。
enum LocationOverrideStore {
    private static let storageKey = "pinbar.location.siteOverrides.v1"
    private static let defaultStorageKey = "pinbar.location.default.v1"

    static var defaultLocation: SiteLocationOverride {
        if let data = SpaceContext.defaults.data(forKey: defaultStorageKey),
           let value = try? JSONDecoder().decode(SiteLocationOverride.self, from: data) {
            return value
        }
        return try! SiteLocationOverride(latitude: SiteLocationOverride.defaultLatitude,
                                         longitude: SiteLocationOverride.defaultLongitude)
    }

    static func setDefaultLocation(_ value: SiteLocationOverride) throws {
        var value = value
        value.enabled = true
        let data = try JSONEncoder().encode(value)
        SpaceContext.defaults.set(data, forKey: defaultStorageKey)
    }

    static var all: [String: SiteLocationOverride] {
        guard let data = SpaceContext.defaults.data(forKey: storageKey),
              let values = try? JSONDecoder().decode([String: SiteLocationOverride].self, from: data) else {
            return [:]
        }
        return values
    }

    static func override(for host: String?) -> SiteLocationOverride? {
        guard let host = normalizeHost(host) else { return nil }
        return all[host]
    }

    static func isEnabled(for host: String?) -> Bool {
        guard Preferences.bool(.locationOverride),
              let value = override(for: host), value.enabled else { return false }
        return true
    }

    static func set(_ value: SiteLocationOverride?, for host: String) throws {
        guard let normalized = normalizeHost(host) else { throw LocationOverrideError.invalidHost }
        var values = all
        values[normalized] = value
        let data = try JSONEncoder().encode(values)
        SpaceContext.defaults.set(data, forKey: storageKey)
    }

    static func remove(for host: String) throws {
        guard let normalized = normalizeHost(host) else { throw LocationOverrideError.invalidHost }
        var values = all
        guard values.removeValue(forKey: normalized) != nil else {
            throw LocationOverrideError.notFound
        }
        let data = try JSONEncoder().encode(values)
        SpaceContext.defaults.set(data, forKey: storageKey)
    }

    static func normalizeHost(_ raw: String?) -> String? {
        guard let raw else { return nil }
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.contains("://"), let components = URLComponents(string: value) {
            value = components.host ?? ""
        }
        if let slash = value.firstIndex(of: "/") { value = String(value[..<slash]) }
        if let at = value.lastIndex(of: "@") { value = String(value[value.index(after: at)...]) }
        if let port = value.lastIndex(of: ":"), !value.contains("]") {
            value = String(value[..<port])
        }
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        guard !value.isEmpty, value.count <= 253,
              value.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else {
            return nil
        }
        return value
    }

    static func injectionJSON(for value: SiteLocationOverride) -> String? {
        guard value.latitude.isFinite, value.longitude.isFinite,
              let data = try? JSONEncoder().encode(value),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }
}

extension TweakJS {
    static func customLocationOverride(_ value: SiteLocationOverride) -> String? {
        guard let json = LocationOverrideStore.injectionJSON(for: value) else { return nil }
        return """
        (() => {
          if (!navigator.geolocation || window.__pinbarLocationInstalled) return;
          window.__pinbarLocationInstalled = true;
          const fixed = \(json);
          let nextWatchID = 0;
          const activeWatches = new Set();
          const position = () => ({
            coords: { latitude: fixed.latitude, longitude: fixed.longitude, accuracy: 30,
                      altitude: null, altitudeAccuracy: null, heading: null, speed: null },
            timestamp: Date.now()
          });
          const locate = (success, error, isActive) => {
            const deliver = active => {
              if (active === false) return;
              if (success) success(position());
              else if (error) error({ code: 1, PERMISSION_DENIED: 1, message: "Location unavailable" });
            };
            setTimeout(() => deliver(isActive ? isActive() : true), 80);
          };
          navigator.geolocation.getCurrentPosition = (success, error) => locate(success, error, null);
          navigator.geolocation.watchPosition = (success, error) => {
            const id = ++nextWatchID;
            activeWatches.add(id);
            locate(success, error, () => activeWatches.has(id));
            return id;
          };
          navigator.geolocation.clearWatch = id => activeWatches.delete(id);
        })();
        """
    }
}
