import AppKit
import Carbon.HIToolbox
import Testing
@testable import Zaber
@testable import ZaberCore

nonisolated private func line(_ text: String) -> Insight.Line { Insight.Line(text: text, rect: CGRect(x: 10, y: 10, width: 100, height: 30)) }

private func key(_ characters: String, _ code: Int, _ flags: NSEvent.ModifierFlags) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: UInt16(code))!
}

@Suite(.serialized) struct OrganizeTests {
    @Test func newShotIsNamedTaggedAndFound() async throws {
        let fixture = Fixture(lines: [line("Faktura za prosinec")]); defer { fixture.clean() }
        let item = try #require(await fixture.app.add(sampleImage(), source: .area, scale: 2))
        await fixture.app.waitForAnalysis()
        #expect(fixture.app.items[0].name == "Faktura za prosinec")
        #expect(fixture.app.insights[item.id]?.tags == ["Invoice"])
        fixture.app.query = "PROSINEC"
        #expect(fixture.app.visibleItems.count == 1)
        fixture.app.query = "leden"
        #expect(fixture.app.visibleItems.isEmpty)
        #expect(fixture.app.tagCounts.map(\.tag) == ["Invoice"])
    }

    @Test func givenNameStays() async throws {
        let fixture = Fixture(lines: [line("Other text")]); defer { fixture.clean() }
        await fixture.app.add(sampleImage(), name: "Browser window", source: .window, scale: 2)
        await fixture.app.waitForAnalysis()
        #expect(fixture.app.items[0].name == "Browser window")
    }

