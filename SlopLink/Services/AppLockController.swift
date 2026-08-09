import LocalAuthentication
import SwiftUI

@MainActor
final class AppLockController: ObservableObject {
    @Published private(set) var isUnlocked = false
    @Published private(set) var isAuthenticating = false
    @Published private(set) var message: String?

    private let contextFactory: @Sendable () -> LAContext
    private let authenticationAvailability: (LAContext) -> (canEvaluate: Bool, error: NSError?)
    private let isUITest: Bool
    private var activeContext: LAContext?
    private var authenticationGeneration = 0

    init(
        contextFactory: @escaping @Sendable () -> LAContext = { LAContext() },
        environment: [String: String] = ProcessInfo.processInfo.environment,
        authenticationAvailability: @escaping (LAContext) -> (canEvaluate: Bool, error: NSError?) = {
            context in
            var error: NSError?
            let canEvaluate = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error)
            return (canEvaluate, error)
        }
    ) {
        self.contextFactory = contextFactory
        self.authenticationAvailability = authenticationAvailability
        #if DEBUG
            isUITest =
                environment["SLOPLINK_UI_TEST_DEMO"] == "1"
                || environment["SLOPLINK_UI_TEST_UNLOCK"] == "1"
        #else
            isUITest = false
        #endif
        if isUITest { isUnlocked = true }
    }

    func unlock() async {
        guard !isUnlocked, !isAuthenticating else { return }
        if isUITest {
            isUnlocked = true
            return
        }

        isAuthenticating = true
        message = nil
        authenticationGeneration += 1
        let generation = authenticationGeneration

        let context = contextFactory()
        activeContext = context
        context.localizedCancelTitle = String(localized: "Keep Locked")
        context.localizedFallbackTitle = String(localized: "Use iPad Passcode")
        let availability = authenticationAvailability(context)
        guard availability.canEvaluate else {
            #if DEBUG
                if availability.error?.domain == LAError.errorDomain,
                    availability.error?.code == LAError.passcodeNotSet.rawValue
                {
                    // Debug builds may run on dedicated, passcode-free development
                    // iPads. Release builds always retain device-owner authentication.
                    isUnlocked = true
                    isAuthenticating = false
                    activeContext = nil
                    return
                }
            #endif
            isUnlocked = false
            isAuthenticating = false
            activeContext = nil
            message =
                availability.error?.localizedDescription
                ?? String(localized: "Set an iPad passcode before using SlopLink.")
            return
        }

        do {
            let allowed = try await context.evaluatePolicy(
                .deviceOwnerAuthentication,
                localizedReason: String(localized: "Unlock access to your T3 Code environments.")
            )
            guard generation == authenticationGeneration else { return }
            isUnlocked = allowed
            if !allowed { message = String(localized: "Authentication was not completed.") }
        } catch {
            guard generation == authenticationGeneration else { return }
            isUnlocked = false
            message = error.localizedDescription
        }
        if generation == authenticationGeneration {
            isAuthenticating = false
            activeContext = nil
        }
    }

    func lock() {
        guard !isUITest else { return }
        authenticationGeneration += 1
        activeContext?.invalidate()
        activeContext = nil
        isAuthenticating = false
        isUnlocked = false
        message = nil
    }
}

struct SlopLinkLockedView: View {
    @ObservedObject var lock: AppLockController

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.shield.fill")
                .font(.system(size: 52, weight: .semibold))
                .foregroundStyle(.tint)
            Text("SlopLink Locked")
                .font(.title2.bold())
            Text("Authenticate to connect to your T3 Code environments.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 420)
            Button {
                Task { await lock.unlock() }
            } label: {
                Label("Unlock", systemImage: "faceid")
                    .frame(minWidth: 140)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(lock.isAuthenticating)
            if lock.isAuthenticating {
                ProgressView("Authenticating…")
            } else if let message = lock.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.background)
        .accessibilityIdentifier("sloplink-lock-screen")
    }
}
