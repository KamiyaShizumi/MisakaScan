import Foundation
import MisakaScannerKit

func argValue(_ flag: String, in args: [String]) -> String? {
    guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
    return args[idx + 1]
}

let args = Array(CommandLine.arguments.dropFirst())
let firmwarePath = argValue("--firmware", in: args)
let allowBoot = args.contains("--probe-after-boot")
let jsonOut = argValue("--json-out", in: args)

if firmwarePath != nil || allowBoot {
    FileHandle.standardError.write(Data("此 Basalt 测试构建仅提供只读探测，不接受固件参数。\n".utf8))
    exit(64)
}
let transport = IOKitUSBTransport()
let report = transport.probe(
    byoFirmwarePath: firmwarePath,
    allowVolatileRAMBoot: allowBoot
)

let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
let data = try encoder.encode(report)
if let jsonOut {
    let url = URL(fileURLWithPath: jsonOut)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: .atomic)
}
if let text = String(data: data, encoding: .utf8) {
    print(text)
}
