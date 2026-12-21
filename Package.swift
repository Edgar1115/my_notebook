// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DeskTodo",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "DeskTodoCore", targets: ["DeskTodoCore"]),
        .executable(name: "DeskTodo", targets: ["DeskTodo"])
    ],
    targets: [
        .target(name: "DeskTodoCore"),
        .executableTarget(
            name: "DeskTodo",
            dependencies: ["DeskTodoCore"]
        ),
        .testTarget(
            name: "DeskTodoCoreTests",
            dependencies: ["DeskTodoCore"]
        )
    ],
    swiftLanguageVersions: [.v5]
)
