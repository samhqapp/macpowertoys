import AppKit
import SamUI
import SwiftUI

@MainActor
enum MacPowerToysAbout {
    static let forum = SamAboutLink.forum()

    static let info: SamAboutInfo = {
        let repository = HostAppMetadata.repository
        return SamAboutInfo(
            tagline: "Small Mac utilities in one native app.",
            website: SamAboutLink("Website", title: "GitHub", url: repository),
            releaseNotes: SamAboutLink("Release notes", title: "Changelog", url: HostAppMetadata.releases),
            forum: forum,
            support: HostAppMetadata.contact,
            license: SamAboutLink("License and privacy", title: "MIT license",
                                      url: URL(string: "https://macpowertoys.samhq.app/terms")!),
            credits: [SamAboutLink("RSync UI engine", title: "Powered by rclone", url: URL(string: "https://rclone.org/")!)])
    }()

    static func update(_ checker: HostUpdateChecker) -> SamAboutUpdate {
        let state: SamAboutUpdate.State = switch checker.state {
        case .idle: .idle
        case .checking: .checking
        case .current: .current
        case .available(let version, _): .available(version)
        case .failed: .failed
        }
        let download: URL? = if case .available(_, let url) = checker.state { url } else { nil }
        return SamAboutUpdate(state, check: { checker.check() }, download: download)
    }

    static func show() {
        let size = SamAboutColorField.size
        SamAboutWindow.show(size: CGSize(width: size.width, height: size.height + 28)) {
            MacPowerToysAboutWindow()
        }
    }
}

private struct MacPowerToysAboutWindow: View {
    @State private var updates = HostUpdateChecker.shared
    var body: some View {
        VStack(spacing: 0) {
            SamAboutColorField(info: MacPowerToysAbout.info, update: MacPowerToysAbout.update(updates))
            Link(HostAppMetadata.contact, destination: HostAppMetadata.supportEmailURL)
                .font(.caption)
                .frame(height: 28, alignment: .top)
        }
        .background(SamLinearColor.window)
    }
}
