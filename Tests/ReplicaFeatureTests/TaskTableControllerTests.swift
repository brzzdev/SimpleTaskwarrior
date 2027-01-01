import AppKit
import ComposableArchitecture
import Foundation
import struct Models.StoredTask
import ReplicaClient
@testable import ReplicaFeature
import Testing

@MainActor
struct TaskTableControllerTests {
	@Test
	func `a change to other tasks leaves a row, selection, and cursor in place`() async throws {
		let autosaveName = "test:\(UUID())"
		defer {
			removeAutosave(autosaveName)
		}
		var state = ReplicaFeature.State(bookmark: Data())
		state.isReplicaOpen = true
		state.sortOrder = [TaskSort(.description)]
		let (store, table, window) = try await tableLoadingTaskrc(
			autosaveName: autosaveName,
			state: state,
		)
		let before = [
			storedTask(1, "B removed", workingSetID: 1),
			storedTask(2, "C edited", workingSetID: 2),
			storedTask(3, "D kept", workingSetID: 3),
			storedTask(4, "E kept", workingSetID: 4),
			storedTask(5, "F moved", workingSetID: 5),
		]
		let after = [
			storedTask(2, "C edited, and now active", workingSetID: 2, ["start": "1790000000"]),
			storedTask(3, "D kept", workingSetID: 3),
			storedTask(4, "E kept", workingSetID: 4),
			storedTask(5, "A moved", workingSetID: 5),
			storedTask(6, "G added", workingSetID: 6),
		]
		try await loadTasks(before, into: store, table: table)
		window.layoutIfNeeded()
		table.selectRowIndexes([3], byExtendingSelection: false)
		await mainQueueCaughtUp()
		let keptRow = try #require(table.rowView(atRow: 2, makeIfNecessary: false))
		let selectedRow = try #require(table.rowView(atRow: 3, makeIfNecessary: false))

		store.send(.tasksLoaded(TaskSnapshot(readIndex: store.readIndex + 1, tasks: after)))
		await mainQueueCaughtUp()
		window.layoutIfNeeded()

		#expect(descriptions(in: table) == [
			"A moved", "C edited, and now active", "D kept", "E kept", "G added",
		])
		#expect(table.rowView(atRow: 2, makeIfNecessary: false) === keptRow)
		#expect(table.rowView(atRow: 3, makeIfNecessary: false) === selectedRow)
		#expect(table.selectedRowIndexes == [3])
		#expect(store.selection == [UUID(4)])

		table.sortDescriptors = [TaskSort(.description, order: .reverse).descriptor]
		await mainQueueCaughtUp()
		window.layoutIfNeeded()

		#expect(descriptions(in: table) == [
			"G added", "E kept", "D kept", "C edited, and now active", "A moved",
		])

		table.sortDescriptors = [TaskSort(.description).descriptor]
		await mainQueueCaughtUp()
		store.send(.newTaskButtonTapped)
		await mainQueueCaughtUp()
		window.layoutIfNeeded()
		let editor = try #require(window.firstResponder as? NSTextView)
		editor.insertText("Draft", replacementRange: editor.selectedRange())
		store.send(.tasksLoaded(TaskSnapshot(readIndex: store.readIndex + 1, tasks: before)))
		await mainQueueCaughtUp()
		window.layoutIfNeeded()

		#expect(descriptions(in: table) == [
			"Draft", "B removed", "C edited", "D kept", "E kept", "F moved",
		])
		#expect(table.rowView(atRow: 3, makeIfNecessary: false) === keptRow)
		#expect(table.rowView(atRow: 4, makeIfNecessary: false) === selectedRow)
		#expect(table.selectedRowIndexes == [4])
		#expect(window.firstResponder === editor)
	}

	@Test
	func `a selected task is in view after it moves or the new-task row closes`() async throws {
		let autosaveName = "test:\(UUID())"
		defer {
			removeAutosave(autosaveName)
		}
		var state = ReplicaFeature.State(bookmark: Data())
		state.isReplicaOpen = true
		state.sortOrder = [TaskSort(.description)]
		let (store, table, window) = try await tableLoadingTaskrc(
			autosaveName: autosaveName,
			state: state,
		)
		defer {
			withExtendedLifetime(window) {}
		}
		// Far more than fit.
		var tasks = (101 ... 200).map { storedTask($0, "Task \($0)", workingSetID: $0) }
		try await loadTasks(tasks, into: store, table: table)
		table.selectRowIndexes([2], byExtendingSelection: false)
		await mainQueueCaughtUp()

		table.sortDescriptors = [TaskSort(.description, order: .reverse).descriptor]
		await mainQueueCaughtUp()

		#expect(table.selectedRowIndexes == [97])
		#expect(table.rows(in: table.visibleRect).contains(97))

		store.send(.newTaskButtonTapped)
		await mainQueueCaughtUp()
		try #require(!table.rows(in: table.visibleRect).contains(98))
		store.send(.newTaskEditingCancelled)
		await mainQueueCaughtUp()

		#expect(table.selectedRowIndexes == [97])
		#expect(table.rows(in: table.visibleRect).contains(97))

		table.scrollRowToVisible(0)
		let scrolledAway = table.visibleRect
		tasks[50] = storedTask(151, "Task 000", workingSetID: 151)
		try await loadTasks(tasks, into: store, table: table)

		#expect(table.selectedRowIndexes == [96])
		#expect(table.visibleRect == scrolledAway)

		table.selectRowIndexes([0, 1], byExtendingSelection: false)
		await mainQueueCaughtUp()
		tasks.removeLast()
		tasks[98] = storedTask(199, "Task 001", workingSetID: 199)
		try await loadTasks(tasks, into: store, table: table)

		#expect(table.selectedRowIndexes == [97])
		#expect(table.rows(in: table.visibleRect).contains(97))
	}

	@Test
	func `id and urgency fit the rows shown`() async throws {
		let autosaveName = "test:\(UUID())"
		defer {
			removeAutosave(autosaveName)
		}
		let (store, table, window) = try await tableLoadingTaskrc(autosaveName: autosaveName)
		defer {
			withExtendedLifetime(window) {}
		}
		let id = try #require(table.tableColumn(withIdentifier: identifier(.id)))
		let urgency = try #require(table.tableColumn(withIdentifier: identifier(.urgency)))
		#expect(id.resizingMask.isEmpty)
		#expect(urgency.resizingMask.isEmpty)
		// An empty table fits each to its header.
		let headerWidths = (id: id.width, urgency: urgency.width)
		expectColumnsFill(table)

		// Two digits just outgrow the ID header, where an urgency of 0.0 leaves Urgency at its header.
		let narrow = (1 ... 12).map { storedTask($0, "Task \($0)", workingSetID: $0) }
		try await loadTasks(narrow, into: store, table: table)
		let narrowIDWidth = id.width
		#expect(narrowIDWidth > headerWidths.id)
		#expect(urgency.width == headerWidths.urgency)
		expectColumnsFill(table)

		let wide = storedTask(13, "Wide", workingSetID: 12_345, ["tag_wide": "", "tags": "wide"])
		try await loadTasks(narrow + [wide], into: store, table: table)
		let wideWidths = (id: id.width, urgency: urgency.width)
		#expect(wideWidths.id > narrowIDWidth)
		#expect(wideWidths.urgency > headerWidths.urgency)
		expectColumnsFill(table)

		table.sortDescriptors = [TaskSort(.id, order: .reverse).descriptor]
		await mainQueueCaughtUp()
		let cell = table.view(
			atColumn: table.column(withIdentifier: identifier(.id)),
			row: 0,
			makeIfNecessary: true,
		)
		try #require((cell as? NSTableCellView)?.textField?.stringValue == "12345")
		#expect(id.width == wideWidths.id)
		#expect(urgency.width == wideWidths.urgency)

		store.send(.binding(.set(\.searchText, "Task")))
		await mainQueueCaughtUp()
		try #require(table.numberOfRows == narrow.count)
		#expect(id.width == narrowIDWidth)
		#expect(urgency.width == headerWidths.urgency)
		expectColumnsFill(table)

		// With Description at its minimum, the wide row's width overflows the table, and must stop
		// once it's filtered away.
		let description = try #require(table.tableColumn(withIdentifier: identifier(.description)))
		let narrowedWidth = window.contentLayoutRect.width - (description.width - description.minWidth)
		window.setContentSize(NSSize(width: narrowedWidth, height: 400))
		window.layoutIfNeeded()
		expectColumnsFill(table)
		store.send(.binding(.set(\.searchText, "")))
		await mainQueueCaughtUp()
		try #require(table.numberOfRows == narrow.count + 1)
		store.send(.binding(.set(\.searchText, "Task")))
		await mainQueueCaughtUp()
		try #require(table.numberOfRows == narrow.count)
		expectColumnsFill(table)
	}

	@Test
	func `the new-task row takes the cursor and stays out of select all`() async throws {
		let autosaveName = "test:\(UUID())"
		defer {
			removeAutosave(autosaveName)
		}
		var state = ReplicaFeature.State(bookmark: Data())
		state.isReplicaOpen = true
		let (store, table, window) = try await tableLoadingTaskrc(
			autosaveName: autosaveName,
			state: state,
		)
		defer {
			withExtendedLifetime(window) {}
		}
		let seeds = 1 ... 3
		let tasks = seeds.map { storedTask($0, "Task \($0)", workingSetID: $0) }
		try await loadTasks(tasks, into: store, table: table)
		store.send(.newTaskButtonTapped)
		await mainQueueCaughtUp()
		try #require(table.numberOfRows == tasks.count + 1)
		#expect(window.firstResponder is NSText)

		table.selectAll(nil)

		#expect(table.selectedRowIndexes == IndexSet(1 ... tasks.count))
		#expect(store.selection == Set(seeds.map { UUID($0) }))
	}

	@Test
	func `restored layout draws columns in its order`() async throws {
		let autosaveName = "test:\(UUID())"
		defer {
			removeAutosave(autosaveName)
		}
		let (_, savingTable, _) = try await tableLoadingTaskrc(autosaveName: autosaveName)
		try #require(savingTable.tableColumn(withIdentifier: identifier(.tags))).isHidden = true
		try #require(savingTable.tableColumn(withIdentifier: identifier(.uda("size")))).isHidden = false
		savingTable.moveColumn(savingTable.column(withIdentifier: identifier(.due)), toColumn: 0)
		// Saved fitting the table, as a window saves it, so restoring it changes no column's width.
		savingTable.sizeToFit()

		let (_, restoredTable, _) = try await tableLoadingTaskrc(autosaveName: autosaveName)

		#expect(restoredTable.tableColumns.first?.identifier == identifier(.due))
		#expect(restoredTable.tableColumn(withIdentifier: identifier(.uda("size")))?.isHidden == false)
		// Where the header and cells draw: each shown column right after the one before it.
		var edge = restoredTable.rect(ofColumn: 0).minX
		for (index, column) in restoredTable.tableColumns.enumerated() {
			let rect = restoredTable.rect(ofColumn: index)
			guard !column.isHidden else {
				#expect(rect.width == 0, "\(column.identifier.rawValue)")
				continue
			}
			#expect(rect.minX == edge, "\(column.identifier.rawValue)")
			#expect(rect.width > 0, "\(column.identifier.rawValue)")
			edge = rect.maxX
		}
	}
}

