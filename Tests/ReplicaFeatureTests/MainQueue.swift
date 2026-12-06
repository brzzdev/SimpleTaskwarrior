import Foundation

/// Returns once the main queue has run the work already on it, such as the `observe` closure that
/// carries a change to the store into a view.
@MainActor
func mainQueueCaughtUp() async {
	await withCheckedContinuation { continuation in
		DispatchQueue.main.async {
			continuation.resume()
		}
	}
}
