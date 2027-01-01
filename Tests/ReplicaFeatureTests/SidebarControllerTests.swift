import AppKit
import ComposableArchitecture
import Foundation
import Models
@testable import ReplicaFeature
import Testing

@MainActor
struct SidebarControllerTests {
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
		let store = Store(initialState: state) { ReplicaFeature() }
		let controller = SidebarController(store: store)
		let window = NSWindow(contentViewController: controller)
		window.setContentSize(NSSize(width: 300, height: 400))
		let scrollView = try #require(
			controller.view.subviews.first { $0 is NSScrollView } as? NSScrollView,
		)
		let outline = try #require(scrollView.documentView as? NSOutlineView)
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
