import AppKit
import ComposableArchitecture
import SwiftNavigation
import Taskrc

/// A source list of the store's sidebar, which sends back its selection and the tags it hides, and
/// a footer naming the active Context.
final class SidebarController: NSViewController, NSGestureRecognizerDelegate, NSMenuDelegate,
	NSOutlineViewDataSource, NSOutlineViewDelegate
{
	private let contextFooter = NSStackView()
	private let contextLabel = truncatingLabel()
	/// Each project left expanded, in the sidebar or not, since the outline forgets an item it
	/// removes, such as between Pending and Completed.
	private var expandedProjects: Set<String> = []
	/// Set while the outline follows the store, so the changes it makes aren't sent back.
	private var isFollowingStore = false
	private let outline = SidebarOutline()
	private let store: StoreOf<ReplicaFeature>
	private var tree = SidebarTree()

	init(store: StoreOf<ReplicaFeature>) {
		self.store = store
		super.init(nibName: nil, bundle: nil)
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	override func loadView() {
		let view = NSView()
		let scrollView = NSScrollView()
		scrollView.documentView = outline
		scrollView.drawsBackground = false
		scrollView.hasVerticalScroller = true
		let info = NSButton(
			image: NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil)!,
			target: self,
			action: #selector(contextInfoButtonClicked(_:)),
		)
		info.isBordered = false
		info.setAccessibilityLabel(String(localized: "About the Context"))
		contextLabel.textColor = .secondaryLabelColor
		contextFooter.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
		contextFooter.setViews([contextLabel, info], in: .leading)
		for subview in [contextFooter, scrollView] {
			subview.translatesAutoresizingMaskIntoConstraints = false
			view.addSubview(subview)
		}
		NSLayoutConstraint.activate([
			contextFooter.bottomAnchor.constraint(equalTo: view.bottomAnchor),
			contextFooter.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			contextFooter.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			scrollView.bottomAnchor.constraint(equalTo: contextFooter.topAnchor),
			scrollView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			scrollView.topAnchor.constraint(equalTo: view.topAnchor),
			scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
		])
		self.view = view
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		let column = NSTableColumn()
		outline.addTableColumn(column)
		outline.outlineTableColumn = column
		outline.allowsEmptySelection = true
		outline.allowsMultipleSelection = true
		outline.floatsGroupRows = false
		outline.headerView = nil
		outline.rowSizeStyle = .default
		outline.style = .sourceList
		outline.dataSource = self
		outline.delegate = self
		outline.menu = NSMenu()
		outline.menu?.delegate = self
		let optionClick = NSClickGestureRecognizer(
			target: self,
			action: #selector(tagOptionClicked(_:)),
		)
		// So the outline never sees an ⌥-click on a tag, and selects nothing.
		optionClick.delaysPrimaryMouseButtonEvents = true
		optionClick.delegate = self
		outline.addGestureRecognizer(optionClick)

		observe { [weak self] in
			self?.updateOutline()
		}
		observe { [weak self] in
			guard let self else {
				return
			}
			let context = store.activeContext
			contextFooter.isHidden = context == nil
			contextLabel.stringValue = context.map { String(localized: "Context: \($0)") } ?? ""
		}
	}

	@objc
	func contextInfoButtonClicked(_ sender: NSButton) {
		let label = WrappingLabel(wrappingLabelWithString: contextSummary(
			skipped: store.runningTaskrc.contextWrite.skipped,
		))
		label.translatesAutoresizingMaskIntoConstraints = false
		let content = NSView()
		content.addSubview(label)
		NSLayoutConstraint.activate([
			label.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
			label.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
			label.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
			label.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
			label.widthAnchor.constraint(equalToConstant: contextPopoverWidth),
		])
		let controller = NSViewController()
		controller.view = content
		let popover = NSPopover()
		popover.behavior = .transient
		popover.contentViewController = controller
		// Above the button, which sits at the window's bottom. A button is flipped, so that's `minY`.
		popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
	}

	/// The first click of an ⌥-double-click alone, since a second would undo the first.
	func gestureRecognizer(
		_: NSGestureRecognizer,
		shouldAttemptToRecognizeWith event: NSEvent,
	) -> Bool {
		guard event.modifierFlags.contains(.option), event.clickCount == 1 else {
			return false
		}
		let point = outline.convert(event.locationInWindow, from: nil)
		return tag(atRow: outline.row(at: point)) != nil
	}

	@objc
	func hiddenTagMenuItemChosen(_ sender: NSMenuItem) {
		guard let tag = sender.representedObject as? String else {
			return
		}
		store.send(.hiddenTagToggled(tag))
	}

	/// Offers to hide or show a right-clicked tag, and nothing for any other row.
	func menuNeedsUpdate(_ menu: NSMenu) {
		menu.removeAllItems()
		let row = outline.clickedRow
		guard let tag = tag(atRow: row) else {
			return
		}
		let isHidden = tree.isHidden(.item(.tag(tag)))
		let item = NSMenuItem(
			title: isHidden
				? String(localized: "Show Tasks Tagged “\(tag)”")
				: String(localized: "Hide Tasks Tagged “\(tag)”"),
			action: #selector(hiddenTagMenuItemChosen(_:)),
			keyEquivalent: "",
		)
		item.representedObject = tag
		item.target = self
		menu.addItem(item)
	}

	func outlineView(_: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
		tree.children(of: item as? SidebarNode)[index]
	}

	func outlineView(_: NSOutlineView, isGroupItem item: Any) -> Bool {
		(item as? SidebarNode)?.item == nil
	}

	func outlineView(_: NSOutlineView, isItemExpandable item: Any) -> Bool {
		!tree.children(of: item as? SidebarNode).isEmpty
	}

	func outlineView(_: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
		tree.children(of: item as? SidebarNode).count
	}

	/// Leaves out the section headers and hidden tags, and leaves the selection as it was where
	/// that's all a click proposed. Unlike `shouldSelectItem`, this gates Select All too.
	func outlineView(
		_: NSOutlineView,
		selectionIndexesForProposedSelection proposed: IndexSet,
	) -> IndexSet {
		let selectable = proposed.filteredIndexSet { row in
			(outline.item(atRow: row) as? SidebarNode).map(tree.isSelectable) == true
		}
		return selectable.isEmpty && !proposed.isEmpty ? outline.selectedRowIndexes : selectable
	}

	/// Dims a hidden tag's symbol.
	func outlineView(_: NSOutlineView, tintConfigurationForItem item: Any) -> NSTintConfiguration? {
		(item as? SidebarNode).map(tree.isHidden) == true ? .monochrome : nil
	}

	func outlineView(
		_: NSOutlineView,
		typeSelectStringFor _: NSTableColumn?,
		item: Any,
	) -> String? {
		guard let node = item as? SidebarNode, tree.isSelectable(node) else {
			return nil
		}
		return node.title
	}

	func outlineView(_: NSOutlineView, viewFor _: NSTableColumn?, item: Any) -> NSView? {
		guard let node = item as? SidebarNode else {
			return nil
		}
		guard let item = node.item else {
			let cell = outline.reusedCell(HeaderCell.init)
			cell.textField?.stringValue = node.title
			return cell
		}
		let cell = outline.reusedCell(ItemCell.init)
		if let count = tree.counts[item] {
			cell.configure(count)
		}
		return cell
	}

	/// Also called for each expanded item below the one that collapses, which reopens with it unless
	/// its children collapse too.
	func outlineViewItemDidCollapse(_ notification: Notification) {
		guard
			let node = expandedNode(in: notification),
			case let .project(name)? = node.item,
			outline.isCollapsingChildren || outline.isItemExpanded(outline.parent(forItem: node))
		else {
			return
		}
		expandedProjects.remove(name)
	}

	func outlineViewItemDidExpand(_ notification: Notification) {
		guard let node = expandedNode(in: notification) else {
			return
		}
		if case let .project(name)? = node.item {
			expandedProjects.insert(name)
		}
		for child in tree.children(of: node) where startsExpanded(child) {
			outline.expandItem(child)
		}
	}

	func outlineViewSelectionDidChange(_: Notification) {
		guard !isFollowingStore else {
			return
		}
		let selection = Set(outline.selectedRowIndexes.compactMap {
			(outline.item(atRow: $0) as? SidebarNode)?.item
		})
		store.send(.binding(.set(\.sidebarSelection, selection)))
	}

	@objc
	func tagOptionClicked(_ recognizer: NSClickGestureRecognizer) {
		guard let tag = tag(atRow: outline.row(at: recognizer.location(in: outline))) else {
			return
		}
		store.send(.hiddenTagToggled(tag))
	}

	/// The node an expand or collapse notification is about.
	private func expandedNode(in notification: Notification) -> SidebarNode? {
		notification.userInfo?[outlineItemKey] as? SidebarNode
	}

	private func startsExpanded(_ node: SidebarNode) -> Bool {
		switch node {
		case let .item(.project(name)): expandedProjects.contains(name)
		case .item: false
		case .projects, .tags: true
		}
	}

	/// The tag `row` lists, or nil for any other row, or none.
	private func tag(atRow row: Int) -> String? {
		guard case let .tag(tag)? = (outline.item(atRow: row) as? SidebarNode)?.item else {
			return nil
		}
		return tag
	}

	/// Applies what changed below `parent` since `oldTree`. The outline ignores a change below a
	/// collapsed item, and reads that item's children when it's next expanded.
	private func updateChildren(of parent: SidebarNode?, from oldTree: SidebarTree) {
		let children = tree.children(of: parent)
		let change = ListChange(from: oldTree.children(of: parent), to: children)
		outline.removeItems(at: change.removed, inParent: parent)
		for (from, to) in change.moved {
			outline.moveItem(at: from, inParent: parent, to: to, inParent: parent)
		}
		outline.insertItems(at: change.inserted, inParent: parent)
		for (index, child) in children.enumerated() where !change.inserted.contains(index) {
			updateChildren(of: child, from: oldTree)
		}
	}

	/// Shows the store's sidebar and its selection, changing only the items that differ. A section
	/// starts expanded.
	private func updateOutline() {
		let oldTree = tree
		let newTree = SidebarTree(store.sidebar)
		isFollowingStore = true
		defer {
			isFollowingStore = false
		}
		NSAnimationContext.runAnimationGroup { context in
			context.duration = 0
			outline.beginUpdates()
			tree = newTree
			updateChildren(of: nil, from: oldTree)
			outline.endUpdates()
		}
		// Top down, so a node's parent is expanded by the time it's reached.
		for node in tree.nodes {
			let isExpandable = !tree.children(of: node).isEmpty
			let wasExpandable = !oldTree.children(of: node).isEmpty
			if
				let item = node.item,
				let oldCount = oldTree.counts[item],
				oldCount != tree.counts[item] || isExpandable != wasExpandable
			{
				outline.reloadItem(node)
			}
			if isExpandable, !wasExpandable, startsExpanded(node) {
				outline.expandItem(node)
			}
		}
		let rows = IndexSet(
			store.sidebarSelection
				.map { outline.row(forItem: SidebarNode.item($0)) }
				.filter { $0 >= 0 },
		)
		if outline.selectedRowIndexes != rows {
			outline.selectRowIndexes(rows, byExtendingSelection: false)
		}
	}
}

