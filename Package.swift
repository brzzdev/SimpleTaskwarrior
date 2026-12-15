// swift-tools-version:6.4

import PackageDescription

let package = Package(
	name: "SimpleTaskwarrior",
	platforms: [.macOS(.v27)],
	products: [
		.library(name: "App", targets: ["App"]),
	],
	dependencies: [
		// Direct for this trait alone: TCA's 2.0 trait enables it only with its own deprecations.
		.package(
			url: "https://github.com/pointfreeco/swift-case-paths",
			from: "1.11.1",
			traits: ["CasePaths2Deprecations"],
		),
		.package(url: "https://github.com/pointfreeco/swift-composable-architecture", from: "1.27.0"),
		// Direct because the app host detects a test run through `TestContext`.
		.package(url: "https://github.com/pointfreeco/swift-issue-reporting", from: "2.1.2"),
		// Direct for `observe`, which binds the AppKit views to their store.
		.package(url: "https://github.com/pointfreeco/swift-navigation", from: "2.11.2"),
		// Direct because MemberImportVisibility wants the declaring module imported
		// directly, not reached as TCA's re-export.
		.package(url: "https://github.com/pointfreeco/swift-sharing", from: "2.10.1"),
		// Image snapshots of the leaf content views, in `ReplicaFeatureTests`.
		.package(url: "https://github.com/pointfreeco/swift-snapshot-testing", from: "1.19.7"),
		// In-app updates, from the appcast `just publish` attaches to each GitHub release.
		.package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.1"),
	],
	targets: [
		// Assembled into `Engine/build/` by `just engine`, which also regenerates the
		// `Engine` target's sources: the UniFFI bindings, committed so a diff shows
		// any change to the engine's surface.
		.binaryTarget(name: "EngineFFI", path: "Engine/build/EngineFFI.xcframework"),
		.target(
			name: "Engine",
			dependencies: [
				"EngineFFI",
			],
			// Only this of the shared settings below: a UniFFI bump that brings warnings should
			// fail the build, not erode it quietly.
			swiftSettings: [
				.treatAllWarnings(as: .error),
			],
			linkerSettings: [
				// The engine links the system SQLite rather than bundling its own.
				.linkedLibrary("sqlite3"),
			],
		),

		.target(name: "Taskrc"),
		.target(
			name: "Models",
			dependencies: [
				"Taskrc",
			],
		),

		.target(
			name: "BookmarkClient",
			dependencies: [
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
			],
		),
		.target(
			name: "ReplicaClient",
			dependencies: [
				"Engine",
				"Models",
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
			],
		),
		.target(
			name: "TaskrcClient",
			dependencies: [
				"Taskrc",
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
			],
		),

		.target(
			name: "ReplicaFeature",
			dependencies: [
				"BookmarkClient",
				"Models",
				"ReplicaClient",
				"Taskrc",
				"TaskrcClient",
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "Sharing", package: "swift-sharing"),
				.product(name: "SwiftNavigation", package: "swift-navigation"),
			],
		),
		.target(
			name: "App",
			dependencies: [
				"BookmarkClient",
				"ReplicaClient",
				"ReplicaFeature",
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "Sparkle", package: "Sparkle"),
			],
		),

		// A regular target, not a test target: a test target cannot depend on a
		// test target. Nothing in the app graph depends on it, so it is never
		// linked into the shipped binary.
		.target(
			name: "TestSupport",
			dependencies: [
				"Models",
				"Taskrc",
			],
		),

		// The thin clients get no test targets, since running the app verifies them, except
		// `ReplicaClient`: its tests are end to end across the Swift/Rust seam.
		.testTarget(
			name: "ModelsTests",
			dependencies: [
				"Models",
				"Taskrc",
				"TestSupport",
			],
			resources: [
				// Recorded by `just fixtures`.
				.copy("DateFixtures"),
				.copy("Fixtures"),
				.copy("WriteFixtures"),
			],
		),
		.testTarget(
			name: "ReplicaClientTests",
			dependencies: [
				// For a second handle on the Replica, standing in for the CLI.
				"Engine",
				"Models",
				"ReplicaClient",
				"Taskrc",
			],
		),
		.testTarget(
			name: "ReplicaFeatureTests",
			dependencies: [
				"BookmarkClient",
				"Models",
				"ReplicaClient",
				"ReplicaFeature",
				"Taskrc",
				"TaskrcClient",
				"TestSupport",
				.product(name: "ComposableArchitecture", package: "swift-composable-architecture"),
				.product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
			],
		),
		.testTarget(
			name: "TaskrcTests",
			dependencies: [
				"Taskrc",
				"TestSupport",
			],
			resources: [
				// Recorded by `just fixtures`.
				.copy("Fixtures"),
			],
		),
	],
)

// Not the engine's generated bindings, which break under `InternalImportsByDefault`.
for target in package.targets where target.type != .binary && target.name != "Engine" {
	target.swiftSettings = target.swiftSettings ?? []
	target.swiftSettings?.append(contentsOf: [
		.enableUpcomingFeature("ExistentialAny"),
		.enableUpcomingFeature("ImmutableWeakCaptures"),
		.enableUpcomingFeature("InferIsolatedConformances"),
		.enableUpcomingFeature("InternalImportsByDefault"),
		.enableUpcomingFeature("MemberImportVisibility"),
		.enableUpcomingFeature("NonisolatedNonsendingByDefault"),
		.treatAllWarnings(as: .error),
	])
}
