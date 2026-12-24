import SwiftUI
import AVFAudio
import UIKit

@main
struct HengeApp: App {
    /// Answers for external display scenes before iOS 27 (LegacyExternalDisplay.swift).
    @UIApplicationDelegateAdaptor(HengeAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Order matters: HengeLog takes over stderr, so the engine's and the JIT
        // allocator's first lines land in Documents/henge.log too.
        HengeLog.start()
        HengeLog.log("boot", "address space: \(henge_largest_reservation_gb()) GB can be reserved in one piece")
        EngineTuning.apply()
        JITBootstrap.noteLaunchState()
        Entitlements.logState("app")
        // HengeVibe's chrome: a red tab bar, a near-black navy navigation bar, and light text everywhere.
        let tabBar = UITabBarAppearance()
        tabBar.configureWithOpaqueBackground()
        tabBar.backgroundColor = UIColor(red: 158 / 255, green: 20 / 255, blue: 38 / 255, alpha: 1)
        let item = tabBar.stackedLayoutAppearance
        item.selected.iconColor = .white
        item.selected.titleTextAttributes = [.foregroundColor: UIColor.white]
        item.normal.iconColor = UIColor.white.withAlphaComponent(0.68)
        item.normal.titleTextAttributes = [.foregroundColor: UIColor.white.withAlphaComponent(0.68)]
        UITabBar.appearance().standardAppearance = tabBar
        UITabBar.appearance().scrollEdgeAppearance = tabBar
        let navBar = UINavigationBarAppearance()
        navBar.configureWithOpaqueBackground()
        navBar.backgroundColor = UIColor(red: 4 / 255, green: 10 / 255, blue: 20 / 255, alpha: 1)
        navBar.titleTextAttributes = [.foregroundColor: UIColor.white]
        navBar.largeTitleTextAttributes = [.foregroundColor: UIColor.white]
        UINavigationBar.appearance().standardAppearance = navBar
        UINavigationBar.appearance().scrollEdgeAppearance = navBar
        UINavigationBar.appearance().compactAppearance = navBar
        UINavigationBar.appearance().tintColor = UIColor(red: 255 / 255, green: 86 / 255, blue: 98 / 255, alpha: 1)
        // Without the guard, a brk no debugger answers kills the app instead of failing.
        JITBootstrap.installTrapGuard()
        try? AVAudioSession.sharedInstance().setCategory(.playback, options: [.mixWithOthers])
        Machines.shared.collectImports()
        // The display question: does this iOS have Apple's paravirtualized graphics at all?
        for path in ["/System/Library/Frameworks/ParavirtualizedGraphics.framework/ParavirtualizedGraphics",
                     "/System/Library/PrivateFrameworks/ParavirtualizedGraphics.framework/ParavirtualizedGraphics"] {
            HengeLog.log("app", "\(path): \(dlopen(path, RTLD_LAZY) != nil ? "present" : "absent")")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .onOpenURL { url in HengeLog.log("app", "opened with \(url.absoluteString)") } // henge:// back from LocalDevVPN
        }
    }
}

struct RootView: View {
    // HomeView is not shown, but it still asks for this case, so keep it.
    enum Tab: Hashable { case mac, projects, settings, install }

    @ObservedObject private var jit = JITCoordinator.shared
    @ObservedObject private var vibe = VibeSession.shared
    @ObservedObject private var onboarding = OnboardingState.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var tab: Tab = .mac
    @State private var launchReady = false

    var body: some View {
        ZStack {
            TabView(selection: $tab) {
                MacBoxView(session: vibe)
                    .tabItem { Label("Mac", systemImage: "desktopcomputer") }
                    .tag(Tab.mac)
                ProjectsView()
                    .tabItem { Label("Projects", systemImage: "folder.fill") }
                    .tag(Tab.projects)
                VibeSettingsView(session: vibe)
                    .safeAreaInset(edge: .bottom) { ExtraCapabilitiesSettingsBar() }
                    .tabItem { Label("Settings", systemImage: "gearshape.fill") }
                    .tag(Tab.settings)
            }
            if !launchReady {
                VibeLoadingView()
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .preferredColorScheme(.dark)
        .background(WindowStyle(style: .dark))
        // Only present JIT setup here when onboarding is not showing. OnboardingView
        // presents it while its full-screen cover is up.
        .sheet(isPresented: Binding(
            get: { jit.showSetup && !onboarding.show },
            set: { if !$0 { jit.showSetup = false } }
        )) { JITSetupFlow() }
        // First launch: onboarding stays until it is done or the user continues without the entitlement.
        .fullScreenCover(isPresented: $onboarding.show) { OnboardingView() }
        .task {
            vibe.activate()
            try? await Task.sleep(nanoseconds: 900_000_000)
            withAnimation(.easeOut(duration: 0.25)) { launchReady = true }
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            JITBootstrap.refreshInstalledChecks()
            Machines.shared.collectImports()
            jit.enableAtLaunchIfAsked()
            // StikDebug can launch HengeVibe before it attaches. A task also runs
            // on the first appearance, when there may be no phase change.
            for _ in 0..<100 {
                guard !Task.isCancelled else { return }
                if JITBootstrap.prewarmed || JITBootstrap.isLive {
                    jit.objectWillChange.send()
                    return
                }
                if JITBootstrap.debuggedFlag || JITBootstrap.canGrantOwnJIT {
                    // Claiming the JIT region takes a second or two. Do it on a background
                    // thread so the run loop and VoiceOver keep answering.
                    await Task.detached(priority: .userInitiated) { JITBootstrap.prewarm() }.value
                    // Readiness lives outside the observable coordinator.
                    jit.objectWillChange.send()
                    return
                }
                do { try await Task.sleep(nanoseconds: 100_000_000) }
                catch { return } // going into the background cancels this wait
            }
        }
        .onChange(of: jit.attachGeneration) { _ in
            // The built-in helper attached: claim the JIT region off the main thread.
            Task.detached(priority: .userInitiated) {
                JITBootstrap.prewarm()
                await MainActor.run { JITCoordinator.shared.objectWillChange.send() }
            }
        }
    }
}

extension View {
    /// Husk's screens are written against an iOS 15 shim; Henge needs iOS 17, so this is the real thing.
    func hengeDestination<D: Hashable, C: View>(for data: D.Type, @ViewBuilder destination: @escaping (D) -> C) -> some View {
        navigationDestination(for: data, destination: destination)
    }
}
