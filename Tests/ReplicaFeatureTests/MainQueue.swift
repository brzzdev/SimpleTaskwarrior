import Foundation

/// Returns once the main queue has run the work already queued on it.
@MainActor
func mainQueueCaughtUp() async {
	await withCheckedContinuation { continuation in
		DispatchQueue.main.async {
			continuation.resume()
		}
	}
}
