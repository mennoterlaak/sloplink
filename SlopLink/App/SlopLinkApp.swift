import SwiftUI
import UIKit

@main
struct SlopLinkApp: App {
    var body: some Scene {
        WindowGroup {
            SlopLinkSceneRoot()
                .modifier(UITestDynamicTypeOverride())
        }
        .commands {
            SidebarCommands()
            SlopLinkCommands()
        }
    }
}

private struct UITestDynamicTypeOverride: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        #if DEBUG
            if ProcessInfo.processInfo.environment["SLOPLINK_UI_TEST_DYNAMIC_TYPE"] == "accessibility5" {
                content.dynamicTypeSize(.accessibility5)
            } else {
                content
            }
        #else
            content
        #endif
    }
}

private struct SlopLinkSettingsActionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var slopLinkShowSettings: (() -> Void)? {
        get { self[SlopLinkSettingsActionKey.self] }
        set { self[SlopLinkSettingsActionKey.self] = newValue }
    }
}

private struct SlopLinkCommands: Commands {
    @FocusedValue(\.slopLinkShowSettings) private var showSettings

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                showSettings?()
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(showSettings == nil)
        }
    }
}

private struct SlopLinkSceneRoot: View {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var model = AppModel.live()
    @StateObject private var appLock = AppLockController()
    @State private var enteredBackground = false

    var body: some View {
        ZStack {
            Group {
                if appLock.isUnlocked {
                    SlopLinkRootView()
                        .environmentObject(model)
                        .task { await model.start() }
                } else {
                    SlopLinkLockedView(lock: appLock)
                }
            }

            if scenePhase != .active {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()
                    .accessibilityHidden(true)
                    .zIndex(10)
            }
        }
        .task { await appLock.unlock() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active:
                let shouldResumeRemoteWorkspace = enteredBackground
                enteredBackground = false
                Task {
                    await model.setApplicationActive(true)
                    await appLock.unlock()
                    if shouldResumeRemoteWorkspace {
                        await model.resumeFromBackground()
                    }
                }
            case .background:
                enteredBackground = true
                appLock.lock()
                Task { await model.setApplicationActive(false) }
            case .inactive:
                Task { await model.setApplicationActive(false) }
            default:
                break
            }
        }
    }
}
