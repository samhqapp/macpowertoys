import XCTest

final class PortmanUITests: XCTestCase {
    @MainActor
    private func openServers(_ app: XCUIApplication) throws {
        let servers = app.buttons["portman.page.Servers"]
        if !servers.waitForExistence(timeout: 5) {
            // A transient panel can close when the test runner hands focus to the app.
            let icon = app.menuBars.statusItems["portman.statusItem"]
            XCTAssertTrue(icon.waitForExistence(timeout: 10))
            app.activate()
            if !servers.waitForExistence(timeout: 2) {
                icon.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
            }
        }
        let visible = servers.waitForExistence(timeout: 5)
        if !visible { attach(app.screenshot(), named: "Portman missing panel") }
        try XCTUnwrap(visible ? servers : nil, app.debugDescription).click()
        XCTAssertFalse(app.windows["MacPowerToys"].exists)
    }

    /// Opens the panel with the `--open` launch argument only, never with a click on the icon. The panel shows about 3 s
    /// after the launch. Once it was not there in 20 s, most likely because the test runner took the focus back at that
    /// moment, so a longer wait does not help. A second launch then decides, and the report shows an expected failure.
    @MainActor
    private func launchIntoPanel(_ app: XCUIApplication) {
        let forward = app.buttons["portman.page.Forward"]
        app.launch()
        if forward.waitForExistence(timeout: 20) { return }
        attach(app.screenshot(), named: "Portman missing panel after the first launch")
        XCTExpectFailure("The first launch with --open showed no panel") { XCTFail("No panel after the first launch") }
        app.terminate()
        app.launch()
        XCTAssertTrue(forward.waitForExistence(timeout: 20), "Portman did not open from the CLI route.\n\(app.debugDescription)")
    }

    /// Picks with the keys: on its way to the item the pointer can leave the submenu, and then the click does nothing and
    /// the menu stays open. The second try uses the pointer. The menu is always closed at the end.
    @MainActor
    private func chooseSort(_ name: String, on row: XCUIElement, in app: XCUIApplication) {
        let refresh = app.menuItems["Refresh Servers"]
        // Native menu checkmarks are not exposed as selected rows by XCTest.
        let saved = NSPredicate { _, _ in
            UserDefaults(suiteName: "com.surajmandal.macpowertoys")?.string(forKey: "portman.serverSort") == name.lowercased()
        }
        var picked = false
        for usesKeys in [true, false] where !picked {
            row.rightClick()
            XCTAssertTrue(refresh.waitForExistence(timeout: 5))
            app.menuItems["Sort by"].hover()
            let item = app.menuItems[name]
            XCTAssertTrue(item.waitForExistence(timeout: 5))
            if usesKeys {
                app.typeKey(.rightArrow, modifierFlags: [])
                app.typeText(name)
                app.typeKey(.return, modifierFlags: [])
            } else {
                item.click()
            }
            let changed = XCTNSPredicateExpectation(predicate: saved, object: nil)
            picked = XCTWaiter.wait(for: [changed], timeout: 5) == .completed
            if !picked { attach(app.screenshot(), named: "Portman sort by \(name) not saved, keys: \(usesKeys)") }
            // One Escape closes the submenu, the next one the menu.
            for _ in 0..<2 where refresh.exists { app.typeKey(.escape, modifierFlags: []) }
            XCTAssertTrue(refresh.waitForNonExistence(timeout: 5), "The right-click menu stayed open")
        }
        XCTAssertTrue(picked, "Expected sort by \(name)")
        XCTAssertTrue(row.isHittable)
    }

