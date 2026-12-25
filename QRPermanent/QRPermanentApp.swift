import SwiftUI
import SwiftData
import StoreKit

@main
struct QRPermanentApp: App {
    init() {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--qr-review-qa-reset") {
            UserDefaults.standard.removeObject(forKey: "qrPermanent.reviewOpeningCount")
            UserDefaults.standard.removeObject(forKey: "qrPermanent.reviewRequestedOnce")
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            AppLanguageRoot()
        }
        .modelContainer(for: QRCodeItem.self)
    }
}

// Root remains mounted while decoration is shown; real authentication and
// native navigation are not reconstructed or replaced by an animation.
private struct AppLanguageRoot: View {
    @AppStorage(AppLanguage.storageKey) private var selectedLanguage = AppLanguage.system.rawValue
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.requestReview) private var requestReview
    @AppStorage("qrPermanent.reviewOpeningCount") private var reviewOpeningCount = 0
    @AppStorage("qrPermanent.reviewRequestedOnce") private var reviewRequestedOnce = false
    @State private var countedActiveSession = false
    @State private var showsOpening = Self.showOpeningOnLaunch
    private static var showOpeningOnLaunch: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return !ProcessInfo.processInfo.arguments.contains("-AppleLanguages")
        #else
        return true
        #endif
    }
    @State private var startedAt: Date?

    @ViewBuilder private var rootContent: some View {
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--cleaner-progressive-proof") {
            CleanerProgressiveProofView()
        } else {
            RootTabView()
        }
        #else
        RootTabView()
        #endif
    }

    var body: some View {
        let language = AppLanguage.resolve(selectedLanguage, preferredLanguages: Locale.preferredLanguages)
        rootContent
            .environment(\.locale, Locale(identifier: language.rawValue))
            .environment(\.layoutDirection, language.isRightToLeft ? .rightToLeft : .leftToRight)
            .overlay {
                if showsOpening && !reduceMotion && !voiceOver {
                    TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                        OpeningLogoScene(seconds: startedAt.map { max(0, context.date.timeIntervalSince($0)) } ?? 0)
                    }
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { showsOpening = false }
                    .accessibilityHidden(true)
                }
            }
            .task(id: scenePhase) {
                guard showsOpening, scenePhase == .active else { return }
                guard !reduceMotion, !voiceOver else {
                    showsOpening = false
                    return
                }
                guard startedAt == nil else { return }
                startedAt = .now
                do { try await Task.sleep(for: .milliseconds(2480)) }
                catch { return }
                guard !Task.isCancelled else { return }
                showsOpening = false
            }
            .onChange(of: scenePhase) { _, phase in
                // Initial inactive/background phases are normal during a cold launch.
                // Only dismiss an animation that has actually begun.
                if phase != .active, startedAt != nil { showsOpening = false }
                // Returning from an iOS permission sheet (.inactive) is not
                // another opening. A true background -> foreground is.
                if phase == .background { countedActiveSession = false }
            }
            .task(id: scenePhase) { await considerReviewOnOpening() }
            #if DEBUG && targetEnvironment(simulator)
            .overlay(alignment: .bottomLeading) {
                if ProcessInfo.processInfo.arguments.contains("--qr-review-qa") {
                    Text(verbatim: "openings:\(reviewOpeningCount)|requested:\(reviewRequestedOnce)")
                        .font(.system(size: 1))
                        .accessibilityIdentifier("review-policy-evidence")
                        .allowsHitTesting(false)
                }
            }
            #endif
            .onChange(of: reduceMotion) { _, value in
                if value { showsOpening = false }
            }
            .onChange(of: voiceOver) { _, value in
                if value { showsOpening = false }
            }
    }

    @MainActor
    private func considerReviewOnOpening() async {
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-AppleLanguages") && !args.contains("--qr-review-qa") { return }
        #endif
        guard scenePhase == .active, !reviewRequestedOnce else { return }
        if !countedActiveSession {
            countedActiveSession = true
            reviewOpeningCount = min(5, max(0, reviewOpeningCount) + 1)
        }
        guard reviewOpeningCount >= 5 else { return }
        do { try await Task.sleep(for: .seconds(3)) }
        catch { return }
        guard !Task.isCancelled, scenePhase == .active, !reviewRequestedOnce else { return }
        reviewRequestedOnce = true
        // At most one request per install. StoreKit decides whether it may
        // actually present the system sheet (not presented through TestFlight).
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("--qr-review-qa") { return }
        #endif
        requestReview()
    }
}

