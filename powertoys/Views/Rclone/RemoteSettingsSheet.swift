import SamUI
import SwiftUI

struct RemoteSettingsSheet: View {
    let remote: RcloneRemote
    @Environment(\.dismiss) private var dismiss
    @State private var transfers = 0
    @State private var checkers = 0

    private var globalTransfers: Int {
        UserDefaults.standard.object(forKey: RcloneDefaults.transfersKey) != nil
            ? UserDefaults.standard.integer(forKey: RcloneDefaults.transfersKey)
            : RcloneDefaults.transfers
    }
    private var globalCheckers: Int {
        UserDefaults.standard.object(forKey: RcloneDefaults.checkersKey) != nil
            ? UserDefaults.standard.integer(forKey: RcloneDefaults.checkersKey)
            : RcloneDefaults.checkers
    }

    var body: some View {
        SamLinearSheet("\(remote.displayName) Settings", width: .medium, close: { dismiss() }) {
            SamLinearAppletGroup {
                SamLinearAppletRow("Files copied at once", detail: helpText(transfers, global: globalTransfers)) {
                    SamStepperField("Files copied at once", value: $transfers, in: 0...64)
                }
                SamLinearAppletRow("Files compared at once", detail: helpText(checkers, global: globalCheckers)) {
                    SamStepperField("Files compared at once", value: $checkers, in: 0...128)
                }
            }
        } footer: {
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(SamLinearButtonStyle(.push))
        }
        .onAppear {
            transfers = UserDefaults.standard.integer(forKey: RcloneDefaults.remoteTransfersKey(remote.name))
            checkers = UserDefaults.standard.integer(forKey: RcloneDefaults.remoteCheckersKey(remote.name))
        }
        .onChange(of: transfers) { _, value in
            UserDefaults.standard.set(value, forKey: RcloneDefaults.remoteTransfersKey(remote.name))
        }
        .onChange(of: checkers) { _, value in
            UserDefaults.standard.set(value, forKey: RcloneDefaults.remoteCheckersKey(remote.name))
        }
    }

    private func helpText(_ value: Int, global: Int) -> String {
        (value == 0 ? "0 uses the number in Limits (\(global) now)." : "Set to 0 to use the number in Limits (\(global)).")
            + " A change applies to the next transfer."
    }
}
