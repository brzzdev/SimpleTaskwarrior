import Foundation

/// What turns one list of unique elements into another: the removes, then the fewest moves, one by
/// one, then the inserts. Each index is into the list as the step before left it, as `NSTableView`
/// and `NSOutlineView` take them.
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
		let staying = longestIncreasingRun(in: list)
		// Where the next element goes: right after the one before it.
		var place = 0
		for target in kept.indices {
			if staying.contains(target) {
				while list[place] != target {
					place += 1
				}
				place += 1
				continue
			}
			guard let from = list.firstIndex(of: target) else {
				continue
			}
			list.remove(at: from)
			let to = from < place ? place - 1 : place
			list.insert(target, at: to)
			moved.append((from, to))
			place = to + 1
		}
	}
}

/// The most of `values`, all distinct, that already count up, whatever lies between them.
private func longestIncreasingRun(in values: [Int]) -> Set<Int> {
	// The index of the lowest value a run of each length can end on, shortest first.
	var ends: [Int] = []
	var previous: [Int?] = []
	for (index, value) in values.enumerated() {
		var low = 0
		var high = ends.count
		while low < high {
			let middle = (low + high) / 2
			if values[ends[middle]] < value {
				low = middle + 1
			} else {
				high = middle
			}
		}
		previous.append(low > 0 ? ends[low - 1] : nil)
		if low == ends.count {
			ends.append(index)
		} else {
			ends[low] = index
		}
	}
	guard let last = ends.last else {
		return []
	}
	return Set(sequence(first: last) { previous[$0] }.map { values[$0] })
}