private struct OpeningLogoScene: View {
    let seconds: Double
    static let blue = Color(red: 5.0 / 255.0, green: 65.0 / 255.0, blue: 228.0 / 255.0)

    private func smooth(_ value: Double) -> Double {
        let x = min(1.0, max(0.0, value))
        return x * x * (3 - 2 * x)
    }

    var body: some View {
        GeometryReader { proxy in
            let u = min(proxy.size.width / 720.0, 190.0 / 216.0)
            let reveal = smooth(seconds / 0.62)
            let exit = 1 - smooth((seconds - 2.02) / 0.24)
            let photosIn = smooth((seconds - 0.54) / 0.25)
            let swipe = smooth((seconds - 0.96) / 0.65)
            let binAlpha = smooth((seconds - 0.76) / 0.22) * (1 - smooth((seconds - 1.92) / 0.27)) * exit
            let lidOpen = smooth((seconds - 0.83) / 0.18) * (1 - smooth((seconds - 1.58) / 0.19))
            ZStack {
                Self.blue
                Image("OpeningMark")
                    .resizable().interpolation(.high).scaledToFit()
                    .frame(width: 216 * u)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: 216 * u * CGFloat(reveal))
                    }
                    .scaleEffect(CGFloat(0.93 + 0.07 * reveal + 0.018 * sin(.pi * reveal)))
                    .opacity(smooth(seconds / 0.16) * exit)
                OpeningPhoto(unit: u)
                    .rotationEffect(.degrees(8 + 8 * swipe))
                    .scaleEffect(CGFloat(1 - 0.5 * swipe))
                    .offset(x: CGFloat(82 + 68 * swipe) * u,
                            y: CGFloat(-119 - 42 * sin(.pi * swipe) + 18 * swipe) * u)
                    .opacity(photosIn * (1 - smooth((swipe - 0.77) / 0.23)) * 0.93 * exit)
                OpeningPhoto(unit: u)
                    .offset(x: 70 * u, y: -105 * u)
                    .opacity(photosIn * exit)
                OpeningTrash(unit: u, lidOpen: lidOpen)
                    .offset(x: 150 * u, y: -108 * u)
                    .opacity(binAlpha)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .opacity(1 - smooth((seconds - 2.20) / 0.28))
        }
    }
}

private struct OpeningPhoto: View {
    let unit: CGFloat
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10 * unit).fill(.white)
            Path { p in
                p.move(to: CGPoint(x: 9 * unit, y: 34 * unit))
                p.addLine(to: CGPoint(x: 24 * unit, y: 22 * unit))
                p.addLine(to: CGPoint(x: 31 * unit, y: 28 * unit))
                p.addLine(to: CGPoint(x: 39 * unit, y: 19 * unit))
                p.addLine(to: CGPoint(x: 51 * unit, y: 33 * unit))
            }
            .stroke(OpeningLogoScene.blue, style: StrokeStyle(lineWidth: 4 * unit, lineCap: .round, lineJoin: .round))
            Circle().fill(OpeningLogoScene.blue)
                .frame(width: 7 * unit, height: 7 * unit)
                .position(x: 15.5 * unit, y: 13.5 * unit)
        }
        .frame(width: 58 * unit, height: 45 * unit)
    }
}

private struct OpeningTrash: View {
    let unit: CGFloat
    let lidOpen: Double
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7 * unit).fill(.white)
                .frame(width: 38 * unit, height: 41 * unit)
                .overlay {
                    HStack(spacing: 5 * unit) {
                        ForEach(0..<3) { _ in
                            Capsule().fill(OpeningLogoScene.blue)
                                .frame(width: 3 * unit, height: 21 * unit)
                        }
                    }
                }
                .offset(y: 8 * unit)
            ZStack {
                Capsule().fill(.white).frame(width: 46 * unit, height: 7 * unit)
                Capsule().fill(.white).frame(width: 13 * unit, height: 7 * unit)
                    .offset(y: -5 * unit)
            }
            .rotationEffect(.degrees(-25 * lidOpen), anchor: .leading)
            .offset(x: CGFloat(-3 * lidOpen) * unit, y: CGFloat(-18 - 8 * lidOpen) * unit)
        }
        .frame(width: 60 * unit, height: 65 * unit)
    }
}
