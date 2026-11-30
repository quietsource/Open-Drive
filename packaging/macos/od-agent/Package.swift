// swift-tools-version:5.9
import PackageDescription
let package = Package(
  name: "od-agent",
  platforms: [.macOS(.v13)],
  targets: [.executableTarget(name: "od-agent", path: "Sources/OdAgent")]
)