/// A row of the outline, which tells its items apart by equality: one of the sidebar's items, or a
/// section header.
private enum SidebarNode: Hashable {
	case item(SidebarItem)
	case projects
	case tags

	/// Nil for a section header.
	var item: SidebarItem? {
		guard case let .item(item) = self else {
			return nil
		}
		return item
	}

	var title: String {
		switch self {
		case let .item(item): item.title
		case .projects: String(localized: "Projects")
		case .tags: String(localized: "Tags")
		}
	}
}

private final class SidebarOutline: NSOutlineView {
	/// Whether the collapse under way takes in the item's children, as an ⌥-click's does.
	private(set) var isCollapsingChildren = false

	override func collapseItem(_ item: Any?, collapseChildren: Bool) {
		isCollapsingChildren = collapseChildren
		defer {
			isCollapsingChildren = false
		}
		super.collapseItem(item, collapseChildren: collapseChildren)
	}
}

/// The sidebar as the outline asks for it, by node.
private struct SidebarTree {
	private(set) var counts: [SidebarItem: Sidebar.Count] = [:]
	/// Every node, each after its parent.
	private(set) var nodes: [SidebarNode] = []

	/// The root's under nil.
	private var childrenByParent: [SidebarNode?: [SidebarNode]] = [:]

	init() {}