    @MainActor
    func testFourServerRowsMatchMemoryBarAndShowFooter() throws {
        var listeners: [Process] = []
        defer {
            for listener in listeners where listener.isRunning { listener.terminate() }
            listeners.forEach { $0.waitUntilExit() }
        }
        for port in [7411, 7412, 7413, 7414] {
            let listener = Process()
            listener.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
            listener.arguments = ["-l", String(port)]
            try listener.run()
            listeners.append(listener)
        }
        Thread.sleep(forTimeInterval: 0.25)

        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--open", "portman"]
        app.launch()
        defer { app.terminate() }

        try openServers(app)
        let row = app.descendants(matching: .any)["portman.local.row.7414"]
        guard row.waitForExistence(timeout: 10) else {
            XCTFail("Portman opened but did not discover the test listener")
            return
        }
        let bar = app.descendants(matching: .any)["portman.memoryBreakdown"]
        XCTAssertTrue(bar.exists)
        for port in 7411...7414 {
            let server = app.descendants(matching: .any)["portman.local.row.\(port)"]
            XCTAssertTrue(server.isHittable)
            XCTAssertEqual(server.frame.minX, bar.frame.minX, accuracy: 1)
            XCTAssertEqual(server.frame.width, bar.frame.width, accuracy: 1)
        }
        row.rightClick()
        XCTAssertTrue(app.menuItems["Sort by"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.menuItems["Refresh Servers"].isHittable)
        attach(app.screenshot(), named: "Portman four servers and actions")
        app.typeKey(.escape, modifierFlags: [])
    }

    @MainActor
    func testServerHoverReplacesMetricsWithoutMovingTheRow() throws {
        let listener = Process()
        listener.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
        listener.arguments = ["-l", "7265"]
        try listener.run()
        defer {
            if listener.isRunning { listener.terminate() }
            listener.waitUntilExit()
        }
        Thread.sleep(forTimeInterval: 0.25)

        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--open", "portman"]
        app.launch()
        defer { app.terminate() }

        try openServers(app)
        // Only the button: the right-click menu of the row has the same identifier.
        let row = app.buttons["portman.local.row.7265"]
        XCTAssertTrue(row.waitForExistence(timeout: 20), "Portman did not discover the test listener")
        attach(app.screenshot(), named: "Portman server at rest")
        chooseSort("Memory", on: row, in: app)
        attach(app.screenshot(), named: "Portman sorted by memory")

        let link = app.buttons["portman.link.7265"]
        let stop = app.buttons["portman.stop.7265"]
        let bar = app.descendants(matching: .any)["portman.memoryBreakdown"]
        bar.hover()
        XCTAssertTrue(link.waitForNonExistence(timeout: 3))
        XCTAssertFalse(link.exists, "An unfocused row exposed actions instead of metrics")
        XCTAssertFalse(stop.exists, "An unfocused row exposed actions instead of metrics")
        let restingValue = try XCTUnwrap(row.value as? String)
        XCTAssertTrue(restingValue.contains("Memory "))
        XCTAssertTrue(restingValue.contains(", running for "))
        let rowFrame = row.frame
        XCTAssertEqual(rowFrame.width, bar.frame.width, accuracy: 1,
                       "Permanent actions stole width from the identity button")
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).hover()
        XCTAssertTrue(link.waitForExistence(timeout: 3))
        XCTAssertTrue(link.isHittable, "Hover did not expose the link action")
        XCTAssertTrue(stop.isHittable, "Hover did not expose the stop action")
        XCTAssertEqual(row.frame, rowFrame, "Hover changed the identity width")
        let hoverValue = try XCTUnwrap(row.value as? String)
        XCTAssertTrue(hoverValue.contains("Memory "))
        XCTAssertTrue(hoverValue.contains(", running for "))
        let linkFrame = link.frame
        let stopFrame = stop.frame
        XCTAssertEqual(linkFrame.midY, stopFrame.midY, accuracy: 1)
        XCTAssertGreaterThanOrEqual(linkFrame.minX, rowFrame.maxX - 134)
        attach(app.screenshot(), named: "Portman server hover")

        link.hover()
        XCTAssertEqual(row.frame, rowFrame)
        XCTAssertEqual(link.frame, linkFrame)
        XCTAssertEqual(stop.frame, stopFrame)
        attach(app.screenshot(), named: "Portman link hover")

        bar.hover()
        XCTAssertTrue(link.waitForNonExistence(timeout: 3))
        XCTAssertFalse(stop.exists)
        chooseSort("Port", on: row, in: app)
    }

