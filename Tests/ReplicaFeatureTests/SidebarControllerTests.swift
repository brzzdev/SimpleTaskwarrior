import AppKit
import ComposableArchitecture
import Foundation
import Models
import ReplicaClient
@testable import ReplicaFeature
import Testing

@MainActor
struct SidebarControllerTests {
	@Test
	func `an expanded project stays expanded as tasks change, leave, and come back`() async throws {
		let (store, outline, window) = try await sidebar(listing: [
			sidebarTask(0, project: "Home.Garden", tags: ["old"]),
			sidebarTask(1, project: "Work"),
		])
		defer {
			withExtendedLifetime(window) {}
		}
		#expect(titles(in: outline) == [
			"Pending 2", "Waiting 0", "Completed 0", "Deleted 0",
			"Projects", "Home 1", "Work 1",
			"Tags", "old 1",
		])
		let home = try #require(outline.item(atRow: 5))
		outline.expandItem(home)
		window.layoutIfNeeded()
		let homeRow = try #require(outline.rowView(atRow: 5, makeIfNecessary: false))

		store.send(.tasksLoaded(TaskSnapshot(readIndex: store.readIndex + 1, tasks: [
			sidebarTask(0, project: "Home.Garden", tags: ["new"]),
			sidebarTask(1, project: "Work"),
			sidebarTask(2, project: "Errands"),
		])))
		await mainQueueCaughtUp()
		window.layoutIfNeeded()

		let expanded = [
			"Pending 3", "Waiting 0", "Completed 0", "Deleted 0",
			"Projects", "Errands 1", "Home 1", "Garden 1", "Work 1",
			"Tags", "new 1",
		]
		#expect(titles(in: outline) == expanded)
		#expect(outline.rowView(atRow: 6, makeIfNecessary: false) === homeRow)

		store.send(.binding(.set(\.sidebarSelection, [.view(.completed)])))
		await mainQueueCaughtUp()
		try #require(outline.numberOfRows == 4)
		store.send(.binding(.set(\.sidebarSelection, [.view(.pending)])))
		await mainQueueCaughtUp()
		window.layoutIfNeeded()

		#expect(titles(in: outline) == expanded)
		#expect(outline.selectedRowIndexes == [0])
	}

	@Test
	func `an expanding project shows each subproject as it was last left`() async throws {
		let (store, outline, window) = try await sidebar(listing: [
			sidebarTask(0, project: "Home.Garden.Beds.Roses"),
			sidebarTask(1, project: "Home.Kitchen.Sink"),
			sidebarTask(2, project: "Home.Attic", status: "completed"),
		])
		defer {
			withExtendedLifetime(window) {}
		}
		func show(_ view: TaskView) async {
			store.send(.binding(.set(\.sidebarSelection, [.view(view)])))
			await mainQueueCaughtUp()
			window.layoutIfNeeded()
		}
		func expand(_ title: String) throws -> Any {
			let row = try #require(titles(in: outline).firstIndex { $0.hasPrefix(title) })
			let project = try #require(outline.item(atRow: row))
			outline.expandItem(project)
			window.layoutIfNeeded()
			return project
		}
		let home = try expand("Home")
		_ = try expand("Garden")
		_ = try expand("Beds")
		try outline.collapseItem(expand("Kitchen"))
		let leftOpen = ["Home 2", "Garden 1", "Beds 1", "Roses 1", "Kitchen 1"]
		try #require(titles(in: outline).suffix(5) == leftOpen)

		await show(.completed)
		try #require(titles(in: outline).suffix(2) == ["Home 1", "Attic 1"])
		outline.collapseItem(home)
		await show(.pending)
		outline.expandItem(home)
		window.layoutIfNeeded()
		#expect(titles(in: outline).suffix(5) == leftOpen)

		outline.collapseItem(home)
		await show(.completed)
		outline.expandItem(home)
		await show(.pending)
		#expect(titles(in: outline).suffix(5) == leftOpen)

		// As an ⌥-click on its disclosure triangle does.
		outline.collapseItem(home, collapseChildren: true)
		await show(.completed)
		outline.expandItem(home)
		await show(.pending)
		#expect(titles(in: outline).suffix(3) == ["Home 2", "Garden 1", "Kitchen 1"])
	}

	@Test
	func `only a hidden tag is drawn struck through and dimmed`() async throws {
		var hiddenTask = Models.Task(id: UUID(0), status: .pending, workingSetID: 1)
		hiddenTask.tags = ["hidden"]
		var shownTask = Models.Task(id: UUID(1), status: .pending, workingSetID: 2)
		// Enough that scrolling to the last reuses the hidden tag's row for another.
		shownTask.tags = Set((1 ... 60).map { "shown\($0)" })
		var state = ReplicaFeature.State(bookmark: Data())
		state.allRows = try [hiddenTask, shownTask].map { task in
			try #require(TaskRow(isBlocked: false, task: task, udaColumns: [], urgency: 0, at: now))
		}
		let (store, outline, window) = try sidebar(state)
		defer {
			withExtendedLifetime(window) {}
		}
		#expect(try struckThroughTitles(in: outline).isEmpty)

		let hiddenTitle = DrawnTitle(color: .secondaryLabelColor, text: "hidden")
		store.send(.hiddenTagToggled("hidden"))
		await mainQueueCaughtUp()
		for size in [NSTableView.RowSizeStyle.large, .default] {
			outline.rowSizeStyle = size
			#expect(try struckThroughTitles(in: outline) == [hiddenTitle])
		}

		outline.scrollRowToVisible(outline.numberOfRows - 1)
		#expect(try struckThroughTitles(in: outline).isEmpty)
		outline.scrollRowToVisible(0)
		#expect(try struckThroughTitles(in: outline) == [hiddenTitle])
	}
}

