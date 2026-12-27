import SwiftUI
import SamUI

extension EnvironmentValues {
    @Entry var toolSettingsPage: String? = nil
}

/// The host owns the page, scrolling, and gutters. Each tool supplies only cards. A tool that is off shows them disabled,
/// so its settings must never start the tool: see `AppletHooks.settings`.
struct ToolSettingsContent: View {
    let toolID: String
    var pageID = ""

    var body: some View {
        settingsContent
            .environment(\.toolSettingsPage, pageID.isEmpty ? nil : pageID)
            .disabled(!SettingsManager.shared.isToolEnabled(toolID) || SettingsManager.shared.isToolTransitioning(toolID))
    }

    @ViewBuilder
    private var settingsContent: some View {
        if let settings = AppletHooks.find(toolID)?.settings {
            settings()
        } else {
            builtInSettings
        }
    }

    @ViewBuilder
    private var builtInSettings: some View {
        switch toolID {
        case "rclone": RcloneSettingsView()
        case "ruler": RulerLauncherSettingsView()
        case "awake": AwakeSettingsView()
        case "color-picker": ColorPickerSettingsView()
        case "text-extractor": TextExtractorSettingsView()
        #if MPT_EXTRAS
        case "portman": ProPackage.gate(toolID, AnyView(PortmanSettingsView()))
        case "logs": LogsSettingsView()
        #endif
        case "input-devices": InputDevicesSettingsContent()
        case "stage-manager":
            ProPackage.gate(toolID, AnyView(StageManagerSettingsView(page: WindowControlPage(rawValue: pageID) ?? .stageManager)))
        default:
            if SeparateApps.shared.tool(toolID) != nil { SeparateAppSettingsView(toolID: toolID) }
            else if let settings = ProPackage.settingsView(for: toolID) { settings }
            else { SamEmptyState("No settings available", systemImage: "slider.horizontal.3") }
        }
    }
}

/// The one place for Ruler settings. Each change saves the FreeRuler `prefs` and updates every open ruler.
struct RulerLauncherSettingsView: View {
    @State private var settings = SettingsManager.shared
    @State private var revision = 0

    var body: some View {
        let _ = revision
        VStack(alignment: .leading, spacing: SamLinearEditorialMetrics.blockGap) {
            SamLinearAppletSection("Ruler") {
                SamLinearAppletRow("Unit", systemImage: "ruler") {
                    SamLinearSegmented(choices: [(Unit.pixels, "px"), (.millimeters, "mm"), (.inches, "in")],
                                           selection: binding(\.unit, ruler: \.unit), accessibilityLabel: "Unit")
                }
                SamLinearAppletRow("Dimensions", systemImage: "arrow.up.left.and.arrow.down.right") {
                    HStack(spacing: 6) {
                        SamStepperField("Width", value: length(horizontal: true), in: 1...10000)
                        Text("×").linearText(color: SamLinearColor.muted)
                        SamStepperField("Height", value: length(horizontal: false), in: 1...10000)
                    }
                }
                SamLinearAppletRow("Ruler color", systemImage: "paintpalette") {
                    SamLinearColorWell("Ruler color", color: binding(\.rulerColor, ruler: \.rulerColor))
                }
            }
            SamLinearAppletSection("Behavior") {
                toggleRow("Keep rulers above other apps", \.floatRulers, glyph: "square.stack.3d.up")
                toggleRow("Drag touching rulers together", \.groupRulers, glyph: "link")
                toggleRow("Show ruler shadow", \.rulerShadow, glyph: "shadow")
            }
            AdvancedSettings {
                SamLinearAppletSection("Opacity") {
                    SamLinearAppletSliderRow("Marks and numbers", value: percent(\.foregroundOpacity, ruler: \.foregroundOpacity), in: 0.05...1, systemImage: "circle.lefthalf.filled")
                    SamLinearAppletSliderRow("Background", value: percent(\.backgroundOpacity, ruler: \.backgroundOpacity), in: 0.05...1, systemImage: "square.lefthalf.filled")
                    SamLinearAppletSliderRow("Border", value: percent(\.borderOpacity, ruler: \.borderOpacity), systemImage: "square.dashed")
                }
            }
            Button("Reset Ruler Settings", role: .destructive) { resetToFactoryDefaults() }
                .buttonStyle(SamLinearButtonStyle(.resetBlock))
        }
        .transformEnvironment(\.samLinearControlLook) { if $0 == nil { $0 = .quietRaised } }
        .disabled(!settings.isToolEnabled("ruler") || settings.isToolTransitioning("ruler"))
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in revision &+= 1 }
    }

    private func toggleRow(_ label: String, _ key: ReferenceWritableKeyPath<Prefs, Bool>, glyph: String) -> some View {
        SamLinearAppletRow(label, systemImage: glyph) {
            Toggle(label, isOn: binding(key)).toggleStyle(SamLinearSwitchStyle()).labelsHidden()
        }
    }

    /// `ruler` is the same value on each open ruler; nil for settings only the defaults hold.
    private func binding<Value>(_ key: ReferenceWritableKeyPath<Prefs, Value>,
                                ruler: WritableKeyPath<RulerSettings, Value>? = nil) -> Binding<Value> {
        Binding(get: { prefs[keyPath: key] }, set: { value in
            prefs[keyPath: key] = value
            // Read back: Prefs normalizes some values (the color) as they are written.
            if let ruler { AppDelegate.current?.updateOpenRulers { $0[keyPath: ruler] = prefs[keyPath: key] } }
            revision &+= 1
        })
    }

    private func percent(_ key: ReferenceWritableKeyPath<Prefs, Int>, ruler: WritableKeyPath<RulerSettings, Int>) -> Binding<Double> {
        let percent = binding(key, ruler: ruler)
        return Binding(get: { Double(percent.wrappedValue) / 100 }, set: { percent.wrappedValue = Int(($0 * 100).rounded()) })
    }

    // shortcut: whole units only (1 in steps for inches). Upgrade if decimals are asked for.
    private func length(horizontal: Bool) -> Binding<Int> {
        Binding(get: {
            let pixels = horizontal ? prefs.effectiveDefaultHorizontalLength() : prefs.effectiveDefaultVerticalLength()
            return Int(rulerDimensionValue(fromPixelLength: pixels, unit: prefs.unit, screen: NSScreen.main).rounded())
        }, set: { value in
            let pixels = Double(rulerPixelLength(fromDimensionValue: CGFloat(value), unit: prefs.unit, screen: NSScreen.main))
            if horizontal { prefs.defaultHorizontalLength = pixels } else { prefs.defaultVerticalLength = pixels }
            AppDelegate.current?.resizeOpenRulersToDefaults()
            revision &+= 1
        })
    }

    private func resetToFactoryDefaults() {
        prefs.resetRulerDefaultsToFactoryDefaults()
        AppDelegate.current?.updateOpenRulers { settings in
            let zeroCorner = settings.zeroCorner
            settings = RulerSettings(defaults: prefs)
            settings.zeroCorner = zeroCorner
        }
        AppDelegate.current?.resizeOpenRulersToDefaults()
        revision &+= 1
    }
}