/// The keys AppKit saves a table's columns and sort under, each followed by its autosave name.
private let autosaveKeyPrefixes = ["NSTableView Columns v3", "NSTableView Sort Ordering v2"]

private let now = Date(timeIntervalSince1970: 1_790_000_000)

/// A Taskrc defining a UDA, and a tag whose urgency is wider than the Urgency header, attached from
/// a file so loading it doesn't offer the Taskrc hint.
private let sizedTaskrc = attachedTaskrc("""
	uda.size.type=string
	uda.size.values=S,M,L
	urgency.user.tag.wide.coefficient=-12345
	""")

/// The Description column as the rows in view show it.
@MainActor
private func descriptions(in table: NSTableView) -> [String?] {
	let column = table.column(withIdentifier: identifier(.description))
	return (0 ..< table.numberOfRows).map { row in
		let cell = table.view(atColumn: column, row: row, makeIfNecessary: false) as? NSTableCellView
		return cell?.textField?.stringValue
	}
}

/// Expects the shown columns to fill the table's width exactly, so there's no gap after the last
/// and no horizontal scroller.
@MainActor
private func expectColumnsFill(
	_ table: NSTableView,
	sourceLocation: SourceLocation = #_sourceLocation,
) {
	let lastShown = table.tableColumns.lastIndex { !$0.isHidden } ?? 0
	let clipWidth = table.enclosingScrollView?.contentView.bounds.width
	#expect(table.frame.width == clipWidth, sourceLocation: sourceLocation)
	// The inset style pads the columns equally at both edges.
	#expect(
		table.bounds.width - table.rect(ofColumn: lastShown).maxX == table.rect(ofColumn: 0).minX,
		sourceLocation: sourceLocation,
	)
}

