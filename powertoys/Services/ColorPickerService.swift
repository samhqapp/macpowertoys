import AppKit
import Observation
import UniformTypeIdentifiers

@MainActor
protocol ColorSampling: AnyObject {
    func show(selectionHandler: @escaping @Sendable (NSColor?) -> Void)
}

extension NSColorSampler: ColorSampling {}

@Observable
@MainActor
final class ColorPickerService {
    private static var instance: ColorPickerService?
    /// An open page keeps the service after the tool goes off. A second one would run beside it, so it is used again.
    private static weak var last: ColorPickerService?
    static var shared: ColorPickerService {
        if let instance { return instance }
        let service = last ?? ColorPickerService()
        instance = service
        last = service
        return service
    }

    static func disable() { instance = nil }
    /// The running service; quit reads this, so a tool that is off never loads its library just to save it.
    private(set) static weak var current: ColorPickerService?

    private(set) var history: [ColorSample]
    private(set) var projects: [ColorProject]
    /// Projects ("Projects" in the UI), the level above palettes. Never empty.
    private(set) var workspaces: [CPWorkspace]
    /// The project the window and the quick panel both show.
    private(set) var currentWorkspaceID: UUID {
        didSet { defaults.set(currentWorkspaceID.uuidString, forKey: currentWorkspaceKey) }
    }
    private(set) var selectedProjectID: UUID? {
        didSet {
            if let selectedProjectID {
                defaults.set(selectedProjectID.uuidString, forKey: selectedProjectKey)
            } else {
                defaults.removeObject(forKey: selectedProjectKey)
            }
        }
    }
    var exportError: String?
    private(set) var isPicking = false
    var defaultFormat: ColorCopyFormat {
        didSet { defaults.set(defaultFormat.rawValue, forKey: formatKey) }
    }

    private let pasteboard: NSPasteboard
    private let sampler: any ColorSampling
    private let defaults: UserDefaults
    private let historyKey = "color-picker.history.v1"
    private let projectsKey = "color-picker.projects.v1"
    private let selectedProjectKey = "color-picker.selected-project.v1"
    private let workspacesKey = "color-picker.workspaces.v1"
    private let currentWorkspaceKey = "color-picker.current-workspace.v1"
    private let formatKey = "color-picker.format.v1"
    private let maximumHistory = 100
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    @ObservationIgnored private var actionObserver: NSObjectProtocol?
    isolated deinit {
        if let actionObserver { NotificationCenter.default.removeObserver(actionObserver) }
    }

    init(defaults: UserDefaults = .standard, sampler: any ColorSampling = NSColorSampler(),
         pasteboard: NSPasteboard = .general) {
        self.defaults = defaults
        self.pasteboard = pasteboard
        self.sampler = sampler
        history = defaults.data(forKey: historyKey)
            .flatMap { try? JSONDecoder().decode([ColorSample].self, from: $0) }?
            .compactMap(\.sanitized) ?? []
        // The move into projects runs in memory at every launch and is saved with the next change; it is the same
        // each time, so nothing is written here and undecodable saved data is never overwritten at launch.
        let moved = ColorLibrary(
            history: [],
            projects: defaults.data(forKey: projectsKey)
                .flatMap { try? JSONDecoder().decode([ColorProject].self, from: $0) } ?? [],
            workspaces: defaults.data(forKey: workspacesKey)
                .flatMap { try? JSONDecoder().decode([CPWorkspace].self, from: $0) } ?? []
        ).withWorkspaces
        projects = moved.projects
        workspaces = moved.workspaces
        currentWorkspaceID = defaults.string(forKey: currentWorkspaceKey).flatMap(UUID.init(uuidString:))
            .flatMap { id in moved.workspaces.contains { $0.id == id } ? id : nil } ?? moved.workspaces[0].id
        defaultFormat = defaults.string(forKey: formatKey)
            .flatMap(ColorCopyFormat.init(rawValue:)) ?? .hex
        selectedProjectID = defaults.string(forKey: selectedProjectKey)
            .flatMap(UUID.init(uuidString:))
            .flatMap { id in projects.contains(where: { $0.id == id }) ? id : nil }
        Self.current = self
        actionObserver = NotificationCenter.default.addObserver(forName: .toolActionRequested, object: nil, queue: .main) { [weak self] note in
            guard let self, let action = note.object as? ToolActionID else { return }
            Task { @MainActor [self, action] in
                switch action {
                case .colorPickerPick: self.pick()
                case .colorPickerCopyLast: self.copyLast()
                case .colorPickerQuick: _ = IndividualMenuBarController.shared.showColorPickerQuick()
                default: break
                }
            }
        }
    }