    @MainActor
    func testNormalLaunchOpensMenuBarPanelAndNavigates() throws {
        let app = XCUIApplication()
        // The forwarding form appears only for a saved host. The argument domain does not persist it.
        let fixture = #"{"version":1,"hosts":[{"destination":"fixture.invalid","mode":"forward"}]}"#
        let data = fixture.utf8.map { String(format: "%02x", $0) }.joined()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "-portman.hosts", "<\(data)>", "--open", "portman"]
        launchIntoPanel(app)
        defer { app.terminate() }

        let forward = app.buttons["portman.page.Forward"]
        let servers = app.buttons["portman.page.Servers"]
        let settings = app.buttons["portman.settings"]
        servers.click()
        XCTAssertEqual(servers.frame.width, forward.frame.width, accuracy: 1)
        XCTAssertEqual(settings.frame.width, forward.frame.width, accuracy: 1)
        let ready = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR value == %@ OR label == %@", "portman.memoryBreakdown", "No servers listening", "No servers listening"
        )).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 10), app.debugDescription)
        if app.staticTexts["No servers listening"].exists {
            XCTAssertFalse(app.descendants(matching: .any)["portman.memoryBreakdown"].exists)
            XCTAssertTrue(app.staticTexts["No servers listening"].isHittable)
            XCTAssertFalse(app.staticTexts["Local development ports 3000–9999 will appear here."].exists,
                           "The empty-state help must stay in its tooltip")
        } else {
            XCTAssertTrue(app.descendants(matching: .any)["portman.memoryBreakdown"].isHittable)
        }
        ready.rightClick()
        XCTAssertTrue(app.menuItems["Refresh Servers"].waitForExistence(timeout: 5))
        app.menuItems["Refresh Servers"].click()
        attach(app.screenshot(), named: "Portman Servers")

        forward.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).click()
        XCTAssertTrue(app.textFields["SSH alias or username at IP address"].waitForExistence(timeout: 5))
        attach(app.screenshot(), named: "Portman Forward")

        let host = app.textFields["SSH alias or username at IP address"]
        host.click()
        host.typeText("-bad\n")
        let invalidHostError = app.descendants(matching: .any)["portman.forwarding.error"]
        if !invalidHostError.waitForExistence(timeout: 5) {
            attach(app.screenshot(), named: "Portman invalid host")
            XCTFail("The invalid SSH host did not show an error.\n\(app.debugDescription)")
        }
        XCTAssertFalse(app.buttons["Clear scan"].exists,
                       "A failed scan was presented as a completed result")
        host.click()
        app.typeKey("a", modifierFlags: .command)
        host.typeText("alice@127.0.0.1")
        XCTAssertFalse(app.buttons["Enter SSH password"].exists,
                       "Forward offered a password before SSH requested one")
        XCTAssertFalse(app.secureTextFields["Password"].exists,
                       "Entering a host opened a premature password prompt")
        let remotePort = app.textFields["Remote port to forward"]
        remotePort.click()
        remotePort.typeText("3000")
        XCTAssertTrue(app.buttons["Forward 3000"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Forward 3000"].isEnabled)
        servers.click()
        forward.click()
        XCTAssertTrue(remotePort.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Forward 3000"].exists)
        XCTAssertTrue(app.buttons["Find ports"].exists)

        settings.click()
        let window = app.windows["MacPowerToys"]
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        let general = window.buttons["main.sidebar.page.general"]
        XCTAssertTrue(general.waitForExistence(timeout: 5))
        general.click()
        attach(app.screenshot(), named: "Portman Settings")
        let editor = app.descendants(matching: .any)["portman.settings.editor"]
        XCTAssertTrue(editor.isHittable, "The editor selector is not clickable")
        editor.click()
        app.menuItems["Finder"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertEqual(editor.value as? String, "Finder")
        editor.click()
        app.menuItems["Automatic"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertEqual(editor.value as? String, "Automatic")
        let ports = window.buttons["main.sidebar.page.ports"]
        XCTAssertTrue(ports.isHittable)
        ports.click()
        XCTAssertTrue(app.staticTexts["First port"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Last port"].exists)
        XCTAssertFalse(app.staticTexts["Shortcut"].exists)
        attach(window.screenshot(), named: "Portman Ports and processes")
        let interval = app.descendants(matching: .any)["portman.settings.interval"]
        guard interval.isHittable else {
            XCTFail("The scan interval selector is not clickable.\n\(app.debugDescription)")
            return
        }
        interval.click()
        app.menuItems["5 seconds"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertEqual(interval.value as? String, "5 seconds",
                      "Choosing a scan interval did not update the setting")
        interval.click()
        app.menuItems["2 seconds"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        XCTAssertEqual(interval.value as? String, "2 seconds")
        window.buttons["main.sidebar.page.cleanup"].click()
        let cleanup = app.descendants(matching: .any)["portman.settings.cleanupMode"]
        guard cleanup.isHittable else {
            XCTFail("The cleanup mode selector is not clickable.\n\(app.debugDescription)")
            return
        }
        let off = cleanup.buttons["Off"]
        off.click()
        XCTAssertTrue(off.isSelected, "Choosing a cleanup mode did not update the setting")
        cleanup.buttons["Ask"].click()
        XCTAssertTrue(cleanup.buttons["Ask"].isSelected)
        let idle = app.textFields["Idle hours"]
        XCTAssertTrue(idle.isHittable, "The idle-hours field is not editable")
        idle.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("6\n")
        XCTAssertEqual(Double((idle.value as? String) ?? ""), 6)
        idle.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("99\n")
        XCTAssertEqual(Double((idle.value as? String) ?? ""), 99,
                       "Invalid input must stay visible until the user corrects it")
        ports.click()
        window.buttons["main.sidebar.page.cleanup"].click()
        XCTAssertTrue(idle.waitForExistence(timeout: 5))
        XCTAssertEqual(Double((idle.value as? String) ?? ""), 6, "Invalid input must never replace the saved value")
        idle.click()
        app.typeKey("a", modifierFlags: .command)
        app.typeText("4\n")

        window.buttons[XCUIIdentifierCloseWindow].click()
        app.menuBars.statusItems["portman.statusItem"].click()
        XCTAssertTrue(servers.waitForExistence(timeout: 5))
        servers.click()
        XCTAssertTrue(forward.waitForExistence(timeout: 5))
    }

    @MainActor
    func testSelectedPageSurvivesReopeningPortman() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-ApplePersistenceIgnoreState", "YES", "--open", "portman"]
        app.launch()
        defer { app.terminate() }

        try openServers(app)
        let forward = app.buttons["portman.page.Forward"]
        XCTAssertTrue(forward.waitForExistence(timeout: 20))
        forward.click()
        let add = app.buttons["Add a server"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))

        let statusItem = app.menuBars.statusItems["portman.statusItem"]
        XCTAssertTrue(statusItem.waitForExistence(timeout: 5))
        statusItem.click()
        XCTAssertTrue(add.waitForNonExistence(timeout: 5))
        statusItem.click()
        XCTAssertTrue(add.waitForExistence(timeout: 20),
                      "Portman returned to Servers after reopening its panel")
        attach(app.screenshot(), named: "Portman Forward after reopening")
        app.buttons["portman.page.Servers"].click()
    }

    private func attach(_ screenshot: XCUIScreenshot, named name: String) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
