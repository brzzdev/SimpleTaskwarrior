# SimpleTaskwarrior

A native macOS client for Taskwarrior 3 data, where each window works on one replica alongside the `task` CLI.

## Language

**Replica**:
One Taskwarrior 3 data store: the TaskChampion database directory that `TASKDATA` points at. A window shows exactly one, and a Replica shows in at most one window.
_Avoid_: File, document, database, task list

**Taskrc**:
The Taskwarrior configuration file a **replica**'s window runs on, together with the files it includes, supplying its **UDA** definitions and **urgency** coefficients. It's the one paired with the replica, or else, in a Release build, the one the CLI reads by default: `$TASKRC`, then `~/.taskrc`. A Debug build has no default and runs on TW's defaults until one is paired.
_Avoid_: Config, settings, rc file

**Context**:
A named pair defined in a **taskrc**: a read filter narrowing which tasks show, and write modifications applied to new tasks, plus optional overrides of other taskrc settings. At most one is active.
_Avoid_: Workspace, perspective, filter

**UDA**:
A user-defined attribute declared in a **taskrc**, extending the attributes every task can carry.
_Avoid_: Custom field

**Urgency**:
The computed score that orders tasks, derived from a task's attributes and the **taskrc**'s coefficients; never stored.
_Avoid_: Priority, score

**Recurrence template**:
The hidden task with status `recurring` that defines a repeating task.
_Avoid_: Parent, recurring task

**Recurrence instance**:
A pending task generated from a **recurrence template**; the only form of a repeating task users work with.
_Avoid_: Occurrence, child

**Series**:
A **recurrence template** together with its **recurrence instances**; what a change to "all tasks" in a repeating task applies to.
_Avoid_: Recurring task, recurrence

**Undo point**:
The changes from one user action, undone together, whether by the app or by `task undo`. The app undoes only its own.
_Avoid_: Undo group, transaction, history entry

**Dependency chain**:
Tasks linked by dependencies, where one both blocks a task and is blocked by another. Completing or deleting that middle task breaks the chain, which a repair mends by moving its dependents onto what it depended on.
_Avoid_: Dependency tree, link, sequence