private struct DrawnTitle: Equatable {
	let color: NSColor?
	let text: String
}

private let now = Date(timeIntervalSince1970: 1_790_000_000)

/// An outline laid out in a window of its own, which keeps the outline's data source alive.
@MainActor
private func sidebar(
	_ state: ReplicaFeature.State,
) throws -> (store: StoreOf<ReplicaFeature>, outline: NSOutlineView, window: NSWindow) {
	let store = Store(initialState: state) {
		ReplicaFeature()
	} withDependencies: {
		$0.date.now = now
		$0.timeZone = .gmt
	}
	let controller = SidebarController(store: store)
	let window = NSWindow(contentViewController: controller)
	window.setContentSize(NSSize(width: 300, height: 400))
	let scrollView = try #require(
		controller.view.subviews.first { $0 is NSScrollView } as? NSScrollView,
	)
	let outline = try #require(scrollView.documentView as? NSOutlineView)
	window.layoutIfNeeded()
	return (store, outline, window)
}

@MainActor
private func sidebar(
	listing tasks: [StoredTask],
) async throws -> (store: StoreOf<ReplicaFeature>, outline: NSOutlineView, window: NSWindow) {
	let (store, outline, window) = try sidebar(ReplicaFeature.State(bookmark: Data()))
	store.send(.tasksLoaded(TaskSnapshot(readIndex: 1, tasks: tasks)))
	await mainQueueCaughtUp()
	window.layoutIfNeeded()
	return (store, outline, window)
}

private func sidebarTask(
	_ seed: Int,
	project: String,
	status: String = "pending",
	tags: [String] = [],
) -> StoredTask {
	var properties = ["description": "Task \(seed)", "project": project, "status": status]
	for tag in tags {
		properties["tag_\(tag)"] = ""
	}
	return StoredTask(
		properties: properties,
		uuid: UUID(seed).uuidString.lowercased(),
		workingSetID: seed + 1,
	)
}

/// The struck-through titles in view once `outline` has drawn, since AppKit restyles titles as it
/// draws them.
@MainActor
private func struckThroughTitles(in outline: NSOutlineView) throws -> [DrawnTitle] {
	outline.window?.layoutIfNeeded()
	let visible = outline.visibleRect
	let bitmap = try #require(outline.bitmapImageRepForCachingDisplay(in: visible))
	outline.cacheDisplay(in: visible, to: bitmap)
	let rows = try #require(Range(outline.rows(in: visible)))
	return try rows.compactMap { row in
		let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView
		let label = try #require(cell?.textField)
		let attributes = label.attributedStringValue.attributes(at: 0, effectiveRange: nil)
		guard attributes[.strikethroughStyle] as? Int == NSUnderlineStyle.single.rawValue else {
			return nil
		}
		return DrawnTitle(
			color: attributes[.foregroundColor] as? NSColor,
			text: label.stringValue,
		)
	}
}

/// Each row in view as it reads: its title, and its count where it has one.
@MainActor
private func titles(in outline: NSOutlineView) -> [String] {
	(0 ..< outline.numberOfRows).map { row in
		let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false)
		return (cell?.subviews ?? [])
			.compactMap { ($0 as? NSTextField)?.stringValue }
			.joined(separator: " ")
	}
}