    func pick() {
        if DemoMode.blocks("color-picker.sampler") { return }
        guard !isPicking else { return }
        isPicking = true
        // No activate here: the user's app stays in front, so its copy format applies. The Pro drop loupe, which takes
        // the keys, activates by itself.
        if ProPackage.pickColorWithLoupe(onPick: { [weak self] in self?.addPicked($0) },
                                         onEnd: { [weak self] in self?.isPicking = false }) { return }
        sampler.show { [weak self] color in
            Task { @MainActor [weak self, color] in
                guard let self else { return }
                self.isPicking = false
                if let color { self.addPicked(color) }
            }
        }
    }

    private func addPicked(_ color: NSColor) {
        guard let converted = color.usingColorSpace(.sRGB) else { return }
        add(ColorSample(red: converted.redComponent, green: converted.greenComponent,
                        blue: converted.blueComponent, alpha: converted.alphaComponent))
    }

    func add(_ sample: ColorSample) {
        guard var latest = sample.sanitized else { return }
        // A locked palette takes no new colors; the pick goes to Unfiled.
        latest.projectID = isLocked(selectedProjectID) ? nil : selectedProjectID
        let previous = history.first { $0.projectID == latest.projectID && $0.matches(latest) }
        latest.isPinned = previous?.isPinned ?? false
        latest.name = latest.name ?? previous?.name
        latest.note = latest.note ?? previous?.note
        history.removeAll { $0.projectID == latest.projectID && $0.matches(latest) }
        history.insert(latest, at: 0)
        trimAndSave(projectID: latest.projectID)
        copyDefault(latest)
    }

    /// Copies in the default format, or the Pro format for the app the user pastes into.
    func copyDefault(_ sample: ColorSample) {
        guard let text = ProPackage.colorPickerText(sample) else { return copy(sample, as: defaultFormat) }
        copyText(text)
    }

    func copyText(_ text: String) {
        if DemoMode.blocks("color-picker.clipboard") { return }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func isLocked(_ projectID: UUID?) -> Bool {
        projectID.map { id in projects.contains { $0.id == id && $0.isLocked } } ?? false
    }

    /// One undoable change to colors and palettes (rename, note, sort, merge, remove repeats, lock). Undo restores the
    /// whole list as it was, so no color is lost on undo.
    func edit(_ actionName: String, undoManager: UndoManager?, _ change: (inout [ColorSample], inout [ColorProject]) -> Void) {
        var newHistory = history, newProjects = projects
        change(&newHistory, &newProjects)
        guard newHistory != history || newProjects != projects else { return }
        restore(newHistory, newProjects, undoManager: undoManager, actionName: actionName)
    }

    private func restore(_ newHistory: [ColorSample], _ newProjects: [ColorProject], undoManager: UndoManager?, actionName: String) {
        let oldHistory = history, oldProjects = projects, oldSelection = selectedProjectID
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.restore(oldHistory, oldProjects, undoManager: undoManager, actionName: actionName)
            service.selectedProjectID = oldSelection.flatMap { id in oldProjects.contains { $0.id == id } ? id : nil }
        }
        undoManager?.setActionName(actionName)
        history = newHistory
        projects = newProjects
        selectedProjectID = selectedProjectID.flatMap { id in newProjects.contains { $0.id == id } ? id : nil }
        save()
    }

