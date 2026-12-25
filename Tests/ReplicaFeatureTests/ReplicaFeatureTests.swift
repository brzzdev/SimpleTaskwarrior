import BookmarkClient
import ComposableArchitecture
import Foundation
import Models
import ReplicaClient
@testable import ReplicaFeature
import Taskrc
import TaskrcClient
import Testing
import TestSupport

@MainActor
struct ReplicaFeatureTests {
	@Test
	func `bookmark changes from another window reload the taskrc`() async {
		let (changes, continuation) = AsyncStream<Void>.makeStream()
		let pairedTaskrc = LockIsolated<URL?>(nil)
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.changes = { changes }
			$0.bookmarkClient.taskrc = { _ in pairedTaskrc.value }
			$0.date.now = now
			$0.taskrcClient.load = { taskrc, _ in
				.finished(yielding: TaskrcClient.Loaded(taskrc: .defaults, url: taskrc()))
			}
			$0.timeZone = .gmt
		}
		await store.send(.directoryResolved(replicaDirectory)) {
			$0.directory = replicaDirectory
		}
		await store.receive(\.taskrcLoaded) {
			$0.$hasShownTaskrcHint.withLock { $0 = true }
			$0.isTaskrcHintPresented = true
			$0.taskrc = TaskrcClient.Loaded(taskrc: .defaults, url: nil)
		}

		pairedTaskrc.setValue(taskrcFile)
		continuation.yield()
		await store.receive(\.pairingChanged)
		await store.receive(\.taskrcLoaded) {
			$0.isTaskrcHintPresented = false
			$0.taskrc?.url = taskrcFile
		}