    @Test func renameDuringAnalysisWins() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        fixture.app.readText = { _ in try await Task.sleep(for: .milliseconds(300)); return [line("Automatic")] }
        let item = try #require(await fixture.app.add(sampleImage(), source: .area, scale: 2))
        await fixture.app.rename(item, to: "My name")
        await fixture.app.waitForAnalysis()
        #expect(fixture.app.items[0].name == "My name")
        #expect(fixture.app.insights[item.id] != nil)
        #expect(try await fixture.app.store.list().items[0].name == "My name")
    }

    @Test func trashDuringAnalysisIsQuiet() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        var errors = 0
        fixture.app.reportError = { _, _ in errors += 1 }
        fixture.app.readText = { _ in try await Task.sleep(for: .milliseconds(300)); return [line("Text")] }
        let item = try #require(await fixture.app.add(sampleImage(20, 20), source: .area, scale: 2))
        await fixture.app.moveToTrash(item)
        await fixture.app.waitForAnalysis()
        #expect(errors == 0 && fixture.app.insights[item.id] == nil)
        // Cleanup after the test: put back from the Trash and delete with the whole test folder.
        await fixture.app.restoreTrashed()
        #expect(fixture.app.items.map(\.id) == [item.id])
        await fixture.app.waitForAnalysis()
    }

    @Test func failureCanBeRetried() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        fixture.app.readText = { _ in throw LibraryError.unreadableImage }
        let item = try #require(await fixture.app.add(sampleImage(), source: .area, scale: 2))
        await fixture.app.waitForAnalysis()
        #expect(fixture.app.failedAnalyses == [item.id])
        fixture.app.readText = { _ in [line("It worked")] }
        fixture.app.analyzeAgain(item)
        await fixture.app.waitForAnalysis()
        #expect(fixture.app.failedAnalyses.isEmpty && fixture.app.items[0].name == "It worked")
    }

    @Test func modelSuggestionIsUsedOnlyWhenAllowed() async throws {
        for allowed in [true, false] {
            let fixture = Fixture(lines: [line("Invoice for December")]); defer { fixture.clean() }
            fixture.app.usesLanguageModel = allowed
            fixture.app.suggest = { _ in .init(name: "December invoice", tags: ["invoice", "Billing"], summary: "An invoice.") }
            let item = try #require(await fixture.app.add(sampleImage(), source: .area, scale: 2))
            await fixture.app.waitForAnalysis()
            #expect(fixture.app.items[0].name == (allowed ? "December invoice" : "Invoice for December"))
            #expect(fixture.app.insights[item.id]?.tags == (allowed ? ["Invoice", "Billing"] : ["Invoice"]))
            #expect((fixture.app.insights[item.id]?.summary != nil) == allowed)
        }
    }

    @Test func turnedOffReadsNothingAndTagsPersist() async throws {
        let fixture = Fixture(lines: [line("Text")]); defer { fixture.clean() }
        fixture.app.readsText = false
        let item = try #require(await fixture.app.add(sampleImage(), source: .area, scale: 2))
        await fixture.app.waitForAnalysis()
        #expect(fixture.app.insights.isEmpty)
        fixture.app.readsText = true
        await fixture.app.waitForAnalysis()
        await fixture.app.setTags(["Important"], for: item)
        await fixture.app.reload()
        await fixture.app.waitForAnalysis()
        #expect(fixture.app.insights[item.id]?.tags == ["Important"])
        fixture.app.query = "important"
        #expect(fixture.app.visibleItems.count == 1)
    }

    @Test func shortcutRecording() throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let app = fixture.app, recorder = ShortcutRecorder(model: app)
        var suspended: [Bool] = []
        app.suspendHotKeys = { suspended.append($0) }
        recorder.start(.area)
        recorder.handle(key("c", kVK_ANSI_C, .command))
        #expect(recorder.recording == .area && recorder.message != nil)
        recorder.handle(key("k", kVK_ANSI_K, [.control, .shift]))
        #expect(recorder.recording == nil && recorder.message == nil)
        #expect(app.shortcut(.area).label == "⌃⇧K" && suspended == [true, false])
        recorder.start(.window)
        recorder.handle(key("k", kVK_ANSI_K, [.control, .shift]))
        #expect(app.shortcut(.window).label == "⌃⌥2" && recorder.message != nil)
        app.registerHotKey = { _, shortcut in shortcut.label != "⌃9" }
        recorder.start(.screen)
        recorder.handle(key("í", kVK_ANSI_9, .control))
        #expect(app.shortcut(.screen).label == "⌃⌥3" && recorder.message?.contains("⌃9") == true)
        let reloaded = AppModel(root: fixture.root, defaults: UserDefaults(suiteName: fixture.suite)!)
        #expect(reloaded.shortcut(.area).label == "⌃⇧K")
        #expect(app.resetShortcuts() == nil && app.shortcut(.area).label == "⌃⌥1")
    }

    @Test func resetFreesShortcutsFirst() {
        let fixture = Fixture(); defer { fixture.clean() }
        let app = fixture.app
        #expect(app.setShortcut(Shortcut(keyCode: kVK_ANSI_9, flags: [.control, .option], key: "9"), for: .area) == nil)
        #expect(app.setShortcut(CaptureKind.area.defaultShortcut, for: .window) == nil)
        // Imitates the system: it won't give out a taken shortcut twice.
        var held: [CaptureKind: String] = [.area: "⌃⌥9", .window: "⌃⌥1", .screen: "⌃⌥3", .scroll: "⌃⌥4", .recording: "⌃⌥5"]
        app.suspendHotKeys = { if $0 { held = [:] } }
        app.registerHotKey = { kind, shortcut in
            held[kind] = nil
            guard !held.values.contains(shortcut.label) else { return false }
            held[kind] = shortcut.label
            return true
        }
        #expect(app.resetShortcuts() == nil)
        #expect(held == [.area: "⌃⌥1", .window: "⌃⌥2", .screen: "⌃⌥3", .scroll: "⌃⌥4", .recording: "⌃⌥5"])
    }

    @Test func systemShortcutIsRefused() throws {
        _ = NSApplication.shared
        let taken = try #require(HotKeys.systemShortcuts().first { $0.modifiers & UInt32(controlKey | cmdKey) != 0 })
        var flags: NSEvent.ModifierFlags = []
        if taken.modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if taken.modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if taken.modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if taken.modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        #expect(!HotKeys.register(id: 98, shortcut: Shortcut(keyCode: taken.keyCode, flags: flags, key: "X")) {})
        for kind in CaptureKind.allCases { #expect(!HotKeys.isUsedBySystem(kind.defaultShortcut)) }
    }

    @Test func trashSelectsVisibleNeighbour() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let app = fixture.app
        let first = try #require(await app.add(sampleImage(20, 20), source: .imported, scale: 1))
        await app.add(sampleImage(20, 20), source: .area, scale: 1)
        let last = try #require(await app.add(sampleImage(20, 20), source: .imported, scale: 1))
        app.filter = .imported
        app.selection = last.id
        await app.moveToTrash(last)
        #expect(app.selection == first.id)
        await app.restoreTrashed()
        await app.waitForAnalysis()
    }

    @Test func openEditorLearnsNewNameAndExportHidesBlurredTitle() async throws {
        let fixture = Fixture(lines: [line("John Sample")]); defer { fixture.clean() }
        let app = fixture.app
        var names: [String] = []
        app.renamed = { names.append($0.name) }
        let item = try #require(await app.add(sampleImage(), source: .area, scale: 1))
        await app.waitForAnalysis()
        #expect(names == ["John Sample"])
        let named = app.items[0]
        #expect(app.exportName(named, document: EditDocument()) == "John Sample")
        let blur = Annotation(kind: .blur, start: .zero, end: CGPoint(x: 300, y: 100), color: RGBA(0, 0, 0), width: 4)
        #expect(app.exportName(named, document: EditDocument(annotations: [blur])).hasPrefix("Screenshot"))
        #expect(app.exportName(named, document: nil).hasPrefix("Screenshot"))
        let window = EditorWindow(model: EditorModel(item: item, image: sampleImage(), document: EditDocument(), store: app.store), app: app)
        window.renamed(named)
        #expect(window.title == "John Sample" && window.model.item.name == "John Sample")
    }

    @Test func flushWaitsForRunningSave() async throws {
        let fixture = Fixture(); defer { fixture.clean() }
        let image = sampleImage(3000, 2000)
        let item = try #require(await fixture.app.add(image, source: .area, scale: 1))
        let editor = EditorModel(item: item, image: image, document: EditDocument(), store: fixture.app.store)
        var saved = 0
        editor.onSaved = { saved += 1 }
        editor.change { $0.style.padding = 0.2 }
        let running = Task { await editor.flush() }
        await Task.yield()
        await editor.flush()
        #expect(saved == 1)
        await running.value
        #expect(try fixture.app.store.savedDocument(item.id).style.padding == 0.2)
    }

    @Test func carbonRegistersAndReplaces() {
        _ = NSApplication.shared
        let shortcut = Shortcut(keyCode: kVK_F19, flags: [.control, .option, .shift, .command], key: "F")
        #expect(HotKeys.register(id: 99, shortcut: shortcut) {})
        #expect(HotKeys.register(id: 99, shortcut: shortcut) {})
        HotKeys.unregister(id: 99)
    }
}

@Suite struct RecognitionTests {
    /// Real recognition: a word from the screenshot finds it and its position matches the image.
    @Test func readsCzechText() async throws {
        let lines = try await Analyzer.readText(sampleImage(1200, 800, title: "Žluťoučký kůň platí fakturu"))
        let title = try #require(lines.first { $0.text.folded.contains("zlutoucky kun") })
        #expect(title.text.contains("fakturu"))
        #expect(title.rect.minY > 60 && title.rect.maxY < 160 && title.rect.minX > 280)
        #expect(Heuristics.tags(for: lines) == ["Invoice"])
    }
}
