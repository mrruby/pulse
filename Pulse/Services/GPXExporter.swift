import Foundation

/// GPX 1.1 with Garmin TrackPointExtension heart rate, accepted by Strava, Garmin Connect etc.
enum GPXExporter {
    static func gpx(name: String, track: [LocationSample], hr: [HRSample]) -> String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let usable = hr.filter { $0.contact.isUsable }

        var hrIndex = 0
        func heartRate(at t: Date) -> Int? {
            guard !usable.isEmpty else { return nil }
            while hrIndex + 1 < usable.count, usable[hrIndex + 1].t <= t { hrIndex += 1 }
            let candidate = usable[hrIndex]
            return abs(candidate.t.timeIntervalSince(t)) <= 5 ? candidate.bpm : nil
        }

        var out = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="Pulse" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
          <metadata><name>\(escape(name))</name>\(track.first.map { "<time>\(iso.string(from: $0.t))</time>" } ?? "")</metadata>
          <trk><name>\(escape(name))</name><type>running</type><trkseg>

        """
        for fix in track {
            out += String(format: "      <trkpt lat=\"%.7f\" lon=\"%.7f\">", fix.lat, fix.lon)
            if fix.vAcc > 0 { out += String(format: "<ele>%.1f</ele>", fix.alt) }
            out += "<time>\(iso.string(from: fix.t))</time>"
            if let bpm = heartRate(at: fix.t) {
                out += "<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>\(bpm)</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>"
            }
            out += "</trkpt>\n"
        }
        out += "    </trkseg></trk>\n</gpx>\n"
        return out
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
}
