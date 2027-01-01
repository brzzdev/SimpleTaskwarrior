import Foundation

/// What turns one list of unique elements into another: the removes, then the moves one by one,
/// then the inserts. Each index is into the list as the step before left it, as `NSTableView` and
/// `NSOutlineView` take them.
struct ListChange {
	private(set) var inserted: IndexSet
	private(set) var moved: [(from: Int, to: Int)] = []
	private(set) var removed: IndexSet

	init<Element: Hashable>(from old: [Element], to new: [Element]) {
		let oldElements = Set(old)
		let newElements = Set(new)
		inserted = IndexSet(new.indices.filter { !oldElements.contains(new[$0]) })
		removed = IndexSet(old.indices.filter { !newElements.contains(old[$0]) })

		let kept = new.filter(oldElements.contains)
		let targets = Dictionary(uniqueKeysWithValues: zip(kept, kept.indices))
		// Each kept element as the place it belongs in, so the list is done once it counts up from 0.
		var list = old.compactMap { targets[$0] }
		for index in list.indices where list[index] != index {
			// One element moved down leaves every one it passed a place early, so it moves rather than
			// each of them.
			let isMovedDown = list[index + 1] == index
			guard let from = isMovedDown ? index : list[index...].firstIndex(of: index) else {
				continue
			}
			let to = isMovedDown ? list[index] : index
			list.insert(list.remove(at: from), at: to)
			moved.append((from, to))
		}
	}
}