	/// The fixed views, then a Projects and a Tags section where either has any.
	init(_ sidebar: Sidebar) {
		add(sidebar.views, to: nil)
		if !sidebar.projects.isEmpty {
			add(.projects, to: nil)
			add(sidebar.projects, to: .projects)
		}
		if !sidebar.tags.isEmpty {
			add(.tags, to: nil)
			add(sidebar.tags, to: .tags)
		}
	}

	func children(of parent: SidebarNode?) -> [SidebarNode] {
		childrenByParent[parent] ?? []
	}

	/// Whether `node` is a hidden tag, which can't be selected.
	func isHidden(_ node: SidebarNode) -> Bool {
		node.item.flatMap { counts[$0] }?.isHidden == true
	}

	func isSelectable(_ node: SidebarNode) -> Bool {
		node.item != nil && !isHidden(node)
	}

	private mutating func add(_ node: SidebarNode, to parent: SidebarNode?) {
		childrenByParent[parent, default: []].append(node)
		nodes.append(node)
	}

	private mutating func add(_ counts: [Sidebar.Count], to parent: SidebarNode?) {
		for count in counts {
			self.counts[count.item] = count
			add(.item(count.item), to: parent)
		}
	}

	private mutating func add(_ projects: [Sidebar.Project], to parent: SidebarNode) {
		for project in projects {
			let item = SidebarItem.project(project.name)
			counts[item] = Sidebar.Count(count: project.count, item: item)
			add(.item(item), to: parent)
			add(project.children, to: .item(item))
		}
	}
}

