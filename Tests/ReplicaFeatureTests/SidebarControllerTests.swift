import AppKit
import ComposableArchitecture
import Foundation
import Models
@testable import ReplicaFeature
import Testing

@MainActor
struct SidebarControllerTests {
	@Test
	func `a hidden tag is drawn struck through and dimmed until it's shown`() async throws {
		var task = Models.Task(id: UUID(0), status: .pending, workingSetID: 1)
		task.tags = ["office"]
		var state = ReplicaFeature.State(bookmark: Data())
		state.allRows = try [
			#require(TaskRow(isBlocked: false, task: task, udaColumns: [], urgency: 0, at: now)),
		]
		let store = Store(initialState: state) { ReplicaFeature() }
		let controller = SidebarController(store: store)
		let window = NSWindow(contentViewController: controller)
		window.setContentSize(NSSize(width: 300, height: 400))
		let scrollView = try #require(
			controller.view.subviews.first { $0 is NSScrollView } as? NSScrollView,
		)
		let outline = try #require(scrollView.documentView as? NSOutlineView)
		let plain = try drawnTitle("office", in: outline)
		#expect(plain.strikethrough == nil)

		store.send(.hiddenTagToggled("office"))
		await mainQueueCaughtUp()
		for size in [NSTableView.RowSizeStyle.default, .large] {
			outline.rowSizeStyle = size
			let hidden = try drawnTitle("office", in: outline)
			#expect(hidden.color == .secondaryLabelColor)
			#expect(hidden.strikethrough == NSUnderlineStyle.single.rawValue)
		}

		outline.rowSizeStyle = .default
		store.send(.hiddenTagToggled("office"))
		await mainQueueCaughtUp()
		#expect(try drawnTitle("office", in: outline) == plain)
	}
}

private struct DrawnTitle: Equatable {
	let color: NSColor?
	let strikethrough: Int?
}

private let now = Date(timeIntervalSince1970: 1_790_000_000)

/// The style of the row titled `title` once `outline` has drawn, since AppKit restyles titles as it
/// draws them.
@MainActor
private func drawnTitle(_ title: String, in outline: NSOutlineView) throws -> DrawnTitle {
	outline.window?.layoutIfNeeded()
	let bitmap = try #require(outline.bitmapImageRepForCachingDisplay(in: outline.bounds))
	outline.cacheDisplay(in: outline.bounds, to: bitmap)
	let titles = (0 ..< outline.numberOfRows).compactMap { row in
		(outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NSTableCellView)?.textField
	}
	let label = try #require(titles.first { $0.stringValue == title })
	let attributes = label.attributedStringValue.attributes(at: 0, effectiveRange: nil)
	return DrawnTitle(
		color: attributes[.foregroundColor] as? NSColor,
		strikethrough: attributes[.strikethroughStyle] as? Int,
	)
}