		continuation.finish()
		await store.finish()
	}

	@Test
	func `bulk done asks once listing every chain it repairs`() async throws {
		// Beta and Beta 2 each break a chain of their own.
		let tasks = chain() + chain(from: 3, suffix: " 2")
		let initialState = try loadedState(tasks, selection: [UUID(1), UUID(4)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}

		await store.send(.doneButtonTapped) {
			$0.chainRepairPrompt = ReplicaFeature.ChainRepairPrompt(
				command: .done,
				ids: [UUID(1), UUID(4)],
				message: """
					“Alpha” would depend on “Gamma” instead of “Beta”.
					“Alpha 2” would depend on “Gamma 2” instead of “Beta 2”.
					""",
				title: "Repair 2 Dependency Chains?",
			)
		}
	}

	@Test
	func `bulk delete of instances asks once for each series`() async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		let bins = series(3, "Take out bins", instances: [4])
		var initialState = try loadedState(
			plants.instances + bins.instances,
			selection: [UUID(1), UUID(2), UUID(4)],
		)
		initialState.storedTasks += [plants.template, bins.template]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}

		await store.send(.deleteButtonTapped) {
			$0.seriesPrompt = ReplicaFeature.SeriesPrompt(
				choices: [
					ReplicaFeature.SeriesPrompt.Choice(description: "Water plants", id: UUID(0)),
					ReplicaFeature.SeriesPrompt.Choice(description: "Take out bins", id: UUID(3)),
				],
				command: .delete,
				ids: [UUID(1), UUID(2), UUID(4)],
			)
		}
	}

	@Test
	func `bulk edits name their undo point after the tasks they change`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1, ["tag_home": "x"])
		let dog = storedTask(1, "Walk the dog", workingSetID: 2)
		let plans = LockIsolated<[WritePlan]>([])
		let undoNames = LockIsolated<[String]>([])
		let initialState = try loadedState([milk, dog], selection: [UUID(0), UUID(1)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, name, _ in
				plans.withValue { $0.append(plan) }
				undoNames.withValue { $0.append(name) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([milk, dog]))
			}
			$0.timeZone = .gmt
		}
		// The table's reads are other tests' business: this one is about the plans.
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.inspectorFieldSubmitted([UUID(0), UUID(1)], .set("project", .string("Home"))))
		await store.receive(\.writeCommitted)
		await store.send(.inspectorFieldSubmitted([UUID(0), UUID(1)], .addTags(["errand", "shop"])))
		await store.receive(\.writeCommitted)
		// Only Buy milk has it.
		await store.send(.tagRemoveButtonTapped([UUID(0), UUID(1)], tag: "home"))
		await store.receive(\.writeCommitted)

		#expect(
			undoNames.value == ["Change Project of 2 Tasks", "Add Tags to 2 Tasks", "Remove Tag"],
		)
		#expect(
			try plans.value.last == planner.plan(
				.edit([UUID(0), UUID(1)], .removeTag("home")),
				tasks: [UUID(0): milk.properties, UUID(1): dog.properties],
				at: now,
			),
		)
		await store.finish()
	}

	@Test
	func `bulk tag removal queued behind an add takes the tag from every task the add tagged`(
	) async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1, ["tag_home": "x"])
		let dog = storedTask(1, "Walk the dog", workingSetID: 2)
		let dogHome = storedTask(1, "Walk the dog", workingSetID: 2, ["tag_home": "x"])
		let (commits, commit) = AsyncStream<Void>.makeStream()
		let plans = LockIsolated<[WritePlan]>([])
		let undoNames = LockIsolated<[String]>([])
		let initialState = try loadedState([milk, dog], selection: [UUID(0), UUID(1)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, name, _ in
				plans.withValue { $0.append(plan) }
				undoNames.withValue { $0.append(name) }
				for await _ in commits {
					break
				}
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([milk, dogHome]))
			}
			$0.timeZone = .gmt
		}
		// The table's reads are other tests' business: this one is about the plans.
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.inspectorFieldSubmitted([UUID(0), UUID(1)], .addTags(["home"])))
		// Walk the dog doesn't have it yet, but will once the add ahead of it commits.
		await store.send(.tagRemoveButtonTapped([UUID(0), UUID(1)], tag: "home")) {
			$0.queuedWrites = [.edit([UUID(0), UUID(1)], .removeTag("home"))]
		}
		commit.yield()
		await store.receive(\.writeCommitted)
		commit.yield()
		await store.receive(\.writeCommitted)

		#expect(undoNames.value == ["Add Tag to 2 Tasks", "Remove Tag from 2 Tasks"])
		#expect(
			try plans.value.last == planner.plan(
				.edit([UUID(0), UUID(1)], .removeTag("home")),
				tasks: [UUID(0): milk.properties, UUID(1): dogHome.properties],
				at: now,
			),
		)
		commit.finish()
		await store.finish()
	}

	@Test
	func `bulk tag removal writes every selected task at once and keeps them until selection changes`(
	) async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1, ["tag_home": "x"])
		let dog = storedTask(1, "Walk the dog", workingSetID: 2, ["tag_home": "x"])
		let cat = storedTask(2, "Feed the cat", workingSetID: 3, ["tag_home": "x"])
		let milkUntagged = storedTask(0, "Buy milk", workingSetID: 1)
		let dogUntagged = storedTask(1, "Walk the dog", workingSetID: 2)
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState([milk, dog, cat], selection: [UUID(0), UUID(1)])
		initialState.sidebarSelection = [.tag("home"), .view(.pending)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([milkUntagged, dogUntagged, cat]))
			}
			$0.timeZone = .gmt
		}

		await store.send(.tagRemoveButtonTapped([UUID(0), UUID(1)], tag: "home")) {
			$0.keptTasks = [UUID(0), UUID(1)]
			$0.writeProgress = .running
		}
		// Untagged, they're no longer in the sidebar's tag, yet they stay, selected.
		await store.receive(\.tasksLoaded) {
			$0.allRows = try [row(cat, urgency: 0.8), row(milkUntagged), row(dogUntagged)]
			$0.rows = try [row(cat, urgency: 0.8), row(milkUntagged), row(dogUntagged)]
			$0.storedTasks = [milkUntagged, dogUntagged, cat]
		}
		await store.receive(\.writeCommitted) {
			$0.writeProgress = nil
		}
		#expect(
			try plans.value == [
				planner.plan(
					.edit([UUID(0), UUID(1)], .removeTag("home")),
					tasks: [UUID(0): milk.properties, UUID(1): dog.properties, UUID(2): cat.properties],
					at: now,
				),
			],
		)

		await store.send(.binding(.set(\.selection, [UUID(2)]))) {
			$0.inspectedTask = UUID(2)
			$0.keptTasks = []
			$0.rows = try [row(cat, urgency: 0.8)]
			$0.selection = [UUID(2)]
		}
		await store.finish()
	}

	@Test
	func `chain repair prompt holds back every other write`() throws {
		var state = try loadedState(chain(), selection: [UUID(1)])
		state.redoName = "Complete Task"
		state.undoName = "Complete Task"
		#expect(state.canCreateTask)
		#expect(state.canRedo)
		#expect(state.canUndo)

		state.chainRepairPrompt = ReplicaFeature.ChainRepairPrompt(
			command: .done,
			ids: [UUID(1)],
			message: "",
			title: "",
		)

		#expect(!state.canCreateTask)
		#expect(!state.canRedo)
		#expect(!state.canUndo)
		#expect(state.enabledCommands.isEmpty)
	}

	@Test
	func `commands are enabled only when they apply to every selected task`() throws {
		let pending = storedTask(0, "Buy milk", workingSetID: 1)
		let active = storedTask(
			1,
			"Walk the dog",
			workingSetID: 2,
			["start": String(Int(now.timeIntervalSince1970))],
		)
		let completed = storedTask(2, "File taxes", status: "completed", workingSetID: nil)
		var state = try loadedState([pending, active, completed])

		#expect(state.enabledCommands.isEmpty)

		state.selection = [UUID(0), UUID(1)]
		#expect(state.enabledCommands == [.delete, .done, .snooze, .startStop])
		#expect(!state.isStopping)

		state.selection = [UUID(1)]
		#expect(state.isStopping)

		state.selection = [UUID(2)]
		#expect(state.enabledCommands == [.delete, .markPending])

		state.selection = [UUID(0), UUID(2)]
		#expect(state.enabledCommands == [.delete])

		state.isNewTaskRowPresented = true
		#expect(state.enabledCommands.isEmpty)

		state.isNewTaskRowPresented = false
		state.writeProgress = .running
		#expect(state.enabledCommands.isEmpty)
	}

	@Test
	func `unsnooze is enabled only where a selected task is waiting`() throws {
		let pending = storedTask(0, "Buy milk", workingSetID: 1)
		let waiting = storedTask(1, "Walk the dog", workingSetID: 2, ["wait": "1790600000"])
		let completed = storedTask(2, "File taxes", status: "completed", workingSetID: nil)
		var state = try loadedState([pending, waiting, completed])

		#expect(!state.enabledCommands.contains(.snooze))
		#expect(!state.canUnsnooze)

		state.selection = [UUID(0)]
		#expect(state.enabledCommands.contains(.snooze))
		#expect(!state.canUnsnooze)

		state.selection = [UUID(0), UUID(1)]
		#expect(state.enabledCommands.contains(.snooze))
		#expect(state.canUnsnooze)

		state.selection = [UUID(1), UUID(2)]
		#expect(!state.enabledCommands.contains(.snooze))
		#expect(!state.canUnsnooze)

		state.selection = [UUID(1)]
		state.writeProgress = .running
		#expect(!state.canUnsnooze)
	}

	@Test
	func `snoozing tasks until tomorrow moves them to waiting in one undo point`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let dog = storedTask(1, "Walk the dog", workingSetID: 2)
		let plans = LockIsolated<[WritePlan]>([])
		let undoNames = LockIsolated<[String]>([])
		var initialState = try loadedState([milk, dog], selection: [UUID(0), UUID(1)])
		initialState.sidebarSelection = [.view(.pending)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = applying([milk, dog], plans: plans, undoNames: undoNames)
			$0.timeZone = .gmt
		}
		// The table's reads are other tests' business: this one is about where the tasks land.
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.snoozeMenuItemSelected(.tomorrow))
		await store.receive(\.writeCommitted)

		#expect(plans.value.count == 1)
		#expect(undoNames.value == ["Change Wait Date of 2 Tasks"])
		// The start of 22 September 2026, the day after `now`, in GMT.
		#expect(store.state.storedTasks.map { $0.properties["wait"] } == ["1790035200", "1790035200"])
		#expect(store.state.rows.isEmpty)
		#expect(store.state.selection.isEmpty)
		#expect(store.state.sidebar.views.map(\.count) == [0, 2, 0, 0])
		await store.finish()
	}

	@Test
	func `snoozing a task an edit kept drops it from pending once it commits`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState([milk], selection: [UUID(0)])
		initialState.sidebarSelection = [.view(.pending)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = applying([milk], plans: plans)
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.inspectorFieldSubmitted([UUID(0)], .set("project", .string("Home"))))
		await store.receive(\.writeCommitted)
		#expect(store.state.keptTasks == [UUID(0)])

		await store.send(.snoozeMenuItemSelected(.tomorrow))
		await store.receive(\.writeCommitted)

		#expect(store.state.keptTasks.isEmpty)
		#expect(store.state.rows.isEmpty)
		#expect(store.state.sidebar.views.map(\.count) == [0, 1, 0, 0])
		await store.finish()
	}

	@Test
	func `a snooze that fails keeps what an edit kept`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let edited = storedTask(0, "Buy milk", workingSetID: 1, ["project": "Home"])
		let attempts = LockIsolated(0)
		var initialState = try loadedState([milk], selection: [UUID(0)])
		initialState.sidebarSelection = [.view(.pending)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { _, _, _ in
				let attempt = attempts.withValue {
					$0 += 1
					return $0
				}
				guard attempt == 1 else {
					throw ReplicaError.failed("The disk is full.")
				}
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([edited]))
			}
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.inspectorFieldSubmitted([UUID(0)], .set("project", .string("Home"))))
		await store.receive(\.writeCommitted)
		await store.send(.snoozeMenuItemSelected(.tomorrow))
		await store.receive(\.writeFailed)
		await store.send(.writeFailureDismissed)

		#expect(store.state.keptTasks == [UUID(0)])
		#expect(Array(store.state.rows.ids) == [UUID(0)])
		await store.finish()
	}

	@Test
	func `snoozing until a custom date writes it as the inspectors wait would`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let plans = LockIsolated<[WritePlan]>([])
		let initialState = try loadedState([milk], selection: [UUID(0)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = applying([milk], plans: plans)
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.customSnoozeDateSubmitted("3d"))
		await store.receive(\.writeCommitted)

		#expect(
			try plans.value == [
				planner.plan(
					.edit([UUID(0)], .setInput("wait", text: "3d")),
					tasks: properties(of: [milk]),
					at: now,
				),
			],
		)
		#expect(store.state.storedTasks.first?.properties["wait"] == "1790259200")
		await store.finish()
	}

	@Test
	func `snoozing an instance changes only it like any date but until`() async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState(plants.instances, selection: [UUID(1)])
		initialState.storedTasks.append(plants.template)
		let stored = initialState.storedTasks
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = applying(stored, plans: plans)
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.snoozeMenuItemSelected(.nextWeek))
		await store.receive(\.writeCommitted)

		#expect(
			try plans.value == [
				planner.plan(
					.edit([UUID(1)], .setInput("wait", text: "monday")),
					tasks: properties(of: stored),
					at: now,
				),
			],
		)
		await store.finish()
	}

	@Test
	func `snooze and unsnooze do nothing where the selection is closed`() async throws {
		let completed = storedTask(0, "File taxes", status: "completed", workingSetID: nil)
		let initialState = try loadedState([completed], selection: [UUID(0)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		}

		await store.send(.snoozeMenuItemSelected(.tomorrow))
		await store.send(.customSnoozeDateSubmitted("3d"))
		await store.send(.unsnoozeMenuItemSelected)
	}

	@Test
	func `unsnoozing clears the wait of the selected waiting tasks and returns them to pending`(
	) async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let dog = storedTask(1, "Walk the dog", workingSetID: 2, ["wait": "1790600000"])
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState([milk, dog], selection: [UUID(0), UUID(1)])
		initialState.sidebarSelection = [.view(.pending), .view(.waiting)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = applying([milk, dog], plans: plans)
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.unsnoozeMenuItemSelected)
		await store.receive(\.writeCommitted)

		// Only Walk the dog was waiting.
		#expect(
			try plans.value == [
				planner.plan(
					.edit([UUID(1)], .setInput("wait", text: "")),
					tasks: properties(of: [milk, dog]),
					at: now,
				),
			],
		)
		#expect(store.state.storedTasks.allSatisfy { $0.properties["wait"] == nil })
		#expect(store.state.sidebar.views.map(\.count) == [2, 0, 0, 0])
		await store.finish()
	}

	@Test
	func `copy description copies the selected tasks one per line in the tables order`() throws {
		var state = try loadedState([
			storedTask(2, "File taxes", workingSetID: 3),
			storedTask(0, "Buy milk", workingSetID: 1),
			storedTask(1, "Walk the dog", workingSetID: 2),
		])

		#expect(state.selectedDescriptions == nil)

		state.selection = [UUID(0)]
		#expect(state.selectedDescriptions == "Buy milk")

		state.selection = [UUID(0), UUID(1), UUID(2)]
		#expect(state.selectedDescriptions == "File taxes\nBuy milk\nWalk the dog")
	}

	@Test
	func `done that breaks a chain asks before repairing it`() async throws {
		let tasks = chain()
		let plans = LockIsolated<[WritePlan]>([])
		let initialState = try loadedState(tasks, selection: [UUID(1)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(tasks))
			}
			$0.timeZone = .gmt
		}
		let prompt = ReplicaFeature.ChainRepairPrompt(
			command: .done,
			ids: [UUID(1)],
			message: "“Alpha” would depend on “Gamma” instead of “Beta”.",
			title: "Repair the Dependency Chain?",
		)

		await store.send(.doneButtonTapped) {
			$0.chainRepairPrompt = prompt
		}
		await store.send(.chainRepairDismissed) {
			$0.chainRepairPrompt = nil
		}
		#expect(plans.value.isEmpty)

		await store.send(.doneButtonTapped) {
			$0.chainRepairPrompt = prompt
		}
		await store.send(.repairChainButtonTapped) {
			$0.chainRepairPrompt = nil
			$0.leavingTasks = [UUID(1)]
			$0.rows = try [row(tasks[0]), row(tasks[2])]
			$0.selection = []
			$0.writeProgress = .running
		}
		// The table's reads are other tests' business: this one is about the plan.
		store.exhaustivity = .off(showSkippedAssertions: false)
		await store.receive(\.writeCommitted)
		#expect(
			try plans.value == [
				planner.plan(
					.complete([UUID(1)], chains: .repair),
					tasks: [
						UUID(0): tasks[0].properties,
						UUID(1): tasks[1].properties,
						UUID(2): tasks[2].properties,
					],
					at: now,
				),
			],
		)
		await store.finish()
	}

	@Test
	func `delete of an instance asks whether to take its series`() async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		let plans = LockIsolated<[WritePlan]>([])
		let undoNames = LockIsolated<[String]>([])
		var initialState = try loadedState(plants.instances, selection: [UUID(1)])
		initialState.storedTasks.append(plants.template)
		let stored = initialState.storedTasks
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, name, _ in
				plans.withValue { $0.append(plan) }
				undoNames.withValue { $0.append(name) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(stored))
			}
			$0.timeZone = .gmt
		}

		await store.send(.deleteButtonTapped) {
			$0.seriesPrompt = ReplicaFeature.SeriesPrompt(
				choices: [ReplicaFeature.SeriesPrompt.Choice(description: "Water plants", id: UUID(0))],
				command: .delete,
				ids: [UUID(1)],
			)
		}
		await store.send(.seriesChoiceChanged(UUID(0), includesSeries: true)) {
			$0.seriesPrompt?.choices[id: UUID(0)]?.includesSeries = true
		}
		await store.send(.seriesDeleteButtonTapped) {
			// Everything the Delete takes, the hidden template included.
			$0.leavingTasks = [UUID(0), UUID(1), UUID(2)]
			$0.rows = []
			$0.selection = []
			$0.seriesPrompt = nil
			$0.writeProgress = .running
		}
		// The table's reads are other tests' business: this one is about the plan.
		store.exhaustivity = .off(showSkippedAssertions: false)
		await store.receive(\.writeCommitted)
		#expect(
			try plans.value == [
				planner.plan(
					.delete([UUID(1)], chains: .leave, series: [UUID(0)]),
					tasks: properties(of: stored),
					at: now,
				),
			],
		)
		#expect(undoNames.value == ["Delete Series"])
		await store.finish()
	}

	/// `task delete` asks only under `prompt`, and reads anything else as a boolean.
	@Test(arguments: [("no", false), ("yes", true)])
	func `delete of an instance follows the taskrc without asking`(
		confirmation: String,
		deletesSeries: Bool,
	) async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		let taskrc = Taskrc(path: taskrcFile.path(), environment: .fixture) { path in
			Taskrc.File(contents: "recurrence.confirmation=\(confirmation)", realPath: path)
		}
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState(plants.instances, selection: [UUID(1)])
		initialState.storedTasks.append(plants.template)
		let stored = initialState.storedTasks
		initialState.taskrc = TaskrcClient.Loaded(taskrc: taskrc, url: taskrcFile)
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(stored))
			}
			$0.timeZone = .gmt
		}
		// The table's reads are other tests' business: this one is about the plan.
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.deleteButtonTapped)
		await store.receive(\.writeCommitted)

		#expect(
			try plans.value == [
				WritePlanner(taskrc: taskrc, timeZone: .gmt).plan(
					.delete([UUID(1)], chains: .leave, series: deletesSeries ? [UUID(0)] : []),
					tasks: properties(of: stored),
					at: now,
				),
			],
		)
		await store.finish()
	}

	@Test
	func `deleting a series asks about the chains its siblings break`() async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		let uuid = { (seed: Int) in UUID(seed).uuidString.lowercased() }
		// Alpha depends on the sibling, which depends on Gamma.
		var instances = plants.instances
		instances[1].properties.merge(["dep_\(uuid(4))": "x", "depends": uuid(4)]) { $1 }
		let alpha = storedTask(3, "Alpha", workingSetID: 4, ["dep_\(uuid(2))": "x", "depends": uuid(2)])
		let gamma = storedTask(4, "Gamma", workingSetID: 5)
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState(instances + [alpha, gamma], selection: [UUID(1)])
		initialState.storedTasks.append(plants.template)
		let stored = initialState.storedTasks
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(stored))
			}
			$0.timeZone = .gmt
		}

		// Deleting only the instance breaks no chain.
		await store.send(.deleteButtonTapped) {
			$0.seriesPrompt = ReplicaFeature.SeriesPrompt(
				choices: [ReplicaFeature.SeriesPrompt.Choice(description: "Water plants", id: UUID(0))],
				command: .delete,
				ids: [UUID(1)],
			)
		}
		await store.send(.seriesChoiceChanged(UUID(0), includesSeries: true)) {
			$0.seriesPrompt?.chainRepairMessage =
				"“Alpha” would depend on “Gamma” instead of “Water plants”."
			$0.seriesPrompt?.choices[id: UUID(0)]?.includesSeries = true
		}
		await store.send(.repairChainsCheckboxChanged(repairsChains: false)) {
			$0.seriesPrompt?.repairsChains = false
		}
		// The table's reads are other tests' business: this one is about the plan.
		store.exhaustivity = .off(showSkippedAssertions: false)
		await store.send(.seriesDeleteButtonTapped)
		await store.receive(\.writeCommitted)

		#expect(
			try plans.value == [
				planner.plan(
					.delete([UUID(1)], chains: .leave, series: [UUID(0)]),
					tasks: properties(of: stored),
					at: now,
				),
			],
		)
		await store.finish()
	}

	@Test
	func `bulk edit of instances asks once for each series and writes the choices`() async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		let bins = series(3, "Take out bins", instances: [4])
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState(
			plants.instances + bins.instances,
			selection: [UUID(1), UUID(2), UUID(4)],
		)
		initialState.storedTasks += [plants.template, bins.template]
		let stored = initialState.storedTasks
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(stored))
			}
			$0.timeZone = .gmt
		}
		let edit = TaskEdit.set("project", .string("Home"))
		let ids = [UUID(1), UUID(2), UUID(4)]

		await store.send(.inspectorFieldSubmitted(ids, edit)) {
			$0.keptTasks = Set(ids)
			$0.seriesPrompt = ReplicaFeature.SeriesPrompt(
				choices: [
					ReplicaFeature.SeriesPrompt.Choice(description: "Water plants", id: UUID(0)),
					ReplicaFeature.SeriesPrompt.Choice(description: "Take out bins", id: UUID(3)),
				],
				command: .edit(edit),
				ids: ids,
			)
		}
		await store.send(.seriesChoiceChanged(UUID(3), includesSeries: true)) {
			$0.seriesPrompt?.choices[id: UUID(3)]?.includesSeries = true
		}
		// The table's reads are other tests' business: this one is about the plan.
		store.exhaustivity = .off(showSkippedAssertions: false)
		await store.send(.seriesChangeButtonTapped)
		await store.receive(\.writeCommitted)

		#expect(
			try plans.value == [
				planner.plan(.edit(ids, edit, series: [UUID(3)]), tasks: properties(of: stored), at: now),
			],
		)
		await store.finish()
	}

	/// The inspector sends a value a task already shows, and a date never takes the Series.
	@Test(arguments: [
		TaskEdit.set("description", .string("Water plants")),
		.setInput("due", text: "2030-01-01"),
	])
	func `edit that leaves the series alone asks nothing`(edit: TaskEdit) async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState(plants.instances, selection: [UUID(1)])
		initialState.storedTasks.append(plants.template)
		let stored = initialState.storedTasks
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(stored))
			}
			$0.timeZone = .gmt
		}
		// The table's reads are other tests' business: this one is about the plan.
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.inspectorFieldSubmitted([UUID(1)], edit))
		await store.receive(\.writeCommitted)

		#expect(
			try plans.value == [
				planner.plan(.edit([UUID(1)], edit), tasks: properties(of: stored), at: now),
			],
		)
		await store.finish()
	}

	/// As `task modify` reads it: only `prompt` asks.
	@Test(arguments: [("no", false), ("yes", true)])
	func `edit of an instance follows the taskrc without asking`(
		confirmation: String,
		includesSeries: Bool,
	) async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		let taskrc = Taskrc(path: taskrcFile.path(), environment: .fixture) { path in
			Taskrc.File(contents: "recurrence.confirmation=\(confirmation)", realPath: path)
		}
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState(plants.instances, selection: [UUID(1)])
		initialState.storedTasks.append(plants.template)
		let stored = initialState.storedTasks
		initialState.taskrc = TaskrcClient.Loaded(taskrc: taskrc, url: taskrcFile)
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(stored))
			}
			$0.timeZone = .gmt
		}
		// The table's reads are other tests' business: this one is about the plan.
		store.exhaustivity = .off(showSkippedAssertions: false)
		let edit = TaskEdit.addTags(["garden"])

		await store.send(.inspectorFieldSubmitted([UUID(1)], edit))
		await store.receive(\.writeCommitted)

		#expect(
			try plans.value == [
				WritePlanner(taskrc: taskrc, timeZone: .gmt).plan(
					.edit([UUID(1)], edit, series: includesSeries ? [UUID(0)] : []),
					tasks: properties(of: stored),
					at: now,
				),
			],
		)
		await store.finish()
	}

	/// As `task modify` offers it: the selected instance may already have the value its Series lacks,
	/// and a sibling the view hides is still in the Series.
	@Test
	func `edit of an instance asks where only its hidden sibling would change`() async throws {
		var plants = series(0, "Water plants", instances: [1, 2])
		plants.instances[0].properties.merge(["tag_garden": "x", "tags": "garden"]) { $1 }
		plants.template.properties.merge(["tag_garden": "x", "tags": "garden"]) { $1 }
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState([plants.instances[0]], selection: [UUID(1)])
		initialState.storedTasks += [plants.instances[1], plants.template]
		let stored = initialState.storedTasks
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(stored))
			}
			$0.timeZone = .gmt
		}
		let edit = TaskEdit.addTags(["garden"])

		await store.send(.inspectorFieldSubmitted([UUID(1)], edit)) {
			$0.keptTasks = [UUID(1)]
			$0.seriesPrompt = ReplicaFeature.SeriesPrompt(
				choices: [ReplicaFeature.SeriesPrompt.Choice(description: "Water plants", id: UUID(0))],
				command: .edit(edit),
				ids: [UUID(1)],
			)
		}
		await store.send(.seriesChoiceChanged(UUID(0), includesSeries: true)) {
			$0.seriesPrompt?.choices[id: UUID(0)]?.includesSeries = true
		}
		// The table's reads are other tests' business: this one is about the plan.
		store.exhaustivity = .off(showSkippedAssertions: false)
		await store.send(.seriesChangeButtonTapped)
		await store.receive(\.writeCommitted)

		let applied = try #require(plans.value.first).applied(to: properties(of: stored))
		#expect(applied[UUID(2)]?["tag_garden"] == "x")
		await store.finish()
	}

	/// A sibling can't depend on itself, so the Series can't take the edit, but it's still offered
	/// rather than quietly dropped.
	@Test
	func `edit of an instance the series cant take still asks`() async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		var initialState = try loadedState(plants.instances, selection: [UUID(1)])
		initialState.storedTasks.append(plants.template)
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}
		let edit = TaskEdit.addDependency(UUID(2))

		await store.send(.inspectorFieldSubmitted([UUID(1)], edit)) {
			$0.keptTasks = [UUID(1)]
			$0.seriesPrompt = ReplicaFeature.SeriesPrompt(
				choices: [ReplicaFeature.SeriesPrompt.Choice(description: "Water plants", id: UUID(0))],
				command: .edit(edit),
				ids: [UUID(1)],
			)
		}
	}

	/// Taking the Series reports why it can't, where `task` would refuse the whole command.
	@Test
	func `edit of an instance the series cant take fails where the taskrc takes it`() async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		let taskrc = Taskrc(path: taskrcFile.path(), environment: .fixture) { path in
			Taskrc.File(contents: "recurrence.confirmation=yes", realPath: path)
		}
		var initialState = try loadedState(plants.instances, selection: [UUID(1)])
		initialState.storedTasks.append(plants.template)
		initialState.taskrc = TaskrcClient.Loaded(taskrc: taskrc, url: taskrcFile)
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.inspectorFieldSubmitted([UUID(1)], .addDependency(UUID(2))))
		await store.receive(\.writeFailed) {
			$0.writeProgress = .failed(ReplicaFeature.WriteFailure(
				reason: WritePlanError.selfDependency(UUID(2)).localizedDescription,
				retry: nil,
				title: "Couldn't Add Dependency",
			))
		}
	}

	/// Asked as it starts, so an edit queued behind a running write asks once that write ends, and
	/// the edits queued behind the question wait for the answer.
	@Test
	func `edit queued behind a write asks about its series once it starts`() async throws {
		let plants = series(0, "Water plants", instances: [1, 2])
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState(plants.instances, selection: [UUID(1)])
		initialState.storedTasks.append(plants.template)
		initialState.writeProgress = .running
		let stored = initialState.storedTasks
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(stored))
			}
			$0.timeZone = .gmt
		}
		let project = TaskEdit.set("project", .string("Home"))
		let tag = TaskEdit.addTags(["garden"])

		await store.send(.inspectorFieldSubmitted([UUID(1)], project)) {
			$0.keptTasks = [UUID(1)]
			$0.queuedWrites = [.edit([UUID(1)], project)]
		}
		await store.send(.writeCommitted) {
			$0.queuedWrites = []
			$0.seriesPrompt = ReplicaFeature.SeriesPrompt(
				choices: [ReplicaFeature.SeriesPrompt.Choice(description: "Water plants", id: UUID(0))],
				command: .edit(project),
				ids: [UUID(1)],
			)
			$0.writeProgress = nil
		}
		await store.send(.inspectorFieldSubmitted([UUID(1)], tag)) {
			$0.queuedWrites = [.edit([UUID(1)], tag)]
		}
		// The table's reads are other tests' business: this one is about the plans.
		store.exhaustivity = .off(showSkippedAssertions: false)
		await store.send(.seriesChangeButtonTapped)
		await store.receive(\.writeCommitted)
		await store.send(.seriesChoiceChanged(UUID(0), includesSeries: true))
		await store.send(.seriesChangeButtonTapped)
		await store.receive(\.writeCommitted)

		let tasks = properties(of: stored)
		#expect(
			try plans.value == [
				planner.plan(.edit([UUID(1)], project), tasks: tasks, at: now),
				planner.plan(.edit([UUID(1)], tag, series: [UUID(0)]), tasks: tasks, at: now),
			],
		)
		await store.finish()
	}

	@Test
	func `done closes tasks in ID order whatever the table order`() async throws {
		let tasks = chain()
		// Gamma above Beta, as a sort by description descending would show them.
		let initialState = try loadedState(tasks.reversed(), selection: [UUID(1), UUID(2)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}

		// Beta first, while Gamma is open to take its dependent. Gamma first would leave Beta nothing
		// open to repair onto, so nothing to ask.
		await store.send(.doneButtonTapped) {
			$0.chainRepairPrompt = ReplicaFeature.ChainRepairPrompt(
				command: .done,
				ids: [UUID(1), UUID(2)],
				message: "“Alpha” would depend on “Gamma” instead of “Beta”.",
				title: "Repair the Dependency Chain?",
			)
		}
	}

	@Test
	func `done repairs a chain without asking where the taskrc says not to`() async throws {
		let tasks = chain()
		let taskrc = Taskrc(path: taskrcFile.path(), environment: .fixture) { path in
			Taskrc.File(contents: "dependency.confirmation=off", realPath: path)
		}
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState(tasks, selection: [UUID(1)])
		initialState.taskrc = TaskrcClient.Loaded(taskrc: taskrc, url: taskrcFile)
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(tasks))
			}
			$0.timeZone = .gmt
		}

		await store.send(.doneButtonTapped) {
			$0.leavingTasks = [UUID(1)]
			$0.rows = try [row(tasks[0]), row(tasks[2])]
			$0.selection = []
			$0.writeProgress = .running
		}
		// The table's reads are other tests' business: this one is about the plan.
		store.exhaustivity = .off(showSkippedAssertions: false)
		await store.receive(\.writeCommitted)
		#expect(plans.value.first?.repairedChains.map(\.blocked) == [[UUID(0)]])
		await store.finish()
	}

	@Test
	func `done completes the selected task and it leaves the list`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let dog = storedTask(1, "Walk the dog", workingSetID: 2)
		let milkDone = storedTask(0, "Buy milk", status: "completed", workingSetID: 1)
		let plans = LockIsolated<[WritePlan]>([])
		let undoNames = LockIsolated<[String]>([])
		let initialState = try loadedState([milk, dog], selection: [UUID(0)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, name, _ in
				plans.withValue { $0.append(plan) }
				undoNames.withValue { $0.append(name) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([milkDone, dog]))
			}
			$0.timeZone = .gmt
		}

		// It leaves before the write commits.
		await store.send(.doneButtonTapped) {
			$0.leavingTasks = [UUID(0)]
			$0.rows = try [row(dog)]
			$0.selection = []
			$0.writeProgress = .running
		}
		await store.receive(\.tasksLoaded) {
			$0.allRows = try [row(dog), row(milkDone)]
			$0.storedTasks = [milkDone, dog]
		}
		await store.receive(\.writeCommitted) {
			$0.leavingTasks = []
			$0.writeProgress = nil
		}
		#expect(undoNames.value == ["Complete Task"])
		#expect(
			try plans.value == [
				planner.plan(
					.complete([UUID(0)], chains: .leave),
					tasks: [UUID(0): milk.properties, UUID(1): dog.properties],
					at: now,
				),
			],
		)
		await store.finish()
	}

	@Test
	func `inspector edit keeps a task it moves out until the selection changes`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1, ["tag_home": "x"])
		let dog = storedTask(1, "Walk the dog", workingSetID: 2, ["tag_home": "x"])
		let milkUntagged = storedTask(0, "Buy milk", workingSetID: 1)
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState([milk, dog])
		initialState.sidebarSelection = [.tag("home"), .view(.pending)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([milkUntagged, dog]))
			}
			$0.timeZone = .gmt
		}

		await store.send(.binding(.set(\.selection, [UUID(0)]))) {
			$0.inspectedTask = UUID(0)
			$0.selection = [UUID(0)]
		}
		await store.send(.tagRemoveButtonTapped([UUID(0)], tag: "home")) {
			$0.keptTasks = [UUID(0)]
			$0.writeProgress = .running
		}
		// Untagged, it's no longer in the sidebar's tag, yet it stays, selected.
		await store.receive(\.tasksLoaded) {
			$0.allRows = try [row(dog, urgency: 0.8), row(milkUntagged)]
			$0.rows = try [row(dog, urgency: 0.8), row(milkUntagged)]
			$0.storedTasks = [milkUntagged, dog]
		}
		await store.receive(\.writeCommitted) {
			$0.writeProgress = nil
		}
		#expect(
			try plans.value == [
				planner.plan(
					.edit([UUID(0)], .removeTag("home")),
					tasks: [UUID(0): milk.properties, UUID(1): dog.properties],
					at: now,
				),
			],
		)

		await store.send(.binding(.set(\.selection, [UUID(1)]))) {
			$0.inspectedTask = UUID(1)
			$0.keptTasks = []
			$0.rows = try [row(dog, urgency: 0.8)]
			$0.selection = [UUID(1)]
		}
		await store.finish()
	}

	@Test
	func `inspector edits while a write runs are written in turn once it ends`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let milkHome = storedTask(0, "Buy milk", workingSetID: 1, ["project": "Home"])
		let (commits, commit) = AsyncStream<Void>.makeStream()
		let plans = LockIsolated<[WritePlan]>([])
		let initialState = try loadedState([milk], selection: [UUID(0)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				for await _ in commits {
					break
				}
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([milkHome]))
			}
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.inspectorFieldSubmitted([UUID(0)], .set("project", .string("Home")))) {
			$0.writeProgress = .running
		}
		await store.send(.annotationSubmitted(UUID(0), "Oat, not dairy")) {
			$0.queuedWrites = [.edit([UUID(0)], .addAnnotation("Oat, not dairy", entry: now))]
		}
		commit.yield()
		await store.receive(\.tasksLoaded)
		await store.receive(\.writeCommitted) {
			$0.queuedWrites = []
			$0.writeProgress = .running
		}
		commit.yield()
		await store.receive(\.tasksLoaded)
		await store.receive(\.writeCommitted) {
			$0.writeProgress = nil
		}
		// The queued edit plans against the tasks the first write read back.
		#expect(
			try plans.value == [
				planner.plan(
					.edit([UUID(0)], .set("project", .string("Home"))),
					tasks: [UUID(0): milk.properties],
					at: now,
				),
				planner.plan(
					.edit([UUID(0)], .addAnnotation("Oat, not dairy", entry: now)),
					tasks: [UUID(0): milkHome.properties],
					at: now,
				),
			],
		)
		commit.finish()
		await store.finish()
	}

	@Test
	func `edit during a chain repair prompt waits for the answer`() async throws {
		let tasks = chain()
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState(tasks, selection: [UUID(1)])
		initialState.chainRepairPrompt = ReplicaFeature.ChainRepairPrompt(
			command: .done,
			ids: [UUID(1)],
			message: "",
			title: "",
		)
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(tasks))
			}
			$0.timeZone = .gmt
		}
		let edit = TaskEdit.set("description", .string("Beta, renamed"))

		await store.send(.inspectorFieldSubmitted([UUID(1)], edit)) {
			$0.keptTasks = [UUID(1)]
			$0.queuedWrites = [.edit([UUID(1)], edit)]
		}
		#expect(plans.value.isEmpty)

		await store.send(.chainRepairDismissed) {
			$0.chainRepairPrompt = nil
			$0.queuedWrites = []
			$0.writeProgress = .running
		}
		store.exhaustivity = .off(showSkippedAssertions: false)
		await store.receive(\.writeCommitted)
		#expect(plans.value.count == 1)
	}

	@Test
	func `edit queued behind a chain repair prompt does not keep the task it closes`() async throws {
		let tasks = chain()
		var closed = tasks
		closed[1].properties["status"] = "completed"
		var initialState = try loadedState(tasks, selection: [UUID(1)])
		initialState.chainRepairPrompt = ReplicaFeature.ChainRepairPrompt(
			command: .done,
			ids: [UUID(1)],
			message: "",
			title: "",
		)
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { [closed] _, _, _ in
				ApplyOutcome(isCommitted: true, snapshot: snapshot(closed))
			}
			$0.timeZone = .gmt
		}
		let edit = TaskEdit.set("description", .string("Beta, renamed"))

		await store.send(.inspectorFieldSubmitted([UUID(1)], edit)) {
			$0.keptTasks = [UUID(1)]
			$0.queuedWrites = [.edit([UUID(1)], edit)]
		}

		store.exhaustivity = .off(showSkippedAssertions: false)
		await store.send(.repairChainButtonTapped)
		await store.receive(\.writeCommitted)
		await store.receive(\.writeCommitted)

		#expect(store.state.keptTasks.isEmpty)
		#expect(Array(store.state.rows.ids) == [UUID(0), UUID(2)])
	}

	@Test
	func `edit queued behind a chain repair prompt keeps the task a failed close leaves open`(
	) async throws {
		var tasks = chain()
		tasks[1].properties["project"] = "Home"
		var edited = tasks
		edited[1].properties["project"] = nil
		let attempts = LockIsolated(0)
		var initialState = try loadedState(tasks, selection: [UUID(1)])
		initialState.chainRepairPrompt = ReplicaFeature.ChainRepairPrompt(
			command: .done,
			ids: [UUID(1)],
			message: "",
			title: "",
		)
		initialState.sidebarSelection = [.project("Home"), .view(.pending)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { [edited] _, _, _ in
				let attempt = attempts.withValue {
					$0 += 1
					return $0
				}
				guard attempt > 1 else {
					throw ReplicaError.failed("The disk is full.")
				}
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(edited))
			}
			$0.timeZone = .gmt
		}
		// Moves the task out of the Home view, which only the keep holds it in.
		let edit = TaskEdit.set("project", nil)

		await store.send(.inspectorFieldSubmitted([UUID(1)], edit)) {
			$0.keptTasks = [UUID(1)]
			$0.queuedWrites = [.edit([UUID(1)], edit)]
		}

		store.exhaustivity = .off(showSkippedAssertions: false)
		await store.send(.repairChainButtonTapped)
		await store.receive(\.writeFailed)
		await store.send(.writeFailureDismissed)
		await store.receive(\.writeCommitted)

		// Still open, so still shown until the selection changes, as any edited task is.
		#expect(store.state.keptTasks == [UUID(1)])
		#expect(Array(store.state.rows.ids) == [UUID(1)])
	}

	@Test
	func `annotations added within a second each keep their own second`() async throws {
		let second = Int(now.timeIntervalSince1970)
		// The CLI already annotated it this second.
		let milk = storedTask(0, "Buy milk", workingSetID: 1, ["annotation_\(second)": "Oat"])
		let (commits, commit) = AsyncStream<Void>.makeStream()
		let replica = LockIsolated([UUID(0): milk.properties])
		let initialState = try loadedState([milk], selection: [UUID(0)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				for await _ in commits {
					break
				}
				let tasks = replica.withValue { tasks in
					let isFirst = tasks[UUID(0)]?["annotation_\(second + 1)"] == nil
					tasks = plan.applied(to: tasks)
					// The CLI annotates it again just after the first add lands, in the second the next
					// add would have asked for when it was submitted.
					if isFirst {
						tasks[UUID(0)]?["annotation_\(second + 2)"] = "Oat"
					}
					return tasks
				}
				let stored = tasks.map { id, properties in
					StoredTask(properties: properties, uuid: id.uuidString.lowercased(), workingSetID: 1)
				}
				return ApplyOutcome(isCommitted: true, snapshot: snapshot(stored))
			}
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off(showSkippedAssertions: false)

		// The same text each time, which the planner would take for a retry of a note in its second.
		for _ in 1 ... 3 {
			await store.send(.annotationSubmitted(UUID(0), "Oat"))
		}
		for _ in 1 ... 3 {
			commit.yield()
			await store.receive(\.writeCommitted)
		}
		let annotations = replica.value[UUID(0)]?.filter { $0.key.hasPrefix("annotation_") }
		#expect(
			annotations == Dictionary(
				uniqueKeysWithValues: (0 ... 4).map { ("annotation_\(second + $0)", "Oat") },
			),
		)
		commit.finish()
		await store.finish()
	}

	@Test
	func `inspector takes the task a selection is narrowed to`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let dog = storedTask(1, "Walk the dog", workingSetID: 2)
		let milkDone = storedTask(0, "Buy milk", status: "completed", workingSetID: nil)
		let initialState = try loadedState([milk, dog])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}

		await store.send(.binding(.set(\.selection, [UUID(0), UUID(1)]))) {
			$0.selection = [UUID(0), UUID(1)]
		}
		// The CLI completes one of the two, leaving the other selected alone.
		await store.send(.tasksLoaded(snapshot([milkDone, dog], readIndex: 1))) {
			$0.allRows = try [row(dog), row(milkDone)]
			$0.inspectedTask = UUID(1)
			$0.readIndex = 1
			$0.rows = try [row(dog)]
			$0.selection = [UUID(1)]
			$0.storedTasks = [milkDone, dog]
		}
	}

	@Test
	func `inspector stays on a task the CLI moves out of the view`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let dog = storedTask(1, "Walk the dog", workingSetID: 2)
		let milkDone = storedTask(0, "Buy milk", status: "completed", workingSetID: nil)
		let initialState = try loadedState([milk, dog])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}

		await store.send(.binding(.set(\.selection, [UUID(0)]))) {
			$0.inspectedTask = UUID(0)
			$0.selection = [UUID(0)]
		}
		await store.send(.tasksLoaded(snapshot([milkDone, dog], readIndex: 1))) {
			$0.allRows = try [row(dog), row(milkDone)]
			$0.readIndex = 1
			$0.rows = try [row(dog)]
			$0.selection = []
			$0.storedTasks = [milkDone, dog]
		}
		#expect(store.state.inspectedRow?.task.status == .completed)

		await store.send(.binding(.set(\.selection, [UUID(1)]))) {
			$0.inspectedTask = UUID(1)
			$0.selection = [UUID(1)]
		}
	}

	@Test
	func `inspected task stays editable when a search hides it`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let dog = storedTask(1, "Walk the dog", workingSetID: 2)
		let initialState = try loadedState([milk, dog])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		}

		await store.send(.binding(.set(\.selection, [UUID(0)]))) {
			$0.inspectedTask = UUID(0)
			$0.selection = [UUID(0)]
		}
		await store.send(.binding(.set(\.searchText, "dog"))) {
			$0.rows = try [row(dog)]
			$0.searchText = "dog"
			$0.selection = []
		}
		#expect(!store.state.canEditSelection)
		#expect(store.state.canEditInspectedTask)
	}

	@Test
	func `next and previous task move from the inspected task in the tables order`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let dog = storedTask(1, "Walk the dog", workingSetID: 2)
		let initialState = try loadedState([milk, dog])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		}

		// With nothing inspected, there's nothing to move from.
		await store.send(.nextTaskButtonTapped)
		await store.send(.binding(.set(\.selection, [UUID(0)]))) {
			$0.inspectedTask = UUID(0)
			$0.selection = [UUID(0)]
		}
		await store.send(.previousTaskButtonTapped)
		await store.send(.nextTaskButtonTapped) {
			$0.inspectedTask = UUID(1)
			$0.selection = [UUID(1)]
		}
		await store.send(.nextTaskButtonTapped)
		await store.send(.previousTaskButtonTapped) {
			$0.inspectedTask = UUID(0)
			$0.selection = [UUID(0)]
		}
	}

	@Test
	func `new task shows in pending and is selected once its created`() async throws {
		let taxes = storedTask(1, "File taxes", status: "completed", workingSetID: nil)
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState([taxes])
		initialState.searchText = "taxes"
		initialState.sidebarSelection = [.view(.completed)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([taxes, milk]))
			}
			$0.timeZone = .gmt
			$0.uuid = .incrementing
		}

		await store.send(.newTaskButtonTapped) {
			$0.isNewTaskRowPresented = true
			$0.rows = []
			$0.sidebarSelection = [.view(.pending)]
		}
		await store.send(.newTaskDescriptionSubmitted("Buy milk")) {
			$0.creatingTask = UUID(0)
			$0.isNewTaskRowPresented = false
			$0.writeProgress = .running
		}
		await store.receive(\.tasksLoaded) {
			$0.allRows = try [row(milk), row(taxes)]
			$0.storedTasks = [taxes, milk]
		}
		// The search would hide it, so it's cleared.
		await store.receive(\.writeCommitted) {
			$0.creatingTask = nil
			$0.focusesDescription = true
			$0.inspectedTask = UUID(0)
			$0.rows = try [row(milk)]
			$0.searchText = ""
			$0.selection = [UUID(0)]
			$0.writeProgress = nil
		}
		#expect(plans.value.first?.operations.first == .create(UUID(0)))
		await store.finish()
	}

	@Test
	func `new task queued behind a write is selected once its created`() async throws {
		let read = storedTask(0, "Read a book", workingSetID: 1)
		let milk = storedTask(1, "Buy milk", workingSetID: 2)
		let (commits, commit) = AsyncStream<Void>.makeStream()
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState([read], selection: [UUID(0)])
		initialState.searchText = "read"
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				let count = plans.withValue {
					$0.append(plan)
					return $0.count
				}
				for await _ in commits {
					break
				}
				return ApplyOutcome(
					isCommitted: true,
					snapshot: snapshot(count == 1 ? [read] : [read, milk]),
				)
			}
			$0.timeZone = .gmt
			$0.uuid = .constant(UUID(1))
		}
		store.exhaustivity = .off(showSkippedAssertions: false)

		await store.send(.inspectorFieldSubmitted([UUID(0)], .set("project", .string("Home"))))
		await store.send(.newTaskDescriptionSubmitted("Buy milk"))
		commit.yield()
		// The search stays until the new task is there to select.
		await store.receive(\.writeCommitted) {
			$0.searchText = "read"
			$0.selection = [UUID(0)]
		}
		commit.yield()
		await store.receive(\.writeCommitted) {
			$0.focusesDescription = true
			$0.searchText = ""
			$0.selection = [UUID(1)]
		}
		commit.finish()
		await store.finish()
	}

	@Test
	func `new task checks its sidebar again when the taskrc changes before return`() async throws {
		func taskrc(defaultProject: String) -> TaskrcClient.Loaded {
			let taskrc = Taskrc(path: taskrcFile.path(), environment: .fixture) { path in
				Taskrc.File(contents: "default.project=\(defaultProject)", realPath: path)
			}
			return TaskrcClient.Loaded(taskrc: taskrc, url: taskrcFile)
		}
		var initialState = try loadedState([])
		initialState.sidebarSelection = [.project("Home"), .view(.pending)]
		initialState.taskrc = taskrc(defaultProject: "Home")
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient
				.apply = { _, _, _ in ApplyOutcome(isCommitted: true, snapshot: snapshot([])) }
			$0.timeZone = .gmt
			$0.uuid = .incrementing
		}

		await store.send(.newTaskButtonTapped) {
			$0.isNewTaskRowPresented = true
		}
		await store.send(.taskrcLoaded(taskrc(defaultProject: "Work"))) {
			$0.taskrc = taskrc(defaultProject: "Work")
		}
		await store.send(.newTaskDescriptionSubmitted("Buy milk")) {
			$0.creatingTask = UUID(0)
			$0.isNewTaskRowPresented = false
			$0.sidebarSelection = [.view(.pending)]
			$0.writeProgress = .running
		}
		await store.receive(\.tasksLoaded)
		await store.receive(\.writeCommitted) {
			$0.creatingTask = nil
			$0.writeProgress = nil
		}
	}

	@Test
	func `new task shows the hidden tags it would carry as it opens and as its submitted`(
	) async throws {
		let taskrc = Taskrc(path: taskrcFile.path(), environment: .fixture) { path in
			Taskrc.File(contents: "context=work\ncontext.work.write=+review\n", realPath: path)
		}
		let milk = storedTask(0, "Buy milk", workingSetID: 1, ["tag_review": "x"])
		var initialState = try loadedState([])
		initialState.hiddenTags = ["office", "review"]
		initialState.keptTasks = [UUID(5)]
		initialState.taskrc = TaskrcClient.Loaded(taskrc: taskrc, url: taskrcFile)
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient
				.apply = { _, _, _ in ApplyOutcome(isCommitted: true, snapshot: snapshot([milk])) }
			$0.timeZone = .gmt
			$0.uuid = .incrementing
		}
		store.exhaustivity = .off

		await store.send(.newTaskButtonTapped) {
			$0.hiddenTags = ["office"]
			$0.keptTasks = []
		}
		await store.send(.hiddenTagToggled("review"))
		await store.send(.newTaskDescriptionSubmitted("Buy milk")) {
			$0.hiddenTags = ["office"]
		}
		await store.receive(\.writeCommitted)
		#expect(store.state.rows.map(\.id) == [UUID(0)])
		#expect(store.state.selection == [UUID(0)])
	}

	@Test
	func `new task waits for the replica and the taskrc`() async {
		var initialState = ReplicaFeature.State(bookmark: Data())
		initialState.directory = replicaDirectory
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}

		// Tasks with no Taskrc yet would create on TW's defaults.
		await store.send(.tasksLoaded(snapshot([]))) {
			$0.isReplicaOpen = true
		}
		await store.send(.newTaskButtonTapped)
		await store.send(.taskrcLoaded(TaskrcClient.Loaded(taskrc: .defaults, url: taskrcFile))) {
			$0.taskrc = TaskrcClient.Loaded(taskrc: .defaults, url: taskrcFile)
		}
		await store.send(.newTaskButtonTapped) {
			$0.isNewTaskRowPresented = true
		}
	}

	@Test
	func `saving shows after half a second and other writes wait until it ends`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let milkDone = storedTask(0, "Buy milk", status: "completed", workingSetID: 1)
		let (commits, commit) = AsyncStream<Void>.makeStream()
		let clock = TestClock()
		let initialState = try loadedState([milk], selection: [UUID(0)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = clock
			$0.date.now = now
			$0.replicaClient.apply = { _, _, _ in
				for await _ in commits {
					break
				}
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([milkDone]))
			}
			$0.timeZone = .gmt
		}

		await store.send(.doneButtonTapped) {
			$0.leavingTasks = [UUID(0)]
			$0.rows = []
			$0.selection = []
			$0.writeProgress = .running
		}
		await store.send(.deleteButtonTapped)
		await clock.advance(by: .milliseconds(499))
		await clock.advance(by: .milliseconds(1))
		await store.receive(\.savingDelayElapsed) {
			$0.writeProgress = .saving
		}

		commit.yield()
		await store.receive(\.tasksLoaded) {
			$0.allRows = try [row(milkDone)]
			$0.storedTasks = [milkDone]
		}
		await store.receive(\.writeCommitted) {
			$0.leavingTasks = []
			$0.writeProgress = nil
		}
		await store.finish()
	}

	@Test
	func `stale plan is planned again against the tasks the engine read`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let milkStarted = storedTask(
			0,
			"Buy milk",
			workingSetID: 1,
			["start": String(Int(now.timeIntervalSince1970))],
		)
		let milkDone = storedTask(0, "Buy milk", status: "completed", workingSetID: 1)
		let plans = LockIsolated<[WritePlan]>([])
		let initialState = try loadedState([milk], selection: [UUID(0)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				plans.withValue { $0.append(plan) }
				return plans.value.count == 1
					? ApplyOutcome(isCommitted: false, snapshot: snapshot([milkStarted]))
					: ApplyOutcome(isCommitted: true, snapshot: snapshot([milkDone]))
			}
			$0.timeZone = .gmt
		}

		await store.send(.doneButtonTapped) {
			$0.leavingTasks = [UUID(0)]
			$0.rows = []
			$0.selection = []
			$0.writeProgress = .running
		}
		// Started, so the CLI's start raised its Urgency.
		await store.receive(\.tasksLoaded) {
			$0.allRows = try [row(milkStarted, urgency: 4)]
			$0.storedTasks = [milkStarted]
		}
		await store.receive(\.tasksLoaded) {
			$0.allRows = try [row(milkDone)]
			$0.storedTasks = [milkDone]
		}
		await store.receive(\.writeCommitted) {
			$0.leavingTasks = []
			$0.writeProgress = nil
		}
		#expect(
			try plans.value.last
				== planner.plan(
					.complete([UUID(0)], chains: .leave),
					tasks: [UUID(0): milkStarted.properties],
					at: now,
				),
		)
		await store.finish()
	}

	@Test
	func `stale plan fails the write after three attempts`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let attempts = LockIsolated(0)
		let initialState = try loadedState([milk], selection: [UUID(0)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { _, _, _ in
				attempts.withValue { $0 += 1 }
				return ApplyOutcome(isCommitted: false, snapshot: snapshot([milk]))
			}
			$0.timeZone = .gmt
		}

		await store.send(.doneButtonTapped) {
			$0.leavingTasks = [UUID(0)]
			$0.rows = []
			$0.selection = []
			$0.writeProgress = .running
		}
		await store.receive(\.tasksLoaded)
		await store.receive(\.tasksLoaded)
		await store.receive(\.tasksLoaded)
		await store.receive(\.writeFailed) {
			$0.writeProgress = .failed(
				ReplicaFeature.WriteFailure(
					reason: "The Replica kept changing while it was written to.",
					retry: .write(.complete([UUID(0)], chains: .leave), at: now),
					title: "Couldn't Complete Task",
				),
			)
		}
		#expect(attempts.value == 3)
		// Cancel drops it, and the task it dropped comes back.
		await store.send(.writeFailureDismissed) {
			$0.leavingTasks = []
			$0.rows = try [row(milk)]
			$0.writeProgress = nil
		}
		await store.finish()
	}

	@Test
	func `failed write is reported and try again plans it again with the same UUID and time`(
	) async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let plans = LockIsolated<[WritePlan]>([])
		var initialState = try loadedState([])
		initialState.sidebarSelection = [.view(.pending)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { plan, _, _ in
				let attempt = plans.withValue {
					$0.append(plan)
					return $0.count
				}
				guard attempt > 1 else {
					throw ReplicaError.busy
				}
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([milk]))
			}
			$0.timeZone = .gmt
			$0.uuid = .incrementing
		}

		await store.send(.newTaskDescriptionSubmitted("Buy milk")) {
			$0.creatingTask = UUID(0)
			$0.writeProgress = .running
		}
		await store.receive(\.writeFailed) {
			$0.writeProgress = .failed(
				ReplicaFeature.WriteFailure(
					reason: "The Replica is busy. A `task` command may be holding it.",
					retry: .write(.create(UUID(0), description: "Buy milk"), at: now),
					title: "Couldn't Create Task",
				),
			)
		}
		store.dependencies.date.now = now.addingTimeInterval(3_600)
		await store.send(.writeFailureTryAgainButtonTapped) {
			$0.writeProgress = .running
		}
		await store.receive(\.tasksLoaded) {
			$0.allRows = try [row(milk)]
			$0.rows = try [row(milk)]
			$0.storedTasks = [milk]
		}
		await store.receive(\.writeCommitted) {
			$0.creatingTask = nil
			$0.focusesDescription = true
			$0.inspectedTask = UUID(0)
			$0.selection = [UUID(0)]
			$0.writeProgress = nil
		}
		// Stamped with the same `entry` and `modified`, an hour on.
		#expect(plans.value.count == 2)
		#expect(plans.value.first == plans.value.last)
		await store.finish()
	}

	@Test
	func `failed undo is reported and try again undoes again`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let attempts = LockIsolated(0)
		var initialState = try loadedState([milk])
		initialState.undoName = "Complete Task"
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.replicaClient.undo = { _ in
				attempts.withValue { $0 += 1 }
				guard attempts.value > 1 else {
					throw ReplicaError.busy
				}
				return UndoOutcome(
					isApplied: true,
					snapshot: snapshot([milk], readIndex: 1),
					tasks: [UUID(0)],
				)
			}
			$0.timeZone = .gmt
		}

		await store.send(.undoButtonTapped) {
			$0.writeProgress = .running
		}
		await store.receive(\.writeFailed) {
			$0.writeProgress = .failed(
				ReplicaFeature.WriteFailure(
					reason: "The Replica is busy. A `task` command may be holding it.",
					retry: .undo,
					title: "Couldn't Undo Complete Task",
				),
			)
		}
		await store.send(.writeFailureTryAgainButtonTapped) {
			$0.writeProgress = .running
		}
		await store.receive(\.tasksLoaded) {
			$0.readIndex = 1
			$0.undoName = nil
		}
		await store.receive(\.undoOrRedoFinished) {
			$0.inspectedTask = UUID(0)
			$0.selection = [UUID(0)]
			$0.writeProgress = nil
		}
		await store.finish()
	}

	@Test
	func `undo the engine cant confirm says it may have landed and offers no retry`() async throws {
		var initialState = try loadedState([storedTask(0, "Buy milk", workingSetID: 1)])
		initialState.undoName = "Complete Task"
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.replicaClient.undo = { _ in throw ReplicaError.undoUnconfirmed }
			$0.timeZone = .gmt
		}

		await store.send(.undoButtonTapped) {
			$0.writeProgress = .running
		}
		await store.receive(\.writeFailed) {
			$0.writeProgress = .failed(
				ReplicaFeature.WriteFailure(
					reason: "The change may have been undone. A `task` command may be holding the Replica.",
					retry: nil,
					title: "Couldn't Confirm Undo",
				),
			)
		}
		await store.finish()
	}

	@Test
	func `read failure shows a banner after thirty seconds until a read succeeds`() async throws {
		let clock = TestClock()
		var initialState = try loadedState([])
		initialState.readIndex = 1
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = clock
			$0.date.now = now
			$0.timeZone = .gmt
		}

		await store.send(.readFailed("disk I/O error")) {
			$0.readFailure = "disk I/O error"
		}
		await clock.advance(by: .seconds(29))
		// Neither a read failing again nor a write's read, perhaps from before the failure, restarts
		// the wait.
		await store.send(.readFailed("disk I/O error"))
		await store.send(.tasksLoaded(snapshot([], readIndex: 2))) {
			$0.readIndex = 2
		}
		await clock.advance(by: .seconds(1))
		await store.receive(\.readFailureDelayElapsed) {
			$0.isReadFailureBannerPresented = true
		}
		await store.send(.readSucceeded(snapshot([], readIndex: 3))) {
			$0.isReadFailureBannerPresented = false
			$0.readFailure = nil
			$0.readIndex = 3
		}
		// A wait that ended just before the read, handled after it.
		await store.send(.readFailureDelayElapsed)
	}

	@Test
	func `moved replica reopens silently without its undo or redo`() async {
		let moved = URL(filePath: "/Users/paul/Sync/task", directoryHint: .isDirectory)
		let identity = ReplicaIdentity(device: 1, inode: 2)
		let location = LockIsolated(replicaDirectory)
		let streams = TaskStreams()
		let expected = LockIsolated<[ReplicaIdentity?]>([])
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.changes = { .finished }
			// Stale once the folder has moved.
			$0.bookmarkClient.resolve = { _ in
				(location.value, location.value == moved ? Data([1]) : nil)
			}
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.identity = { _ in identity }
			$0.replicaClient.tasks = { _, only in
				expected.withValue { $0.append(only) }
				return streams.make()
			}
			$0.taskrcClient.load = { _, _ in .finished }
			$0.timeZone = .gmt
		}
		let milk = storedTask(0, "Buy milk", workingSetID: 1)

		let task = await store.send(.fetchRequested)
		await store.receive(\.directoryResolved) {
			$0.directory = replicaDirectory
		}
		streams[0].yield(.success(snapshot([milk], readIndex: 3, redoName: "Complete Task")))
		await store.receive(\.readSucceeded) {
			$0.allRows = try [row(milk)]
			$0.isReplicaOpen = true
			$0.readIndex = 3
			$0.redoName = "Complete Task"
			$0.rows = try [row(milk)]
			$0.storedTasks = [milk]
		}

		location.setValue(moved)
		streams[0].finish(throwing: ReplicaError.lost(identity))
		await store.receive(\.replicaLost) {
			$0.isReplicaOpen = false
			$0.readIndex = 0
			$0.redoName = nil
		}
		await store.receive(\.bookmarkRefreshed) {
			$0.bookmark = Data([1])
		}
		await store.receive(\.directoryResolved) {
			$0.directory = moved
		}
		// Only the Replica lost, should another replace it before it opens.
		#expect(expected.value == [nil, identity])
		// The Replica opened again counts its reads from 0.
		streams[1].yield(.success(snapshot([milk])))
		await store.receive(\.readSucceeded) {
			$0.isReplicaOpen = true
		}

		streams[1].finish()
		await task.cancel()
		await store.finish()
	}

	@Test
	func `moved replica another window has open stays that windows`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let identity = ReplicaIdentity(device: 1, inode: 2)
		let streams = TaskStreams()
		let initialState = try loadedState([milk])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.changes = { .finished }
			$0.bookmarkClient.resolve = { _ in (replicaDirectory, nil) }
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.identity = { _ in identity }
			$0.replicaClient.tasks = { _, _ in streams.make() }
			$0.taskrcClient.load = { _, _ in .finished }
			$0.timeZone = .gmt
		}

		await store.send(.replicaLost(identity)) {
			$0.isReplicaOpen = false
		}
		await store.receive(\.directoryResolved)
		streams[0].finish(throwing: ReplicaError.openElsewhere)
		await store.receive(\.replicaOpenElsewhere) {
			$0.allRows = []
			$0.rows = []
			$0.storedTasks = []
			$0.unavailable = .openElsewhere
		}
		await store.finish()
	}

	@Test
	func `replaced replica shows why until open replacement opens it`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let moves = LockIsolated<[[URL]]>([])
		let streams = TaskStreams()
		var initialState = try loadedState([milk])
		initialState.undoName = "Complete Task"
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.changes = { .finished }
			$0.bookmarkClient.create = { _ in Data([2]) }
			$0.bookmarkClient.movePairing = { replica, newReplica, _ in
				moves.withValue { $0.append([replica, newReplica]) }
			}
			$0.bookmarkClient.resolve = { _ in (replicaDirectory, nil) }
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.identity = { _ in ReplicaIdentity(device: 1, inode: 3) }
			$0.replicaClient.tasks = { _, _ in streams.make() }
			$0.taskrcClient.load = { _, _ in .finished }
			$0.timeZone = .gmt
		}

		await store.send(.replicaLost(ReplicaIdentity(device: 1, inode: 2))) {
			$0.isReplicaOpen = false
			$0.undoName = nil
		}
		await store.receive(\.replicaReplaced) {
			$0.allRows = []
			$0.rows = []
			$0.storedTasks = []
			$0.unavailable = .replaced
		}

		await store.send(.openReplacementButtonTapped) {
			$0.bookmark = Data([2])
			$0.unavailable = nil
		}
		await store.receive(\.directoryResolved)
		#expect(moves.value == [[replicaDirectory, replicaDirectory]])

		streams[0].finish()
		await store.finish()
	}

	@Test
	func `missing replica opens at its last path until locate finds it`() async {
		let located = URL(filePath: "/Users/paul/Sync/task", directoryHint: .isDirectory)
		let moves = LockIsolated<[[URL]]>([])
		let streams = TaskStreams()
		let store = TestStore(
			initialState: ReplicaFeature.State(bookmark: Data(), directory: replicaDirectory),
		) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.changes = { .finished }
			$0.bookmarkClient.create = { _ in Data([2]) }
			$0.bookmarkClient.movePairing = { replica, newReplica, _ in
				moves.withValue { $0.append([replica, newReplica]) }
			}
			$0.bookmarkClient.resolve = { bookmark in
				guard bookmark == Data([2]) else {
					throw CocoaError(.fileNoSuchFile)
				}
				return (located, nil)
			}
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.tasks = { _, _ in streams.make() }
			$0.taskrcClient.load = { _, _ in .finished }
			$0.timeZone = .gmt
		}

		let task = await store.send(.fetchRequested)
		await store.receive(\.replicaNotFound) {
			$0.unavailable = .notFound
		}

		// Keeping the Taskrc paired with the Replica last at its old path.
		await store.send(.replicaFolderChosen(located)) {
			$0.bookmark = Data([2])
			$0.directory = located
			$0.unavailable = nil
		}
		await store.receive(\.directoryResolved)
		#expect(moves.value == [[replicaDirectory, located]])

		streams[0].finish()
		await task.cancel()
		await store.finish()
	}

	@Test
	func `write that finds the replica lost drops every write without an alert`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let identity = ReplicaIdentity(device: 1, inode: 2)
		let clock = TestClock()
		let initialState = try loadedState([milk], selection: [UUID(0)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.resolve = { _ in throw CocoaError(.fileNoSuchFile) }
			$0.continuousClock = clock
			$0.date.now = now
			// Long enough for an edit to queue behind it.
			$0.replicaClient.apply = { _, _, _ in
				try await clock.sleep(for: .seconds(1))
				throw ReplicaError.lost(identity)
			}
			$0.timeZone = .gmt
		}

		await store.send(.doneButtonTapped) {
			$0.leavingTasks = [UUID(0)]
			$0.rows = []
			$0.selection = []
			$0.writeProgress = .running
		}
		// Queued behind the Done, and dropped with it.
		await store.send(.inspectorFieldSubmitted([UUID(0)], .set("project", .string("Home")))) {
			$0.queuedWrites = [.edit([UUID(0)], .set("project", .string("Home")))]
		}
		await clock.advance(by: .seconds(1))
		await store.receive(\.savingDelayElapsed) {
			$0.writeProgress = .saving
		}
		await store.receive(\.replicaLost) {
			$0.isReplicaOpen = false
			$0.leavingTasks = []
			$0.queuedWrites = []
			$0.rows = try [row(milk)]
			$0.writeProgress = nil
		}
		await store.receive(\.replicaNotFound) {
			$0.allRows = []
			$0.rows = []
			$0.storedTasks = []
			$0.unavailable = .notFound
		}
		// Nor does an edit queue for a Replica opened later.
		await store.send(.inspectorFieldSubmitted([UUID(0)], .set("project", .string("Home"))))
		await store.finish()
	}

	@Test
	func `write to a task that no longer exists offers only OK`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let initialState = try loadedState([milk], selection: [UUID(0)])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			// `task undo` of its creation, just before the write.
			$0.replicaClient.apply = { _, _, _ in
				ApplyOutcome(isCommitted: false, snapshot: snapshot([]))
			}
			$0.timeZone = .gmt
		}

		await store.send(.doneButtonTapped) {
			$0.leavingTasks = [UUID(0)]
			$0.rows = []
			$0.selection = []
			$0.writeProgress = .running
		}
		await store.receive(\.tasksLoaded) {
			$0.allRows = []
			$0.storedTasks = []
		}
		await store.receive(\.writeFailed) {
			$0.writeProgress = .failed(
				ReplicaFeature.WriteFailure(
					reason: "The task no longer exists.",
					retry: nil,
					title: "Couldn't Complete Task",
				),
			)
		}
		await store.send(.writeFailureDismissed) {
			$0.leavingTasks = []
			$0.writeProgress = nil
		}
		await store.finish()
	}

	@Test
	func `snapshot read before the last is dropped`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let initialState = try loadedState([])
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}

		await store.send(.tasksLoaded(snapshot([milk], readIndex: 2))) {
			$0.allRows = try [row(milk)]
			$0.readIndex = 2
			$0.rows = try [row(milk)]
			$0.storedTasks = [milk]
		}
		// A write's read, delivered after the stream's later one.
		await store.send(.tasksLoaded(snapshot([], readIndex: 1)))
	}

	@Test
	func `undo reverts the windows change and selects the tasks it changed`() async throws {
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let dog = storedTask(1, "Walk the dog", workingSetID: 2)
		var initialState = try loadedState([milk, dog])
		initialState.undoName = "Complete Task"
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.replicaClient.undo = { _ in
				UndoOutcome(
					isApplied: true,
					snapshot: snapshot([milk, dog], readIndex: 1, redoName: "Complete Task"),
					tasks: [UUID(0)],
				)
			}
			$0.timeZone = .gmt
		}

		await store.send(.undoButtonTapped) {
			$0.writeProgress = .running
		}
		await store.receive(\.tasksLoaded) {
			$0.readIndex = 1
			$0.redoName = "Complete Task"
			$0.storedTasks = [milk, dog]
			$0.undoName = nil
		}
		await store.receive(\.undoOrRedoFinished) {
			$0.inspectedTask = UUID(0)
			$0.selection = [UUID(0)]
			$0.writeProgress = nil
		}
		#expect(!store.state.canUndo)
		#expect(store.state.canRedo)
	}

	@Test
	func `failed save is reported and try again reopens the panel`() async {
		struct Gone: LocalizedError {
			var errorDescription: String? { "The file is gone." }
		}
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.changes = { .finished }
			$0.bookmarkClient.saveTaskrc = { _, _ in throw Gone() }
			$0.taskrcClient.load = { _, _ in .finished }
		}
		await store.send(.directoryResolved(replicaDirectory)) {
			$0.directory = replicaDirectory
		}

		await store.send(.taskrcChosen(taskrcFile))
		await store.receive(\.taskrcSaveFailed) {
			$0.taskrcSaveFailure = ReplicaFeature.TaskrcSaveFailure(
				message: "The file is gone.",
				canRetry: true,
			)
		}

		await store.send(.tryAgainButtonTapped) {
			$0.isTaskrcPanelPresented = true
		}
	}

	@Test
	func `hint offers a taskrc once and the menu attaches and detaches it`() async {
		let pairedTaskrc = LockIsolated<URL?>(nil)
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.changes = { .finished }
			$0.bookmarkClient.saveTaskrc = { taskrc, replica in
				#expect(replica == replicaDirectory)
				pairedTaskrc.setValue(taskrc)
			}
			$0.bookmarkClient.taskrc = { _ in pairedTaskrc.value }
			$0.date.now = now
			$0.taskrcClient.load = { taskrc, _ in
				.finished(yielding: TaskrcClient.Loaded(taskrc: .defaults, url: taskrc()))
			}
			$0.timeZone = .gmt
		}

		await store.send(.directoryResolved(replicaDirectory)) {
			$0.directory = replicaDirectory
		}
		await store.receive(\.taskrcLoaded) {
			$0.$hasShownTaskrcHint.withLock { $0 = true }
			$0.isTaskrcHintPresented = true
			$0.taskrc = TaskrcClient.Loaded(taskrc: .defaults, url: nil)
		}

		await store.send(.chooseTaskrcButtonTapped) {
			$0.isTaskrcPanelPresented = true
		}
		await store.send(.taskrcChosen(taskrcFile)) {
			$0.isTaskrcPanelPresented = false
			$0.isTaskrcHintPresented = false
		}
		await store.receive(\.taskrcLoaded) {
			$0.taskrc?.url = taskrcFile
		}

		// Back on TW's defaults, the hint has already been shown.
		await store.send(.useTaskwarriorDefaultsButtonTapped)
		await store.receive(\.taskrcLoaded) {
			$0.taskrc?.url = nil
		}
		#expect(pairedTaskrc.value == nil)
	}

	@Test
	func `lists pending tasks sorted and drops selected tasks that leave`() async {
		let directory = URL(filePath: "/Users/paul/.task")
		let (tasks, continuation) = AsyncThrowingStream<Result<TaskSnapshot, ReplicaError>, any Error>
			.makeStream()
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.changes = { .finished }
			$0.bookmarkClient.resolve = { _ in (directory, nil) }
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.tasks = { _, _ in tasks }
			$0.taskrcClient.load = { _, _ in .finished }
			$0.timeZone = .gmt
		}
		let milk = storedTask(0, "Buy milk", workingSetID: 1)
		let dog = storedTask(1, "Walk the dog", workingSetID: 2)
		let taxes = storedTask(2, "File taxes", status: "completed", workingSetID: nil)

		let task = await store.send(.fetchRequested)
		await store.receive(\.directoryResolved) {
			$0.directory = directory
		}

		// Tied on Urgency, so in ID order.
		continuation.yield(.success(snapshot([dog, taxes, milk])))
		await store.receive(\.readSucceeded) {
			$0.allRows = try [row(milk), row(dog), row(taxes)]
			$0.isReplicaOpen = true
			$0.storedTasks = [dog, taxes, milk]
			$0.rows = try [row(milk), row(dog)]
		}
		await store.send(.sortOrderChanged([TaskSort(.description, order: .reverse)])) {
			$0.allRows = try [row(dog), row(taxes), row(milk)]
			$0.rows = try [row(dog), row(milk)]
			$0.sortOrder = [TaskSort(.description, order: .reverse)]
		}
		await store.send(.binding(.set(\.selection, [UUID(0), UUID(1)]))) {
			$0.selection = [UUID(0), UUID(1)]
		}

		let milkDone = storedTask(0, "Buy milk", status: "completed", workingSetID: 1)
		continuation.yield(.success(snapshot([dog, taxes, milkDone])))
		// Down to one selected task, which the inspector takes.
		await store.receive(\.readSucceeded) {
			$0.allRows = try [row(dog), row(taxes), row(milkDone)]
			$0.inspectedTask = UUID(1)
			$0.storedTasks = [dog, taxes, milkDone]
			$0.rows = try [row(dog)]
			$0.selection = [UUID(1)]
		}

		continuation.finish()
		await task.cancel()
	}

	@Test
	func `recomputes urgency every minute`() async {
		let (tasks, continuation) = AsyncThrowingStream<Result<TaskSnapshot, ReplicaError>, any Error>
			.makeStream()
		let clock = TestClock()
		let time = LockIsolated(now)
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.changes = { .finished }
			$0.bookmarkClient.resolve = { _ in (replicaDirectory, nil) }
			$0.continuousClock = clock
			$0.date = DateGenerator { time.value }
			$0.replicaClient.tasks = { _, _ in tasks }
			$0.taskrcClient.load = { _, _ in .finished }
			$0.timeZone = .gmt
		}
		let call = storedTask(
			0,
			"Call the bank",
			workingSetID: 2,
			["scheduled": String(Int(now.timeIntervalSince1970) + 30)],
		)
		let post = storedTask(1, "Post the letter", workingSetID: 1)

		let task = await store.send(.fetchRequested)
		await store.receive(\.directoryResolved) {
			$0.directory = replicaDirectory
		}
		// Tied on Urgency, so in ID order.
		continuation.yield(.success(snapshot([call, post])))
		await store.receive(\.readSucceeded) {
			$0.allRows = try [row(post), row(call)]
			$0.isReplicaOpen = true
			$0.rows = try [row(post), row(call)]
			$0.storedTasks = [call, post]
		}

		// Past `scheduled`, with nothing committed to the Replica.
		time.setValue(now.addingTimeInterval(60))
		await clock.advance(by: .seconds(60))
		await store.receive(\.timerTicked) {
			$0.allRows = try [row(call, urgency: 5), row(post)]
			$0.rows = try [row(call, urgency: 5), row(post)]
		}

		continuation.finish()
		await task.cancel()
	}

	@Test
	func `ranks tasks and ranks them again when the taskrc reloads`() async {
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}
		let estimated = storedTask(0, "Estimate the move", workingSetID: 1, ["estimate": "3"])
		let blocker = storedTask(1, "Book the van", workingSetID: 3)
		let blocked = storedTask(2, "Move", workingSetID: 2, ["dep_\(blocker.uuid)": "x"])
		let template = storedTask(3, "Water the plants", status: "recurring", workingSetID: nil)
		let storedTasks = [blocked, blocker, estimated, template]

		await store.send(.tasksLoaded(snapshot(storedTasks))) {
			$0.allRows = try [
				row(blocker, urgency: 8),
				row(estimated),
				row(blocked, isBlocked: true, urgency: -5),
			]
			$0.isReplicaOpen = true
			$0.storedTasks = storedTasks
			$0.rows = try [
				row(blocker, urgency: 8),
				row(estimated),
				row(blocked, isBlocked: true, urgency: -5),
			]
		}

		let taskrc = Taskrc(path: taskrcFile.path(), environment: .fixture) { path in
			Taskrc.File(
				contents: "uda.estimate.type=numeric\nurgency.uda.estimate.coefficient=5",
				realPath: path,
			)
		}
		await store.send(.taskrcLoaded(TaskrcClient.Loaded(taskrc: taskrc, url: taskrcFile))) {
			$0.allRows[1].task.orphans = [:]
			$0.allRows[1].task.udas = ["estimate": .numeric(3)]
			$0.allRows[1].urgency = 5
			$0.rows[id: UUID(0)]?.task.orphans = [:]
			$0.rows[id: UUID(0)]?.task.udas = ["estimate": .numeric(3)]
			$0.rows[id: UUID(0)]?.urgency = 5
			$0.taskrc = TaskrcClient.Loaded(taskrc: taskrc, url: taskrcFile)
			$0.udaColumns = UDAColumn.all(in: taskrc)
		}
	}

	@Test
	func `search matches descriptions and annotations in any case and without diacritics`() async {
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off
		let book = storedTask(0, "Book the Café", workingSetID: 1)
		let call = storedTask(
			1,
			"Call Bob",
			workingSetID: 2,
			["annotation_\(Int(now.timeIntervalSince1970))": "about the cafe"],
		)
		await store.send(.tasksLoaded(snapshot([book, call])))

		// TW's defaults set `search.case.sensitive`, which the search ignores.
		await store.send(.binding(.set(\.searchText, "CAFE")))
		#expect(Set(store.state.rows.map(\.id)) == [UUID(0), UUID(1)])
		await store.send(.binding(.set(\.searchText, "bob")))
		#expect(store.state.rows.map(\.id) == [UUID(1)])
	}

	@Test
	func `sidebar counts a started task under pending or waiting`() throws {
		let start = String(Int(now.timeIntervalSince1970))
		let later = String(Int(now.timeIntervalSince1970) + 3_600)
		let rows = try (0 ..< 5).map { seed in
			let properties = seed < 2 ? ["start": start] : [:]
			return try row(storedTask(seed, "Task \(seed)", workingSetID: seed + 1, properties))
		} + [row(storedTask(5, "Ring the client", workingSetID: 6, ["start": start, "wait": later]))]

		let sidebar = Sidebar(hiddenTags: [], rows: rows, selection: [.view(.pending)])

		#expect(
			sidebar.views.map(\.item)
				== [.view(.pending), .view(.waiting), .view(.completed), .view(.deleted)],
		)
		#expect(sidebar.views.map(\.count) == [5, 1, 0, 0])
	}

	@Test(arguments: releasingWrites)
	func `releasing an edit kept task drops it from its view`(
		bike: StoredTask,
		view: TaskView,
	) async throws {
		let tagged = StoredTask(
			properties: bike.properties.merging(["tag_outdoor": "x"]) { $1 },
			uuid: bike.uuid,
			workingSetID: bike.workingSetID,
		)
		let released = storedTask(0, "Fix the bike", workingSetID: 1, ["tag_outdoor": "x"])
		let snapshots = LockIsolated([tagged, released])
		var initialState = try loadedState([bike], selection: [UUID(0)])
		initialState.sidebarSelection = [.view(view)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { _, _, _ in
				let task = snapshots.withValue { $0.removeFirst() }
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([task]))
			}
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off

		await store.send(.inspectorFieldSubmitted([UUID(0)], .addTags(["outdoor"])))
		await store.receive(\.writeCommitted)
		await store.send(.markPendingButtonTapped)
		await store.receive(\.writeCommitted)

		#expect(store.state.rows.isEmpty)
		#expect(store.state.sidebar.views.map(\.count) == [1, 0, 0, 0])
	}

	@Test(arguments: releasingWrites)
	func `a releasing write that fails keeps what an edit kept`(
		bike: StoredTask,
		view: TaskView,
	) async throws {
		var bike = bike
		bike.properties["project"] = "Home"
		var moved = bike
		moved.properties["project"] = "Work"
		let attempts = LockIsolated(0)
		var initialState = try loadedState([bike], selection: [UUID(0)])
		initialState.sidebarSelection = [.project("Home"), .view(view)]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient.apply = { [moved] _, _, _ in
				let attempt = attempts.withValue {
					$0 += 1
					return $0
				}
				guard attempt == 1 else {
					throw ReplicaError.failed("The disk is full.")
				}
				return ApplyOutcome(isCommitted: true, snapshot: snapshot([moved]))
			}
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off

		// Moves the task out of Home, which only the keep holds it in.
		await store.send(.inspectorFieldSubmitted([UUID(0)], .set("project", .string("Work"))))
		await store.receive(\.writeCommitted)
		await store.send(.markPendingButtonTapped)
		await store.receive(\.writeFailed)
		await store.send(.writeFailureDismissed)

		#expect(store.state.rows.map(\.id) == [UUID(0)])
	}

	@Test
	func `sidebar lists projects and tags from the selected views and keeps selected ones`() throws {
		let rows = try [
			row(storedTask(0, "Dig", workingSetID: 1, ["project": "Home.Garden", "tag_phone": "x"])),
			row(storedTask(1, "Sweep", workingSetID: 2, ["project": "Home"])),
			row(
				storedTask(
					2,
					"Fix",
					status: "completed",
					workingSetID: nil,
					["project": "Work", "tag_bug": "x"],
				),
			),
		]

		let sidebar = Sidebar(
			hiddenTags: [],
			rows: rows,
			selection: [.project("Errands"), .tag("bug"), .view(.pending)],
		)

		#expect(sidebar.views.map(\.count) == [2, 0, 1, 0])
		#expect(
			sidebar.projects == [
				Sidebar.Project(children: [], count: 0, name: "Errands"),
				Sidebar.Project(
					children: [Sidebar.Project(children: [], count: 1, name: "Home.Garden")],
					count: 2,
					name: "Home",
				),
			],
		)
		#expect(
			sidebar.tags == [
				Sidebar.Count(count: 0, item: .tag("bug")),
				Sidebar.Count(count: 1, item: .tag("phone")),
			],
		)
	}

	@Test
	func `sidebar counts leave out hidden tags and a hidden tag counts what it hides`() throws {
		let rows = try [
			row(storedTask(0, "Chase", workingSetID: 1, ["tag_office": "x", "tag_review": "x"])),
			row(storedTask(1, "Proofread", workingSetID: 2, ["tag_review": "x"])),
			row(storedTask(2, "Print", workingSetID: 3, ["project": "Home", "tag_office": "x"])),
			row(storedTask(3, "Sweep", workingSetID: 4)),
			row(storedTask(4, "Sign off", workingSetID: 5, ["project": "Home", "tag_review": "x"])),
			row(
				storedTask(5, "Approve", status: "completed", workingSetID: nil, ["tag_review": "x"]),
			),
		]

		let sidebar = Sidebar(hiddenTags: ["review"], rows: rows, selection: [.view(.pending)])

		#expect(sidebar.views.map(\.count) == [2, 0, 0, 0])
		#expect(sidebar.projects == [Sidebar.Project(children: [], count: 1, name: "Home")])
		#expect(
			sidebar.tags == [
				Sidebar.Count(count: 1, item: .tag("office")),
				Sidebar.Count(count: 3, isHidden: true, item: .tag("review")),
			],
		)

		// Both hidden, the task with both counts against each.
		let both = Sidebar(
			hiddenTags: ["office", "review"],
			rows: rows,
			selection: [.view(.pending)],
		)

		#expect(both.views.map(\.count) == [1, 0, 0, 0])
		#expect(both.projects.isEmpty)
		#expect(
			both.tags == [
				Sidebar.Count(count: 2, isHidden: true, item: .tag("office")),
				Sidebar.Count(count: 3, isHidden: true, item: .tag("review")),
			],
		)

		// Listed at 0 where no task in the selected views has it.
		let completed = Sidebar(hiddenTags: ["office"], rows: rows, selection: [.view(.completed)])

		#expect(
			completed.tags == [
				Sidebar.Count(count: 0, isHidden: true, item: .tag("office")),
				Sidebar.Count(count: 1, item: .tag("review")),
			],
		)
	}

	@Test
	func `sidebar narrows with or in a section and and across them`() async {
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off
		let later = String(Int(now.timeIntervalSince1970) + 3_600)
		await store.send(
			.tasksLoaded(snapshot([
				storedTask(0, "Call the plumber", workingSetID: 1, ["project": "Home", "tag_phone": "x"]),
				storedTask(1, "Dig the beds", workingSetID: 2, ["project": "Home.Garden"]),
				storedTask(2, "Essay", workingSetID: 3, ["project": "Homework", "tag_phone": "x"]),
				storedTask(3, "Fix the build", workingSetID: 4, ["project": "Work", "tag_bug": "x"]),
				storedTask(
					4,
					"Ring the client",
					workingSetID: 5,
					["project": "Work", "tag_phone": "x", "wait": later],
				),
				storedTask(5, "Paint", status: "completed", workingSetID: nil, ["project": "Home"]),
			])),
		)
		let descriptions = { store.state.rows.map(\.task.description).sorted() }

		// A project takes in its subprojects, by segment.
		await store.send(.binding(.set(\.sidebarSelection, [.project("Home")])))
		#expect(descriptions() == ["Call the plumber", "Dig the beds"])

		await store.send(.binding(.set(\.sidebarSelection, [.project("Home"), .project("Work")])))
		#expect(descriptions() == ["Call the plumber", "Dig the beds", "Fix the build"])

		await store.send(.binding(.set(
			\.sidebarSelection,
			[.project("Home"), .project("Work"), .tag("phone"), .view(.pending), .view(.waiting)],
		)))
		#expect(descriptions() == ["Call the plumber", "Ring the client"])
	}

	@Test
	func `hiding a tag leaves out every task with it and deselects only that tag`() async {
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off
		await store.send(
			.tasksLoaded(snapshot([
				storedTask(0, "Chase the invoice", workingSetID: 1, ["tag_office": "x", "tag_review": "x"]),
				storedTask(1, "Dig the beds", workingSetID: 2, ["tag_home": "x"]),
				storedTask(2, "Print the slides", workingSetID: 3, ["tag_office": "x"]),
				storedTask(3, "Proofread", workingSetID: 4, ["tag_review": "x"]),
				storedTask(4, "Sweep", workingSetID: 5),
			])),
		)
		let descriptions = { store.state.rows.map(\.task.description).sorted() }
		await store.send(.binding(.set(\.sidebarSelection, [.tag("home"), .tag("office")])))

		// Even with a selected tag.
		await store.send(.hiddenTagToggled("review")) {
			$0.hiddenTags = ["review"]
		}
		#expect(descriptions() == ["Dig the beds", "Print the slides"])

		// A hidden tag can't be selected.
		await store.send(.binding(.set(
			\.sidebarSelection,
			[.tag("home"), .tag("office"), .tag("review")],
		))) {
			$0.sidebarSelection = [.tag("home"), .tag("office"), .view(.pending)]
		}

		await store.send(.hiddenTagToggled("office")) {
			$0.hiddenTags = ["office", "review"]
			$0.sidebarSelection = [.tag("home"), .view(.pending)]
		}
		#expect(descriptions() == ["Dig the beds"])

		// Shown again, it isn't selected again.
		await store.send(.hiddenTagToggled("office")) {
			$0.hiddenTags = ["review"]
		}
		#expect(descriptions() == ["Dig the beds"])

		await store.send(.binding(.set(\.sidebarSelection, [])))
		await store.send(.hiddenTagToggled("home"))
		await store.send(.hiddenTagToggled("office"))
		#expect(descriptions() == ["Sweep"])
	}

	@Test
	func `a selection left with no view gains pending`() async {
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off
		#expect(store.state.sidebarSelection == [.view(.pending)])

		await store.send(.binding(.set(\.sidebarSelection, []))) {
			$0.sidebarSelection = [.view(.pending)]
		}
		await store.send(.binding(.set(\.sidebarSelection, [.tag("home")]))) {
			$0.sidebarSelection = [.tag("home"), .view(.pending)]
		}
		await store.send(.binding(.set(\.sidebarSelection, [.view(.completed), .view(.waiting)])))
		await store.send(.binding(.set(\.sidebarSelection, [.view(.completed)]))) {
			$0.sidebarSelection = [.view(.completed)]
		}

		// Hiding a tag selected alongside a view keeps only the view.
		await store.send(.binding(.set(\.sidebarSelection, [.tag("home"), .view(.completed)])))
		await store.send(.hiddenTagToggled("home")) {
			$0.hiddenTags = ["home"]
			$0.sidebarSelection = [.view(.completed)]
		}
	}

	@Test
	func `mark pending takes the other commands place only where every view is closed`() {
		var state = ReplicaFeature.State(bookmark: Data())
		state.sidebarSelection = [.view(.completed)]
		#expect(state.isOffered(.markPending))
		#expect(!state.isOffered(.done))

		state.sidebarSelection = [.view(.completed), .view(.pending)]
		#expect(!state.isOffered(.markPending))
		#expect(state.isOffered(.done))
	}

	@Test
	func `hiding a tag lets go of the tasks an edit kept`() async throws {
		let bike = storedTask(0, "Fix the bike", workingSetID: 1)
		let taggedBike = storedTask(0, "Fix the bike", workingSetID: 1, ["tag_review": "x"])
		var initialState = try loadedState([bike], selection: [UUID(0)])
		initialState.hiddenTags = ["review"]
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.continuousClock = TestClock()
			$0.date.now = now
			$0.replicaClient
				.apply = { _, _, _ in ApplyOutcome(isCommitted: true, snapshot: snapshot([taggedBike])) }
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off

		await store.send(.inspectorFieldSubmitted([UUID(0)], .addTags(["review"])))
		await store.receive(\.writeCommitted)
		#expect(store.state.rows.map(\.id) == [UUID(0)])
		#expect(store.state.sidebar.views.map(\.count) == [0, 0, 0, 0])

		await store.send(.hiddenTagToggled("office")) {
			$0.keptTasks = []
			$0.rows = []
		}
	}

	@Test
	func `sort descriptors round trip through the table column identifiers`() {
		let sorts = [
			TaskSort(.description),
			TaskSort(.uda("estimate.hours"), order: .reverse),
			TaskSort(.urgency, order: .reverse),
		]
		let descriptors = sorts.map(\.descriptor)

		#expect(descriptors.map(\.key) == ["description", "uda.estimate.hours", "urgency"])
		#expect(descriptors.compactMap(TaskSort.init) == sorts)
		#expect(TaskSort(NSSortDescriptor(key: "gone", ascending: true)) == nil)
	}

	@Test
	func `sort puts empty values last either way and a UDA in its values order`() throws {
		let rows = try ["L", "H", nil, "M"].enumerated().map { index, priority in
			try row(
				storedTask(
					index,
					priority ?? "None",
					workingSetID: index,
					priority.map { ["priority": $0] } ?? [:],
				),
			)
		}
		let descriptions = { (order: SortOrder) in
			rows.sorted(using: TaskSort(.uda("priority"), order: order)).map(\.task.description)
		}

		#expect(descriptions(.forward) == ["L", "M", "H", "None"])
		#expect(descriptions(.reverse) == ["H", "M", "L", "None"])
	}

	@Test
	func `tied tasks without an ID hold their order across snapshots`() async {
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off
		let paint = storedTask(0, "Paint the fence", status: "completed", workingSetID: nil)
		let sweep = storedTask(1, "Sweep the yard", status: "completed", workingSetID: nil)
		await store.send(.binding(.set(\.sidebarSelection, [.view(.completed)])))

		// Tied on Urgency and without IDs, so in UUID order whichever order the Replica reads them in.
		await store.send(.tasksLoaded(snapshot([sweep, paint])))
		#expect(store.state.rows.map(\.id) == [UUID(0), UUID(1)])
		await store.send(.tasksLoaded(snapshot([paint, sweep])))
		#expect(store.state.rows.map(\.id) == [UUID(0), UUID(1)])
	}

	@Test
	func `waiting task moves to pending as its wait passes`() async {
		let (tasks, continuation) = AsyncThrowingStream<Result<TaskSnapshot, ReplicaError>, any Error>
			.makeStream()
		let clock = TestClock()
		let time = LockIsolated(now)
		let store = TestStore(initialState: ReplicaFeature.State(bookmark: Data())) {
			ReplicaFeature()
		} withDependencies: {
			$0.bookmarkClient.changes = { .finished }
			$0.bookmarkClient.resolve = { _ in (replicaDirectory, nil) }
			$0.continuousClock = clock
			$0.date = DateGenerator { time.value }
			$0.replicaClient.tasks = { _, _ in tasks }
			$0.taskrcClient.load = { _, _ in .finished }
			$0.timeZone = .gmt
		}
		store.exhaustivity = .off
		let call = storedTask(
			0,
			"Call the bank",
			workingSetID: 1,
			["wait": String(Int(now.timeIntervalSince1970) + 30)],
		)

		let task = await store.send(.fetchRequested)
		continuation.yield(.success(snapshot([call])))
		await store.receive(\.readSucceeded)
		#expect(store.state.rows.isEmpty)
		#expect(store.state.sidebar.views.map(\.count) == [0, 1, 0, 0])

		// Past `wait`, with nothing committed to the Replica.
		time.setValue(now.addingTimeInterval(60))
		await clock.advance(by: .seconds(60))
		await store.receive(\.timerTicked)
		#expect(store.state.rows.map(\.id) == [UUID(0)])

		continuation.finish()
		await task.cancel()
	}

	@Test
	func `closing the data location banner hides it for that replica and folder`() async throws {
		@Dependency(\.defaultAppStorage) var defaults
		let syncTask = URL(filePath: "/home/fixture/Sync/task/", directoryHint: .isDirectory)
		let dismissal = ReplicaFeature.DataLocationDismissal(
			dataLocation: syncTask,
			replica: replicaDirectory,
		)
		var initialState = ReplicaFeature.State(bookmark: Data())
		initialState.directory = replicaDirectory
		initialState.taskrc = dataLocationTaskrc("~/Sync/task")
		let store = TestStore(initialState: initialState) {
			ReplicaFeature()
		} withDependencies: {
			$0.date.now = now
			$0.timeZone = .gmt
		}
		#expect(store.state.otherDataLocation == "/home/fixture/Sync/task")

		await store.send(.dataLocationBannerCloseButtonTapped) {
			$0.$dataLocationDismissals.withLock { $0 = [dismissal] }
		}
		#expect(store.state.otherDataLocation == nil)
		// What a relaunch reads back, rather than the reference this test shares.
		let stored = try #require(defaults.data(forKey: "dataLocationDismissals"))
		#expect(
			try JSONDecoder().decode(Set<ReplicaFeature.DataLocationDismissal>.self, from: stored)
				== [dismissal],
		)

		await store.send(.taskrcLoaded(dataLocationTaskrc("~/Sync/other"))) {
			$0.taskrc = dataLocationTaskrc("~/Sync/other")
		}
		#expect(store.state.otherDataLocation == "/home/fixture/Sync/other")

		// Another spelling of the folder closed before.
		await store.send(.taskrcLoaded(dataLocationTaskrc("/home/fixture/Sync/./task/"))) {
			$0.taskrc = dataLocationTaskrc("/home/fixture/Sync/./task/")
		}
		#expect(store.state.otherDataLocation == nil)

		var otherReplica = ReplicaFeature.State(bookmark: Data())
		otherReplica.directory = URL(filePath: "/Users/paul/.scratch/", directoryHint: .isDirectory)
		otherReplica.taskrc = dataLocationTaskrc("~/Sync/task")
		#expect(otherReplica.otherDataLocation == "/home/fixture/Sync/task")
	}

	@Test
	func `other data location is reported only for an attached taskrc`() {
		var state = ReplicaFeature.State(bookmark: Data())
		state.directory = replicaDirectory

		state.taskrc = dataLocationTaskrc("/Users/paul/.task/")
		#expect(state.otherDataLocation == nil)

		state.taskrc = dataLocationTaskrc("~/Sync/task")
		#expect(state.otherDataLocation == "/home/fixture/Sync/task")

		state.taskrc?.url = nil
		#expect(state.otherDataLocation == nil)
	}
}

