import Foundation
import Taskrc
import TaskrcClient
import TestSupport

let taskrcFile = URL(filePath: "/Users/paul/.taskrc")

/// A Taskrc of `contents` attached from `taskrcFile`.
func attachedTaskrc(_ contents: String) -> TaskrcClient.Loaded {
	TaskrcClient.Loaded(taskrc: Taskrc(contents: contents), url: taskrcFile)
}
