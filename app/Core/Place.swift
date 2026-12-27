import Foundation

/// A spot on the map.
public struct Place: Hashable, Sendable, Codable {
    public var latitude: Double, longitude: Double, altitude: Double?
    public init(latitude: Double, longitude: Double, altitude: Double? = nil) { self.latitude = latitude; self.longitude = longitude; self.altitude = altitude }

    /// Some apps write zeros when they don't know.
    public var isReal: Bool { abs(latitude) <= 90 && abs(longitude) <= 180 && !(latitude == 0 && longitude == 0) }

    /// In metres, over the ground.
    public func distance(to other: Place) -> Double { let a = arrow, b = other.arrow, d = a - b; return 2 * 6_371_000 * asin(min(1, (d * d).sum().squareRoot() / 2)) }
    private var arrow: SIMD3<Double> { let a = latitude * .pi / 180, o = longitude * .pi / 180; return .init(cos(a) * cos(o), cos(a) * sin(o), sin(a)) }

    // MARK: Working it out

    /// A photo that knows where it was taken.
    public typealias Known = (date: Date, place: Place)
    /// `accuracy`: how far off it may well be, in metres.
    public struct Guess: Hashable, Sendable { public var place: Place, accuracy: Double }
    /// No photo further away in time than this is of any use.
    public static let reach = 6 * 3600.0

    /// Where a photo was probably taken, from the nearest ones before and after it that know. As far along the way between them as it was in time.
    /// Nil when nothing is near enough: no place is better than a wrong one.
    public static func guess(at date: Date, before: Known?, after: Known?) -> Guess? {
        let gaps = (before.map { date.timeIntervalSince($0.date) }, after.map { $0.date.timeIntervalSince(date) })
        if let before, let after, let past = gaps.0, let ahead = gaps.1 {
            let far = before.place.distance(to: after.place), whole = past + ahead
            // Back at the same spot hours later, you were probably never far. Faster than a plane, one of them is wrong.
            if max(past, ahead) <= (far < 1000 ? reach : 3 * 3600), far < 1000 || far / max(whole, 1) < 300 {
                let share = whole > 0 ? past / whole : 0
                return .init(place: before.place.toward(after.place, share), accuracy: max(25, far * min(share, 1 - share) + 0.5 * min(past, ahead)))
            }
        }
        // Only one side counts: you were somewhere near it, if it wasn't long ago.
        guard let near = [(gaps.0, before), (gaps.1, after)].compactMap({ gap, one in gap.flatMap { g in one.map { (gap: g, place: $0.place) } } }).min(by: { $0.gap < $1.gap }), near.gap <= 3600 else { return nil }
        return .init(place: near.place, accuracy: max(25, near.gap))
    }
    /// Straight over the ground, also across the date line.
    private func toward(_ other: Place, _ share: Double) -> Place {
        let mixed = arrow * (1 - share) + other.arrow * share, long = (mixed * mixed).sum().squareRoot()
        guard long > 1e-9, distance(to: other) > 0.01 else { return self }
        let height: Double? = if let altitude, let top = other.altitude { altitude + (top - altitude) * share } else { nil }
        return .init(latitude: asin(mixed.z / long) * 180 / .pi, longitude: atan2(mixed.y, mixed.x) * 180 / .pi, altitude: height)
    }
}