/// The `tasks` streams a test's window opens, in the order it opens them.
private struct TaskStreams {
	typealias Stream = AsyncThrowingStream<Result<TaskSnapshot, ReplicaError>, any Error>

	private let continuations = LockIsolated<[Stream.Continuation]>([])

	subscript(index: Int) -> Stream.Continuation {
		continuations.value[index]
	}

	func make() -> Stream {
		let (stream, continuation) = Stream.makeStream()
		continuations.withValue { $0.append(continuation) }
		return stream
	}
}

/// When every test task was entered, so none has aged.
private let now = Date(timeIntervalSince1970: 1_790_000_000)

/// Each closed task Mark Pending releases once an edit kept it: the task, and the view it leaves.
private let releasingWrites: [(StoredTask, TaskView)] = [
	(storedTask(0, "Fix the bike", status: "completed", workingSetID: nil), .completed),
	(storedTask(0, "Fix the bike", status: "deleted", workingSetID: nil), .deleted),
]

private let replicaDirectory = URL(filePath: "/Users/paul/.task", directoryHint: .isDirectory)

private let taskrcFile = URL(filePath: "/Users/paul/.taskrc")

extension AsyncStream where Element: Sendable {
	/// A stream of `element` alone.
	fileprivate static func finished(yielding element: Element) -> Self {
		Self { continuation in
			continuation.yield(element)
			continuation.finish()
		}
	}
}

