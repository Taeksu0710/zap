import SwiftUI
import AppKit

/// A bare `swift run`/command-line-launched SwiftUI app doesn't automatically
/// become the frontmost, key-window-owning app the way a double-clicked
/// `.app` bundle does — without this, the window is visible but never
/// receives keyboard focus, so typing into any TextField silently does
/// nothing.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let didOfferFDADefaultsKey = "net.youngsam.findfast.didOfferFDA"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        NSApp.windows.first?.makeKeyAndOrderFront(nil)

        // Deferred to the next run-loop turn: `NSAlert.runModal()` spins a
        // nested run loop immediately, which would block this method from
        // returning before SwiftUI has drawn the window — the user would see
        // a blank window behind the alert instead of the real UI.
        DispatchQueue.main.async { [weak self] in
            self?.offerFullDiskAccessIfNeeded()
        }
    }

    /// Without Full Disk Access, scanning the home directory still works, but
    /// macOS prompts separately the first time it touches each protected
    /// folder (Desktop, Documents, Downloads, ...) — one interruption per
    /// folder, scattered across the scan instead of a single upfront choice.
    /// Granting Full Disk Access once eliminates all of those individually.
    ///
    /// Shown at most once: if the user dismisses with "나중에", re-showing
    /// this on every single launch until they grant it would be exactly the
    /// kind of repeated-interruption annoyance it exists to prevent.
    private func offerFullDiskAccessIfNeeded() {
        guard !FullDiskAccess.isGranted else { return }
        guard !UserDefaults.standard.bool(forKey: Self.didOfferFDADefaultsKey) else { return }
        UserDefaults.standard.set(true, forKey: Self.didOfferFDADefaultsKey)

        let alert = NSAlert()
        alert.messageText = "전체 디스크 접근 권한 안내"
        alert.informativeText = """
            Zap은 기본적으로 홈 폴더를 검색합니다. 데스크탑, 문서, 다운로드 등 일부 폴더는 별도의 접근 권한이 필요할 수 있습니다.

            전체 디스크 접근을 허용하려면 시스템 설정에서 Zap을 추가한 뒤 앱을 다시 실행하세요. 권한 없이도 읽을 수 있는 폴더는 검색됩니다.
            """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "시스템 설정 열기")
        alert.addButton(withTitle: "나중에")

        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(
                URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
            )
        }
    }
}

@main
struct FindFastApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Zap") {
            ContentView()
        }
    }
}
