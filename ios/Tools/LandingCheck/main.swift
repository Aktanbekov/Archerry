import Foundation

// Runs the app's LandingFinder and TargetWatch over 8-bit gray frames read
// from stdin, as ffmpeg writes them:
//
//   ffmpeg -i clip.mov -vf "fps=10,crop=W:H:X:Y,scale=w:h,format=gray" -f rawvideo - |
//     LandingCheck <width> <height> <fps> judge|watch <times, comma separated> [first frame time]
//
// judge: for each time, the verdict on the frames around it (one JSON object per line).
// watch: what TargetWatch reports when those times are heard, as the app would.
// Build: swiftc -O ios/Archerry/Services/{GrayImage,LandingFinder,TargetWatch}.swift ios/Tools/LandingCheck/main.swift -o LandingCheck

let arguments = CommandLine.arguments
guard arguments.count >= 6, let width = Int(arguments[1]), let height = Int(arguments[2]),
      let fps = Double(arguments[3])
else {
    FileHandle.standardError.write("usage: LandingCheck width height fps judge|watch t1,t2,... [start]\n".data(using: .utf8)!)
    exit(2)
}
let mode = arguments[4]
let times = arguments[5].split(separator: ",").compactMap { Double($0) }.sorted()
let start = arguments.count > 6 ? Double(arguments[6]) ?? 0 : 0
let frameBytes = width * height

func readFrame() -> [UInt8]? {
    var buffer = [UInt8](repeating: 0, count: frameBytes)
    var filled = 0
    while filled < frameBytes {
        let got = buffer.withUnsafeMutableBytes { raw in
            fread(raw.baseAddress! + filled, 1, frameBytes - filled, stdin)
        }
        if got == 0 { return filled == 0 ? nil : nil }
        filled += got
    }
    return buffer
}

func json(_ fields: [String: Any]) -> String {
    let data = try! JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys])
    return String(data: data, encoding: .utf8)!
}

func describe(_ time: Double, _ verdict: LandingFinder.Verdict) -> String {
    switch verdict {
    case .landed(let l):
        return json(["t": time, "verdict": "landed", "x": l.x, "y": l.y, "length": l.length,
                     "strength": l.strength, "arrival": l.arrival])
    case .nothing:
        return json(["t": time, "verdict": "nothing"])
    case .unknown:
        return json(["t": time, "verdict": "unknown"])
    }
}

let watchConfiguration = TargetWatch.Configuration()
var index = 0
if mode == "judge" {
    let finder = LandingFinder(configuration: watchConfiguration.finder)
    var before: [[GrayImage]] = Array(repeating: [], count: times.count)
    var between: [[GrayImage]] = Array(repeating: [], count: times.count)
    var after: [[GrayImage]] = Array(repeating: [], count: times.count)
    var done = [Bool](repeating: false, count: times.count)
    func end(_ k: Int) -> Double {
        var e = times[k] + watchConfiguration.after.upperBound
        if k + 1 < times.count { e = min(e, times[k + 1] - 0.1) }
        return e
    }
    while let pixels = readFrame() {
        let time = start + Double(index) / fps
        index += 1
        let image = GrayImage(width: width, height: height, pixels: pixels)
        for k in times.indices where !done[k] {
            let t = times[k]
            let lower = max(t + watchConfiguration.before.lowerBound,
                            k > 0 ? times[k - 1] + watchConfiguration.after.lowerBound : -Double.infinity)
            if time >= lower - 1e-6, time <= t + watchConfiguration.before.upperBound + 1e-6 {
                before[k].append(image)
            } else if time > t + watchConfiguration.before.upperBound + 1e-6,
                      time < t + watchConfiguration.after.lowerBound - 1e-6 {
                between[k].append(image)
            }
            if time >= t + watchConfiguration.after.lowerBound - 1e-6, time <= end(k) + 1e-6 {
                after[k].append(image)
            }
            if time >= end(k) - 1e-6 {
                done[k] = true
                let verdict = before[k].count >= 3 && after[k].count >= 3
                    ? finder.judge(before: before[k], between: between[k], after: after[k]) : .unknown
                print(describe(t, verdict))
                before[k] = []
                between[k] = []
                after[k] = []
            }
        }
    }
    for k in times.indices where !done[k] { print(describe(times[k], .unknown)) }
} else {
    var watch = TargetWatch(configuration: watchConfiguration)
    var next = 0
    func report(_ events: [TargetWatch.Event]) {
        for event in events {
            switch event {
            case .shot(let t, let landing, let heard):
                var fields: [String: Any] = ["t": t, "event": heard ? "shot" : "unheard"]
                if let landing { fields["x"] = landing.x; fields["y"] = landing.y; fields["strength"] = landing.strength }
                print(json(fields))
            case .dropped(let t):
                print(json(["t": t, "event": "dropped"]))
            }
        }
    }
    while let pixels = readFrame() {
        let time = start + Double(index) / fps
        index += 1
        // The sound detector reports a shot about 0.3 s after it.
        while next < times.count, times[next] + 0.3 <= time {
            watch.heard(at: times[next])
            next += 1
        }
        report(watch.add(GrayImage(width: width, height: height, pixels: pixels), at: time))
    }
    report(watch.finish())
}