/// A Replica holding `tasks` that commits each plan to them, recording it and its Undo point's
/// name.
private func applying(
	_ tasks: [StoredTask],
	plans: LockIsolated<[WritePlan]>,
	undoNames: LockIsolated<[String]> = LockIsolated([]),
) -> @Sendable (WritePlan, String, URL) async throws -> ApplyOutcome {
	let replica = LockIsolated(tasks)
	return { plan, name, _ in
		plans.withValue { $0.append(plan) }
		undoNames.withValue { $0.append(name) }
		let tasks = replica.withValue { tasks in
			let applied = plan.applied(to: properties(of: tasks))
			for index in tasks.indices {
				tasks[index].properties = UUID(uuidString: tasks[index].uuid)
					.flatMap { applied[$0] } ?? tasks[index].properties
			}
			return tasks
		}
		return ApplyOutcome(isCommitted: true, snapshot: snapshot(tasks))
	}
}

/// The Taskrc at `taskrcFile`, attached, whose `data.location` is `location`.
private func dataLocationTaskrc(_ location: String) -> TaskrcClient.Loaded {
	let taskrc = Taskrc(path: taskrcFile.path(), environment: .fixture) { path in
		Taskrc.File(contents: "data.location=\(location)", realPath: path)
	}
	return TaskrcClient.Loaded(taskrc: taskrc, url: taskrcFile)
}

