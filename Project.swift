// swiftformat:disable acronyms
import ProjectDescription

// Signing team is read from the environment so it stays out of source control
// (set `TUIST_DEVELOPMENT_TEAM` in your shell profile before `tuist generate`).
// Forks/CI just supply their own; nothing personal is committed.
let developmentTeam = Environment.developmentTeam.getString(default: "")

// Shown when macOS asks whether the app may read a protected folder or volume: the app reads a
// Replica or Taskrc there by path, outside the App Sandbox, as the CLI does.
let fileAccessReason =
	"SimpleTaskwarrior reads and writes your Replica and Taskrc here, as the task command does."

let baseSettings: SettingsDictionary = [
	"ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
	// Development defaults, with `MARKETING_VERSION`: `just archive` stamps the build number, and
	// `just publish` the version from the release's tag.
	"CURRENT_PROJECT_VERSION": "0",
	"ENABLE_HARDENED_RUNTIME": "YES",
	// Off so the SwiftLint build phase can read the whole source tree. This is a
	// build-time setting only — it does not affect the shipped app's hardened
	// runtime or signing.
	"ENABLE_USER_SCRIPT_SANDBOXING": "NO",
	"MARKETING_VERSION": "0.0.0",
	"SWIFT_VERSION": "6.0",
]

// Sign the app with Developer ID (manual): it needs no Xcode-registered account
// or provisioning profile and gives a stable code identity, which is what
// notarization requires. Ad-hoc signing — what Tuist defaults the app target to
// via CODE_SIGN_IDENTITY[sdk=macosx*]="-" — has no stable identity. These live
// at the target level (overriding that default), and the sdk-specific key must
// be set too or it wins on macOS.
var signingSettings: SettingsDictionary = [
	// Tuist defaults this to "AccentColor" at the target level, which makes
	// actool warn about a missing AccentColor asset (we ship no asset catalog).
	"ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME": "",
	"AD_HOC_CODE_SIGNING_ALLOWED": "NO",
	"CODE_SIGN_IDENTITY": "Developer ID Application",
	"CODE_SIGN_IDENTITY[sdk=macosx*]": "Developer ID Application",
	"CODE_SIGN_STYLE": "Manual",
]
if !developmentTeam.isEmpty {
	signingSettings["DEVELOPMENT_TEAM"] = .string(developmentTeam)
}

// The Debug build runs alongside the installed release as an app of its own, keeping its own state.
// The app menu shows the process name, so the product is renamed too, and its own icon tells the
// two apart in the Dock.
let debugSettings: SettingsDictionary = [
	"ASSETCATALOG_COMPILER_APPICON_NAME": "AppIconDebug",
	"PRODUCT_BUNDLE_IDENTIFIER": "dev.brzz.SimpleTaskwarrior.debug",
	"PRODUCT_NAME": "SimpleTaskwarrior Debug",
]

let project = Project(
	name: "SimpleTaskwarrior",
	packages: [
		.package(path: "."),
	],
	settings: .settings(base: baseSettings),
	targets: [
		.target(
			name: "SimpleTaskwarrior",
			destinations: .macOS,
			product: .app,
			bundleId: "dev.brzz.SimpleTaskwarrior",
			deploymentTargets: .macOS("27.0"),
			// Tuist's default, spelled out without its `NSMainStoryboardFile`, which `extendingDefault`
			// can't remove: the app builds its menu bar and windows in code.
			infoPlist: .dictionary([
				"CFBundleDevelopmentRegion": "$(DEVELOPMENT_LANGUAGE)",
				"CFBundleDisplayName": "$(PRODUCT_NAME)",
				"CFBundleExecutable": "$(EXECUTABLE_NAME)",
				"CFBundleIconFile": "",
				"CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
				"CFBundleInfoDictionaryVersion": "6.0",
				"CFBundleName": "$(PRODUCT_NAME)",
				"CFBundlePackageType": "APPL",
				"CFBundleShortVersionString": "$(MARKETING_VERSION)",
				"CFBundleVersion": "$(CURRENT_PROJECT_VERSION)",
				"LSApplicationCategoryType": "public.app-category.productivity",
				"LSMinimumSystemVersion": "$(MACOSX_DEPLOYMENT_TARGET)",
				"NSDesktopFolderUsageDescription": .string(fileAccessReason),
				"NSDocumentsFolderUsageDescription": .string(fileAccessReason),
				"NSDownloadsFolderUsageDescription": .string(fileAccessReason),
				"NSFileProviderDomainUsageDescription": .string(fileAccessReason),
				"NSHumanReadableCopyright": "Copyright © 2026 brzzdev. Licensed under the GNU GPL v3.0.",
				"NSNetworkVolumesUsageDescription": .string(fileAccessReason),
				"NSPrincipalClass": "NSApplication",
				"NSRemovableVolumesUsageDescription": .string(fileAccessReason),
				// GitHub redirects this to the appcast on the release marked latest; see ADR-0004.
				"SUFeedURL":
					"https://github.com/brzzdev/SimpleTaskwarrior/releases/latest/download/appcast.xml",
				// The private key is in the publisher's keychain, from Sparkle's `generate_keys`.
				"SUPublicEDKey": "lKYYqEr4IfkOiNCNz6DAgZcWRDgf4t/zGjFxud4PEFQ=",
			]),
			sources: ["AppHost/**"],
			// Globbed, not bare: Tuist keeps a bare directory resource only if
			// its extension is a known folder type or LaunchServices knows the
			// UTI. `.icon` is not a known folder type, so a bare path rides on
			// the machine's UTI database alone — and a runner without it drops
			// the icon, failing actool. Globbing collapses the contents back
			// into the opaque bundle, consulting no UTI database (needs
			// Tuist >= 4.58).
			resources: ["AppHost/AppIcon.icon/**", "AppHost/AppIconDebug.icon/**"],
			scripts: [
				.pre(
					script: """
						export PATH="$HOME/.local/share/mise/shims:$PATH"
						# Missing SwiftLint fails the build, so a green build has always linted.
						if ! command -v swiftlint >/dev/null; then
							echo "error: swiftlint not installed — run 'just tools'"
							exit 1
						fi
						# `--config` makes a failed `parent_config` fetch fatal; see `.swiftlint.yml`.
						swiftlint --quiet --strict --config .swiftlint.yml
						""",
					name: "SwiftLint",
					basedOnDependencyAnalysis: false,
				),
			],
			dependencies: [
				.package(product: "App"),
				.package(product: "IssueReporting"),
			],
			settings: .settings(
				base: signingSettings,
				configurations: [
					.debug(name: .debug, settings: debugSettings),
					.release(name: .release),
				],
			),
		),
	],
	schemes: [
		.scheme(
			name: "SimpleTaskwarrior",
			shared: true,
			buildAction: .buildAction(targets: ["SimpleTaskwarrior"]),
			testAction: .testPlans(["SimpleTaskwarrior.xctestplan"]),
			runAction: .runAction(executable: "SimpleTaskwarrior"),
		),
	],
)