    func copy(_ sample: ColorSample, as format: ColorCopyFormat) {
        if DemoMode.blocks("color-picker.clipboard") { return }
        pasteboard.clearContents()
        pasteboard.setString(sample.string(format), forType: .string)
    }

    func copyLast() {
        guard let sample = history.first else { return }
        copyDefault(sample)
    }

    func togglePin(_ id: UUID, undoManager: UndoManager? = nil) {
        guard let sample = history.first(where: { $0.id == id }) else { return }
        setPinned(id, to: !sample.isPinned, undoManager: undoManager,
                  actionName: sample.isPinned ? "Unpin Color" : "Pin Color")
    }

    private func setPinned(_ id: UUID, to pinned: Bool, undoManager: UndoManager?, actionName: String) {
        guard let index = history.firstIndex(where: { $0.id == id }), history[index].isPinned != pinned else { return }
        let previous = history[index].isPinned
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.setPinned(id, to: previous, undoManager: undoManager, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        history[index].isPinned = pinned
        save()
    }

    func remove(_ id: UUID, undoManager: UndoManager? = nil) {
        guard !isLocked(history.first { $0.id == id }?.projectID) else { return }
        removeSamples([id], undoManager: undoManager, actionName: "Delete Color")
    }

    func clearAll(undoManager: UndoManager? = nil) {
        removeSamples(Set(history.filter { !isLocked($0.projectID) }.map(\.id)), undoManager: undoManager, actionName: "Clear Colors")
    }

    private func removeSamples(_ ids: Set<UUID>, undoManager: UndoManager?, actionName: String) {
        let entries = history.enumerated().filter { ids.contains($0.element.id) }
        guard !entries.isEmpty else { return }
        let remainingCount = history.count - entries.count
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.restoreSamples(entries, remainingCount: remainingCount, undoManager: undoManager, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        history.removeAll { ids.contains($0.id) }
        save()
    }

    private func restoreSamples(_ entries: [(offset: Int, element: ColorSample)], remainingCount: Int, undoManager: UndoManager?, actionName: String) {
        let existing = Set(history.map(\.id))
        let missing = entries.filter { !existing.contains($0.element.id) }
        guard !missing.isEmpty else { return }
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.removeSamples(Set(missing.map { $0.element.id }), undoManager: undoManager, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        let newerCount = max(0, history.count - remainingCount)
        for entry in missing { history.insert(entry.element, at: min(entry.offset + newerCount, history.count)) }
        save()
    }

    @discardableResult
    func createProject(named name: String, undoManager: UndoManager? = nil) -> ColorProject? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canCreateProject(named: name) else { return nil }
        let project = ColorProject(name: name, workspaceID: currentWorkspaceID)
        let previousSelection = selectedProjectID
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.removeProject(project.id, selection: previousSelection, undoManager: undoManager)
        }
        undoManager?.setActionName("Create Color Project")
        projects.append(project)
        saveProjects()
        selectProject(project.id)
        return project
    }

    func canCreateProject(named name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !currentProjects.contains {
            $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    /// The palettes of the current project.
    var currentProjects: [ColorProject] { projects.filter { $0.workspaceID == currentWorkspaceID } }

    // MARK: Projects (CPWorkspace)

    func canNameWorkspace(_ name: String, except id: UUID? = nil) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !name.isEmpty && !workspaces.contains { $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    /// How many palettes and colors a project holds, for its row and the delete question.
    func contents(ofWorkspace id: UUID) -> (palettes: Int, colors: Int) {
        let ids = Set(projects.filter { $0.workspaceID == id }.map(\.id))
        return (ids.count, history.count(where: { $0.projectID.map(ids.contains) ?? false }))
    }

    /// Shows the project in the window and the quick panel; its first palette becomes the one picks go into.
    func selectWorkspace(_ id: UUID) {
        guard id != currentWorkspaceID, workspaces.contains(where: { $0.id == id }) else { return }
        currentWorkspaceID = id
        selectedProjectID = currentProjects.first?.id
    }

    @discardableResult
    func createWorkspace(named name: String, undoManager: UndoManager? = nil) -> CPWorkspace? {
        guard canNameWorkspace(name) else { return nil }
        let w = CPWorkspace(name: name.trimmingCharacters(in: .whitespacesAndNewlines))
        var next = library
        next.workspaces.append(w)
        applyWorkspaces(next, current: w.id, "New Project", undoManager)
        return w
    }

    func renameWorkspace(_ id: UUID, to name: String, undoManager: UndoManager? = nil) {
        guard canNameWorkspace(name, except: id), let i = workspaces.firstIndex(where: { $0.id == id }) else { return }
        var next = library
        next.workspaces[i].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        applyWorkspaces(next, current: currentWorkspaceID, "Rename Project", undoManager)
    }

    /// Removes the project with its palettes and their colors. The last project stays. One undo brings all back.
    func deleteWorkspace(_ id: UUID, undoManager: UndoManager? = nil) {
        guard workspaces.count > 1, workspaces.contains(where: { $0.id == id }) else { return }
        let gone = Set(projects.filter { $0.workspaceID == id }.map(\.id))
        var next = library
        next.workspaces.removeAll { $0.id == id }
        next.projects.removeAll { gone.contains($0.id) }
        next.history.removeAll { $0.projectID.map(gone.contains) ?? false }
        let current = currentWorkspaceID == id ? next.workspaces[0].id : currentWorkspaceID
        applyWorkspaces(next, current: current, "Delete Project", undoManager)
    }

    private func applyWorkspaces(_ next: ColorLibrary, current: UUID, _ actionName: String, _ undoManager: UndoManager?) {
        let old = library, oldCurrent = currentWorkspaceID, oldSelection = selectedProjectID
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.applyWorkspaces(old, current: oldCurrent, actionName, undoManager)
            service.selectedProjectID = oldSelection.flatMap { id in old.projects.contains { $0.id == id } ? id : nil }
        }
        undoManager?.setActionName(actionName)
        history = next.history
        projects = next.projects
        workspaces = next.workspaces
        if currentWorkspaceID != current {
            currentWorkspaceID = current
            selectedProjectID = currentProjects.first?.id
        }
        save()
    }

    func selectProject(_ id: UUID?, undoManager: UndoManager? = nil) {
        guard selectedProjectID != id, id == nil || projects.contains(where: { $0.id == id }) else { return }
        let previous = selectedProjectID
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            let restored = previous.flatMap { id in service.projects.contains { $0.id == id } ? id : nil }
            service.selectProject(restored, undoManager: undoManager)
        }
        undoManager?.setActionName("Change Color Project")
        selectedProjectID = id
    }

    private func removeProject(_ id: UUID, selection: UUID?, undoManager: UndoManager?) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        let project = projects[index]
        let assignedIDs = Set(history.filter { $0.projectID == id }.map(\.id))
        let previousSelection = selectedProjectID
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.restoreProject(project, at: index, assignedIDs: assignedIDs,
                                   selection: previousSelection, undoManager: undoManager)
        }
        undoManager?.setActionName("Create Color Project")
        projects.remove(at: index)
        for index in history.indices where assignedIDs.contains(history[index].id) { history[index].projectID = nil }
        selectedProjectID = selection.flatMap { id in projects.contains { $0.id == id } ? id : nil }
        save()
    }