/// A window on the Replica, showing `tasks` in the order given, as the table shows them on TW's
/// defaults.
private func loadedState(
	_ tasks: [StoredTask],
	selection: Set<UUID> = [],
) throws -> ReplicaFeature.State {
	var state = ReplicaFeature.State(bookmark: Data())
	state.allRows = try tasks.map { try row($0) }
	state.directory = replicaDirectory
	state.isReplicaOpen = true
	state.rows = IdentifiedArray(uniqueElements: state.allRows)
	state.selection = selection
	state.storedTasks = tasks
	state.taskrc = TaskrcClient.Loaded(taskrc: .defaults, url: nil)
	return state
}

/// `tasks` as the Replica's read number `readIndex`.
private func snapshot(
	_ tasks: [StoredTask],
	readIndex: Int = 0,
	redoName: String? = nil,
) -> TaskSnapshot {
	TaskSnapshot(readIndex: readIndex, redoName: redoName, tasks: tasks)
}

/// Three pending tasks in a chain, each depending on the next: `first` on `first + 1`, and that on
/// `first + 2`, named Alpha, Beta and Gamma, then `suffix`.
private func chain(from first: Int = 0, suffix: String = "") -> [StoredTask] {
	func dependingOn(_ seed: Int) -> [String: String] {
		let uuid = UUID(seed).uuidString.lowercased()
		return ["dep_\(uuid)": "x", "depends": uuid]
	}
	return [
		storedTask(first, "Alpha" + suffix, workingSetID: first + 1, dependingOn(first + 1)),
		storedTask(first + 1, "Beta" + suffix, workingSetID: first + 2, dependingOn(first + 2)),
		storedTask(first + 2, "Gamma" + suffix, workingSetID: first + 3),
	]
}

