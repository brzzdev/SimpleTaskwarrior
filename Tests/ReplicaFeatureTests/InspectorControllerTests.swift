import AppKit
import ComposableArchitecture
import Foundation
import Models
import ReplicaClient
@testable import ReplicaFeature
import Taskrc
import Testing

@MainActor
struct InspectorControllerTests {
	@Test
	func `selecting a task taller than the pane keeps the windows frame`() async throws {
		let task = Models.Task(
			description: "Read a book",
			id: UUID(0),
			status: .pending,
			workingSetID: 4,
		)
		let row = try #require(
			TaskRow(isBlocked: false, task: task, udaColumns: [], urgency: 0, at: now),
		)
		var state = ReplicaFeature.State(bookmark: Data(), directory: URL(filePath: "/tmp"))
		state.allRows = [row]
		let store = Store(initialState: state) { ReplicaFeature() }
		let inspector = withDependencies {
			$0.timeZone = .gmt
		} operation: {
			InspectorController(store: store)
		}
		let window = NSWindow(
			contentRect: NSRect(origin: .zero, size: paneSize),
			styleMask: [.resizable, .titled],
			backing: .buffered,
			defer: false,
		)
		window.contentViewController = inspector
		// Setting the controller sized the window to its view, which starts empty.
		window.setContentSize(paneSize)
		window.layoutIfNeeded()
		let frame = window.frame
		let scrollView = try #require(
			inspector.view.subviews.first { $0 is NSScrollView } as? NSScrollView,
		)
		let form = try #require(scrollView.documentView)

		store.send(.binding(.set(\.selection, [task.id])))
		await mainQueueCaughtUp()
		window.layoutIfNeeded()
		try #require(form.frame.height > paneSize.height)

		#expect(window.frame == frame)
	}

	@Test
	func `a date UDA's editor reads the time zone the inspector was made in`() async throws {
		var task = Models.Task(
			description: "Read a book",
			id: UUID(0),
			status: .pending,
			workingSetID: 4,
		)
		task.properties["review"] = "1790000000"
		let row = try #require(
			TaskRow(isBlocked: false, task: task, udaColumns: [], urgency: 0, at: now),
		)
		var state = ReplicaFeature.State(bookmark: Data(), directory: URL(filePath: "/tmp"))
		state.allRows = [row]
		state.udaColumns = [UDAColumn(label: "Review", name: "review", type: .date, values: [])]
		let store = Store(initialState: state) { ReplicaFeature() }
		let auckland = try #require(TimeZone(identifier: "Pacific/Auckland"))
		let inspector = withDependencies {
			$0.timeZone = auckland
		} operation: {
			InspectorController(store: store)
		}
		let window = NSWindow(
			contentRect: NSRect(origin: .zero, size: paneSize),
			styleMask: [.titled],
			backing: .buffered,
			defer: false,
		)
		window.contentViewController = inspector

		store.send(.binding(.set(\.selection, [task.id])))
		await mainQueueCaughtUp()
		let reviewField = descendants(of: inspector.view)
			.first { $0.identifier?.rawValue == "review" }
			.flatMap { descendants(of: $0).lazy.compactMap { $0 as? NSTextField } }?
			.first(where: \.isEditable)
		let field = try #require(reviewField)
		window.makeFirstResponder(field)

		#expect(field.stringValue == "2026-09-22T02:13:20")
	}

	@Test
	func `an edit dropped as the selection narrows writes nothing`() async throws {
		func stored(_ seed: Int, project: String, status: String) -> StoredTask {
			StoredTask(
				properties: ["description": "Read a book", "project": project, "status": status],
				uuid: UUID(seed).uuidString,
				workingSetID: nil,
			)
		}
		let work = stored(1, project: "work", status: "pending")
		var state = ReplicaFeature.State(bookmark: Data(), directory: URL(filePath: "/tmp"))
		state.selection = [UUID(0), UUID(1)]
		let store = Store(initialState: state) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}
		store.send(
			.tasksLoaded(
				TaskSnapshot(readIndex: 0, tasks: [stored(0, project: "home", status: "pending"), work]),
			),
		)
		let inspector = withDependencies {
			$0.timeZone = .gmt
		} operation: {
			InspectorController(store: store)
		}
		let window = NSWindow(
			contentRect: NSRect(origin: .zero, size: paneSize),
			styleMask: [.titled],
			backing: .buffered,
			defer: false,
		)
		window.contentViewController = inspector
		await mainQueueCaughtUp()
		let projectField = try #require(
			descendants(of: inspector.view)
				.lazy
				.compactMap { $0 as? NSTextField }
				.first { $0.placeholderString == "Multiple Values" },
		)
		window.makeFirstResponder(projectField)
		try #require(projectField.currentEditor()).insertText("e")

		// The CLI completes one of the two while the field is being edited.
		store.send(
			.tasksLoaded(
				TaskSnapshot(readIndex: 1, tasks: [stored(0, project: "home", status: "completed"), work]),
			),
		)
		await mainQueueCaughtUp()
		try #require(projectField.stringValue == "work")
		window.makeFirstResponder(nil)

		#expect(store.writeProgress == nil)
	}
}

@MainActor
private func descendants(of view: NSView) -> [NSView] {
	view.subviews.flatMap { [$0] + descendants(of: $0) }
}

private let now = Date(timeIntervalSince1970: 1_790_000_000)

/// Shorter than the inspector's form for a task, so the form has to scroll.
private let paneSize = NSSize(width: 270, height: 300)