private func identifier(_ column: TaskColumn) -> NSUserInterfaceItemIdentifier {
	NSUserInterfaceItemIdentifier(column.identifier)
}

@MainActor
private func loadTasks(
	_ tasks: [StoredTask],
	into store: StoreOf<ReplicaFeature>,
	table: NSTableView,
) async throws {
	store.send(.tasksLoaded(TaskSnapshot(readIndex: store.readIndex + 1, tasks: tasks)))
	await mainQueueCaughtUp()
	try #require(table.numberOfRows == tasks.count)
}

private func removeAutosave(_ autosaveName: String) {
	for prefix in autosaveKeyPrefixes {
		UserDefaults.standard.removeObject(forKey: "\(prefix) \(autosaveName)")
	}
}

private func storedTask(
	_ seed: Int,
	_ description: String,
	workingSetID: Int,
	_ properties: [String: String] = [:],
) -> StoredTask {
	StoredTask(
		properties: properties.merging([
			"description": description,
			"entry": String(Int(now.timeIntervalSince1970)),
			"status": "pending",
		]) { $1 },
		uuid: UUID(seed).uuidString.lowercased(),
		workingSetID: workingSetID,
	)
}

/// A table laid out in a window before its Taskrc loads, as a window opening on a Replica is, once
/// the Taskrc has loaded and the table has restored its layout. The window keeps the controller,
/// and so the table's data source, alive.
@MainActor
private func tableLoadingTaskrc(
	autosaveName: String,
	state: ReplicaFeature.State = ReplicaFeature.State(bookmark: Data()),
) async throws -> (store: StoreOf<ReplicaFeature>, table: NSTableView, window: NSWindow) {
	let store = Store(initialState: state) {
		ReplicaFeature()
	} withDependencies: {
		$0.date.now = now
		$0.timeZone = .gmt
	}
	let controller = TaskTableController(autosaveName: autosaveName, store: store)
	let window = NSWindow(
		contentRect: NSRect(x: 0, y: 0, width: 900, height: 400),
		styleMask: [.titled],
		backing: .buffered,
		defer: false,
	)
	window.contentViewController = controller
	// Setting the controller sized the window to its view, which starts empty.
	window.setContentSize(NSSize(width: 900, height: 400))
	window.layoutIfNeeded()
	let scrollView = try #require(controller.view as? NSScrollView)
	let table = try #require(scrollView.documentView as? NSTableView)
	store.send(.taskrcLoaded(sizedTaskrc))
	await mainQueueCaughtUp()
	try #require(table.autosaveName != nil)
	return (store, table, window)
}
