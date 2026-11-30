// swift-tools-version: 6.0
import PackageDescription

// One package for both computers. `WorkholicCore` holds the rules and `WorkholicApp` everything the
// app does that does not depend on the system (the model, the account, the local database).
// Each system adds its own executable: the menu bar app on macOS, the GNOME app on Linux.
var products: [Product] = []
var targets: [Target] = [
    .target(name: "WorkholicCore"),
    .testTarget(name: "WorkholicTests", dependencies: ["WorkholicCore"]),
]

#if os(macOS)
products.append(.executable(name: "Workholic", targets: ["Workholic"]))
targets += [
    .target(
        name: "WorkholicApp",
        dependencies: ["WorkholicCore"],
        linkerSettings: [.linkedLibrary("sqlite3")]
    ),
    .executableTarget(name: "Workholic", dependencies: ["WorkholicCore", "WorkholicApp"]),
]
#elseif os(Linux)
products.append(.executable(name: "WorkholicLinux", targets: ["WorkholicLinux"]))
targets += [
    .systemLibrary(name: "CSQLite"),
    .target(name: "WorkholicApp", dependencies: ["WorkholicCore", "CSQLite"]),
    .executableTarget(name: "WorkholicLinux", dependencies: ["WorkholicCore", "WorkholicApp"]),
]
#endif

let package = Package(
    name: "Workholic",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
