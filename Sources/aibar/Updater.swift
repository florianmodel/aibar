import AppKit
import Sparkle

/// Thin wrapper around Sparkle. Stays inert until Info.plist carries a real SUPublicEDKey,
/// so dev builds never show Sparkle error alerts.
final class Updater: NSObject, SPUUpdaterDelegate {
    static let shared = Updater()
    private var controller: SPUStandardUpdaterController?

    private override init() {
        super.init()
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        if key.isEmpty || key == "REPLACE_WITH_PUBLIC_ED_KEY" {
            NSLog("aibar: updater disabled, SUPublicEDKey is not set in Info.plist")
            controller = nil
        } else {
            controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)
        }
    }

    /// An update relaunches aibar right away: keep the Dock space rather than restarting the Dock twice.
    func updaterWillRelaunchApplication(_ updater: SPUUpdater) { DockSpacer.keepOnQuit = true }

    var isAvailable: Bool { controller != nil }

    /// Accessory apps are never frontmost, so bring Sparkle's window forward first.
    func checkForUpdates() {
        guard let controller else {
            NSLog("aibar: update check skipped, updater disabled")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }
}
