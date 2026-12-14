import Foundation

// Uses only the installed health/ASR endpoints. No history, cloud, mic or AX.
@main
struct LiveASR {
    static func main() async throws {
        let api = LocalService()
        let health: JSON? = await withCheckedContinuation { c in
            api.call("health") { c.resume(returning: $0) }
        }
        guard health?["ready"] as? Bool == true else { throw URLError(.cannotConnectToHost) }
        print("Service ready", health?["model"] as? String ?? "")
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        var ms = [Double]()
        for i in 0..<5 {
            let start = DispatchTime.now()
            let result: JSON? = await withCheckedContinuation { c in
                api.call("asr", wav: data, timeout: 10) { c.resume(returning: $0) }
            }
            guard let text = result?["text"] as? String, !text.isEmpty else { throw URLError(.cannotParseResponse) }
            ms.append(Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6)
            if i == 0 { print("Received", text) }
        }
        print("Median of 5 native loopback requests", Int(ms.sorted()[2].rounded()), "ms")
    }
}