/// A weekly Series named `description`: its template, seeded `template`, and a pending instance
/// seeded with each of `instances`, in `imask` order.
private func series(
	_ template: Int,
	_ description: String,
	instances: [Int],
) -> (instances: [StoredTask], template: StoredTask) {
	let recurrence = ["due": "1790600000", "recur": "weekly"]
	let parent = UUID(template).uuidString.lowercased()
	return (
		instances.enumerated().map { imask, seed in
			storedTask(
				seed,
				description,
				workingSetID: seed + 1,
				recurrence.merging(["imask": String(imask), "parent": parent]) { $1 },
			)
		},
		storedTask(
			template,
			description,
			status: "recurring",
			workingSetID: nil,
			recurrence.merging(["mask": String(repeating: "-", count: instances.count)]) { $1 },
		),
	)
}

/// The planner a window on TW's defaults writes with.
private let planner = WritePlanner(taskrc: .defaults, timeZone: .gmt)

/// `stored` as the table shows it on TW's defaults, at `now`.
private func row(
	_ stored: StoredTask,
	isBlocked: Bool = false,
	urgency: Double = 0,
) throws -> TaskRow {
	let task = Models.Task(stored, udaTypes: Taskrc.defaults.udaTypes)
	let row = task.flatMap { task in
		TaskRow(
			isBlocked: isBlocked,
			task: task,
			udaColumns: UDAColumn.all(in: .defaults),
			urgency: urgency,
			at: now,
		)
	}
	return try #require(row)
}

/// A task as the Replica stores it, entered at `now`.
private func storedTask(
	_ seed: Int,
	_ description: String,
	status: String = "pending",
	workingSetID: Int?,
	_ properties: [String: String] = [:],
) -> StoredTask {
	StoredTask(
		properties: properties.merging([
			"description": description,
			"entry": String(Int(now.timeIntervalSince1970)),
			"status": status,
		]) { $1 },
		uuid: UUID(seed).uuidString.lowercased(),
		workingSetID: workingSetID,
	)
}