    private func restoreProject(_ project: ColorProject, at index: Int, assignedIDs: Set<UUID>, selection: UUID?, undoManager: UndoManager?) {
        guard !projects.contains(where: { $0.id == project.id }) else { return }
        let previousSelection = selectedProjectID
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.removeProject(project.id, selection: previousSelection, undoManager: undoManager)
        }
        undoManager?.setActionName("Create Color Project")
        projects.insert(project, at: min(index, projects.count))
        for index in history.indices where assignedIDs.contains(history[index].id) && history[index].projectID == nil {
            history[index].projectID = project.id
        }
        selectedProjectID = selection.flatMap { id in projects.contains { $0.id == id } ? id : nil }
        save()
    }

    func samples(in projectID: UUID?) -> [ColorSample] {
        history.filter { $0.projectID == projectID }
    }

    func export(_ project: ColorProject, from window: NSWindow? = nil) {
        if DemoMode.blocks("color-picker.export") { return }
        let content = Self.css(for: samples(in: project.id))
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "css") ?? .plainText]
        panel.nameFieldStringValue = "\(project.name).css"
        panel.message = "Export \(project.name) colors as CSS"
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    try await Task.detached {
                        try Data(content.utf8).write(to: url, options: .atomic)
                    }.value
                } catch {
                    self?.exportError = error.localizedDescription
                }
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    static func css(for samples: [ColorSample]) -> String {
        let declarations = samples.enumerated().map { index, sample in
            let format: ColorCopyFormat = sample.alpha < 0.9995 ? .hexa : .hex
            return "  --color-\(index + 1): \(sample.string(format));"
        }
        return ([":root {"] + declarations + ["}", ""]).joined(separator: "\n")
    }

    // MARK: Color Picker Pro: editor, import, sync and backups

    static let libraryChanged = Notification.Name("ColorPickerService.libraryChanged")

    /// Changes a saved color in place; it keeps its id, pin, project and pick time. With `original`, one undo step goes
    /// back to it, so a whole slider drag undoes at once.
    func setColor(_ id: UUID, red: Double, green: Double, blue: Double, alpha: Double,
                  undoFrom original: ColorSample? = nil, undoManager: UndoManager? = nil) {
        guard let index = history.firstIndex(where: { $0.id == id }) else { return }
        let old = history[index]
        var raw = ColorSample(id: id, red: red, green: green, blue: blue, alpha: alpha,
                              createdAt: old.createdAt, isPinned: old.isPinned, projectID: old.projectID)
        raw.name = old.name
        raw.note = old.note
        guard let edited = raw.sanitized else { return }
        if let original, let undoManager {
            undoManager.registerUndo(withTarget: self) { [weak undoManager] service in
                service.setColor(id, red: original.red, green: original.green, blue: original.blue, alpha: original.alpha,
                                 undoFrom: edited, undoManager: undoManager)
            }
            undoManager.setActionName("Edit Color")
        }
        history[index] = edited
        // A slider step has no `original`; the drag's end has one and saves at once.
        if original == nil { scheduleSave() } else { save() }
    }

    /// A palette read from a file becomes a new project with its colors in file order; nothing is copied.
    /// The name gets " 2", " 3" when a project already has it. One undo removes the project and its colors.
    @discardableResult
    func importPalette(named name: String, colors: [ColorSample], undoManager: UndoManager? = nil) -> ColorProject? {
        let colors = colors.compactMap(\.sanitized)
        guard !colors.isEmpty else { return nil }
        let base = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Imported" : name
        var title = base, n = 2
        while !canCreateProject(named: title) { title = "\(base) \(n)"; n += 1 }
        guard let project = createProject(named: title, undoManager: undoManager) else { return nil }
        let now = Date()
        let samples = colors.prefix(maximumHistory).enumerated().map { i, c in
            var s = ColorSample(red: c.red, green: c.green, blue: c.blue, alpha: c.alpha,
                                createdAt: now.addingTimeInterval(-Double(i)), projectID: project.id)
            s.name = c.name
            return s
        }
        let ids = Set(samples.map(\.id))
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.removeSamples(ids, undoManager: undoManager, actionName: "Import Palette")
        }
        undoManager?.setActionName("Import Palette")
        history.insert(contentsOf: samples, at: 0)
        save()
        return project
    }

    var library: ColorLibrary { ColorLibrary(history: history, projects: projects, workspaces: workspaces) }

    /// Replaces every color and project with an iCloud copy or a backup. One undo puts the old library back.
    func replaceLibrary(_ library: ColorLibrary, undoManager: UndoManager? = nil) {
        let library = library.sanitized, old = self.library
        guard old != library else { return }
        undoManager?.registerUndo(withTarget: self) { [weak undoManager] service in
            service.replaceLibrary(old, undoManager: undoManager)
        }
        undoManager?.setActionName("Restore Colors")
        history = library.history
        projects = library.projects
        workspaces = library.workspaces
        if !workspaces.contains(where: { $0.id == currentWorkspaceID }) { currentWorkspaceID = workspaces[0].id }
        selectedProjectID = selectedProjectID.flatMap { id in projects.contains { $0.id == id } ? id : nil }
        save()
    }

    private func trimAndSave(projectID: UUID?) {
        let projectSamples = history.filter { $0.projectID == projectID }
        let pinned = projectSamples.filter(\.isPinned)
        // Newest by pick time, not list order: a palette sorted or dragged by hand still trims its oldest picks.
        let recent = projectSamples.filter { !$0.isPinned }.sorted { $0.createdAt > $1.createdAt }
            .prefix(max(0, maximumHistory - pinned.count))
        let keptIDs = Set((pinned + Array(recent)).map(\.id))
        let removed: [ColorPlacement] = history.enumerated()
            .filter { $0.element.projectID == projectID && !keptIDs.contains($0.element.id) }.map { ($0.offset, $0.element) }
        history.removeAll { $0.projectID == projectID && !keptIDs.contains($0.id) }
        save()
        if !removed.isEmpty { NotificationCenter.default.post(name: Self.oldestRemoved, object: self, userInfo: ["removed": removed]) }
    }

    /// A pick at the 100-color limit pushed out the oldest unpinned colors. `userInfo["removed"]` holds them as
    /// `[ColorPlacement]`, so the Pro window and quick panel can say so and put them back on Undo.
    static let oldestRemoved = Notification.Name("ColorPickerService.oldestRemoved")
    typealias ColorPlacement = (index: Int, sample: ColorSample)

    func flushPersistence() async throws {
        try persist()
    }

    // Saves on main at each change: a few KB into the in-memory defaults, so quit never waits on a
    // background task that a busy thread pool or low priority can hold past the shutdown deadline.
    private func save() {
        do {
            try persist()
            NotificationCenter.default.post(name: Self.libraryChanged, object: self)
        } catch {
            LogManager.shared.error("Color Picker could not save: \(error.localizedDescription)", source: "ColorPicker")
        }
    }

    /// Only the write waits. Pro sync must hear of the change now, or an iCloud copy that lands mid-drag replaces it.
    private func scheduleSave() {
        NotificationCenter.default.post(name: Self.libraryChanged, object: self)
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    private func persist() throws {
        saveTask?.cancel()
        saveTask = nil
        let historyData = try JSONEncoder().encode(history)
        let projectsData = try JSONEncoder().encode(projects)
        let workspacesData = try JSONEncoder().encode(workspaces)
        defaults.set(historyData, forKey: historyKey)
        defaults.set(projectsData, forKey: projectsKey)
        defaults.set(workspacesData, forKey: workspacesKey)
    }

    private func saveProjects() { save() }
}

#if MPT_DEMO
extension ColorPickerService {
    func demoSeed(_ samples: [ColorSample]) {
        history = samples
        projects = []
        selectedProjectID = nil
    }

    func demoSetPicking(_ picking: Bool) {
        isPicking = picking
    }
}
#endif