extension SidebarItem {
	fileprivate var symbolName: String {
		switch self {
		case .project: "folder"
		case .tag: "tag"
		case .view(.completed): "checkmark.circle"
		case .view(.deleted): "trash"
		case .view(.pending): "tray"
		case .view(.waiting): "hourglass"
		}
	}

	/// A project by its last segment, since the tree shows the rest.
	fileprivate var title: String {
		switch self {
		case let .project(name): name.components(separatedBy: ".").last ?? name
		case let .tag(tag): tag
		case .view(.completed): String(localized: "Completed")
		case .view(.deleted): String(localized: "Deleted")
		case .view(.pending): String(localized: "Pending")
		case .view(.waiting): String(localized: "Waiting")
		}
	}
}

private final class HeaderCell: NSTableCellView {
	init() {
		super.init(frame: .zero)
		let label = NSTextField(labelWithString: "")
		label.translatesAutoresizingMaskIntoConstraints = false
		addSubview(label)
		NSLayoutConstraint.activate([
			label.centerYAnchor.constraint(equalTo: centerYAnchor),
			label.leadingAnchor.constraint(equalTo: leadingAnchor),
			label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
		])
		textField = label
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}
}

/// A symbol and a title, which AppKit sizes and places for the sidebar icon size, and a count.
private final class ItemCell: NSTableCellView {
	private let countLabel = NSTextField(labelWithString: "")
	private var isHiddenTag = false

	init() {
		super.init(frame: .zero)
		let symbol = NSImageView()
		let title = truncatingLabel()
		countLabel.translatesAutoresizingMaskIntoConstraints = false
		for subview in [symbol, title, countLabel] {
			addSubview(subview)
		}
		NSLayoutConstraint.activate([
			countLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
			countLabel.trailingAnchor.constraint(equalTo: trailingAnchor),
		])
		imageView = symbol
		textField = title
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) {
		fatalError("init(coder:) has not been implemented")
	}

	/// Ends the title, which AppKit lays out to the trailing edge, short of the count, and sets the
	/// count in the title's size.
	override func layout() {
		super.layout()
		guard let textField, let font = textField.font else {
			return
		}
		if countLabel.font?.pointSize != font.pointSize {
			countLabel.font = .monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
		}
		let title = textField.frame
		let isRightToLeft = userInterfaceLayoutDirection == .rightToLeft
		let width = isRightToLeft
			? title.maxX - countLabel.frame.maxX - countSpacing
			: countLabel.frame.minX - countSpacing - title.minX
		let edge: CGRectEdge = isRightToLeft ? .maxXEdge : .minXEdge
		textField.frame = title.divided(atDistance: max(0, width), from: edge).slice
	}

	/// Styles a hidden tag's title on every draw, since `super` drops the title's attributes.
	override func viewWillDraw() {
		super.viewWillDraw()
		guard isHiddenTag, let textField else {
			return
		}
		// Over the label's own attributes, which carry its font and truncation.
		let title = NSMutableAttributedString(attributedString: textField.attributedStringValue)
		title.addAttributes(
			[
				.foregroundColor: NSColor.secondaryLabelColor,
				.strikethroughStyle: NSUnderlineStyle.single.rawValue,
			],
			range: NSRange(location: 0, length: title.length),
		)
		textField.attributedStringValue = title
	}

	/// A hidden tag reads struck through and dimmed, with a slashed symbol.
	func configure(_ count: Sidebar.Count) {
		let item = count.item
		countLabel.stringValue = String(count.count)
		// A fixed view's count reads brighter than a project's or tag's.
		if case .view = item {
			countLabel.textColor = .secondaryLabelColor
		} else {
			countLabel.textColor = .tertiaryLabelColor
		}
		imageView?.image = NSImage(
			systemSymbolName: count.isHidden ? "tag.slash" : item.symbolName,
			// VoiceOver's only cue, since the strikethrough is visual alone.
			accessibilityDescription: count.isHidden ? String(localized: "Hidden") : nil,
		)
		isHiddenTag = count.isHidden
		textField?.stringValue = item.title
	}
}

/// What the Context's popover says: which of its parts apply, and the write defaults skipped.
private func contextSummary(skipped: [String]) -> String {
	let applies = String(
		localized: "The Context’s rc.* overrides and write defaults apply. Its read filter doesn’t: the sidebar and search narrow the list instead.",
	)
	guard !skipped.isEmpty else {
		return applies
	}
	let list = ListFormatter.localizedString(byJoining: skipped)
	return applies + " " + String(localized: "New tasks skip these write defaults: \(list).")
}

private let contextPopoverWidth: CGFloat = 260

/// Between an item's title and its count.
private let countSpacing: CGFloat = 8

/// Where an outline's expand and collapse notifications carry the item, as `NSOutlineView`
/// documents.
private let outlineItemKey = "NSObject"
