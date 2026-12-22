import AVFoundation
import UIKit
import SwiftUI
import UserNotifications
import AudioToolbox

struct Session: Codable {
    var minutes = [25,5,15]
    var mode = 0
    var completed = 0
    var date = Date()
    var remaining = 1500
    var deadline: Date?
    var wasPaused: Bool?
    var sound = true
    var duration: Int { minutes[mode] * 60 }

    var paused: Bool { deadline == nil && (wasPaused ?? (remaining < duration)) }

    mutating func select(_ index: Int) {
        mode = index
        wasPaused = false
        remaining = duration
        deadline = nil
    }

    mutating func refresh(_ now: Date) {
        if !Calendar.current.isDate(date, inSameDayAs: now) {
            completed = 0
            date = now
        }
        guard let deadline else { return }
        remaining = max(0, Int(ceil(deadline.timeIntervalSince(now))))
        if remaining == 0 {
            if mode == 0 && Calendar.current.isDate(deadline, inSameDayAs: now) {
                completed += 1
            }
            select(mode == 0 ? (completed > 0 && completed % 4 == 0 ? 2 : 1) : 0)
        }
    }
}

@main struct PomodoroApp: App {
    var body: some Scene {
        WindowGroup { TimerView().preferredColorScheme(.dark).environment(\.locale, Locale(identifier: "en_US")) }
    }
}

struct TimerView: View {
    let names = ["Focus","Short break","Long break"]
    let alerts = UNUserNotificationCenter.current()
    @Environment(\.scenePhase) var phase
    @State private var state = (try? JSONDecoder().decode(Session.self, from: UserDefaults.standard.data(forKey:"session") ?? Data())) ?? Session()
    @StateObject private var music = MusicPlayer()
    let pulse = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    var running: Bool { state.deadline != nil }

    func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(state), forKey:"session")
    }

    func update() {
        let previous = state
        state.refresh(Date())
        if previous.mode != state.mode && state.sound && phase == .active && (previous.deadline?.timeIntervalSinceNow ?? -2) > -1 {
            AudioServicesPlaySystemSound(1005)
        }
        if previous.mode != state.mode || previous.completed != state.completed { save() }
    }

    func toggle() {
        if running {
            update()
            state.wasPaused = running
            state.deadline = nil
            alerts.removePendingNotificationRequests(withIdentifiers:["timer"])
        } else {
            let end = Date().addingTimeInterval(Double(state.remaining))
            state.wasPaused = false
            state.deadline = end
            Task { @MainActor in
                guard (try? await alerts.requestAuthorization(options:[.alert,.sound])) == true,
                      state.deadline == end, end.timeIntervalSinceNow > 0 else { return }
                let message = UNMutableNotificationContent()
                message.title = names[state.mode] + " complete"
                message.body = state.mode == 0 ? "Time for a break." : "Ready to focus?"
                if state.sound { message.sound = .default }
                let trigger = UNTimeIntervalNotificationTrigger(timeInterval:max(0.1,end.timeIntervalSinceNow), repeats:false)
                try? await alerts.add(UNNotificationRequest(identifier:"timer",content:message,trigger:trigger))
            }
        }
        save()
    }

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width * 0.66, (geo.size.height - 96) / 2.12)
            VStack(spacing: side * 0.12) {
                FlipCard(value: state.remaining / 60, side: side)
                FlipCard(value: state.remaining % 60, side: side)
                let width = min(144, (geo.size.width - 32) / 2)
                HStack(spacing: 12) {
                    Button(action: toggle) {
                        Label(running ? "Stop" : "Start", systemImage: running ? "stop.fill" : "play.fill")
                            .frame(width: width, height: 52)
                            .background(Color(white: 0.11), in: Capsule())
                    }
                    if state.paused {
                        Button {
                            state.select(0)
                            save()
                        } label: {
                            Label(state.mode == 0 ? "Reset" : "Skip",
                                  systemImage: state.mode == 0 ? "arrow.counterclockwise" : "forward.end.fill")
                                .frame(width: width, height: 52)
                                .background(Color(white: 0.11), in: Capsule())
                        }
                    }
                }
                .font(.headline)
                .foregroundStyle(Color(white: 0.85))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.black.ignoresSafeArea())
        .statusBarHidden()
        .onChange(of: running && phase == .active, initial: true) { _, keepAwake in
            UIApplication.shared.isIdleTimerDisabled = keepAwake
        }
        .onChange(of: running && phase != .background, initial: true) { _, active in
            if active, let end = state.deadline, end > Date() {
                music.start(until: end)
            } else {
                music.stop()
            }
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            music.stop()
        }
        .onAppear { update() }
        .onReceive(pulse) { _ in if phase == .active { update() } }
        .onChange(of:phase) { _, value in if value == .active { update() } }
    }
}

struct FlipCard: View {
    let value: Int
    let side: CGFloat

    var body: some View {
        let digits = Array(String(format: "%02d", value))
        let unit = side / (digits.count == 2 ? 540 : 630)
        ZStack {
            RoundedRectangle(cornerRadius: side * 0.075, style: .continuous)
                .fill(Color(white: 0.067))
            HStack(spacing: 36 * unit) {
                ForEach(digits.indices, id: \.self) { i in
                    FlippingDigit(number: digits[i], unit: unit)
                }
            }
            Rectangle().fill(.black).frame(height: side * 0.015)
        }
        .frame(width: side, height: side)
        .accessibilityLabel(String(value))
    }
}

struct FlippingDigit: View {
    let number: Character
    let unit: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previous: Character?
    @State private var progress = 1.0

    var body: some View {
        FlipLeaves(old: previous ?? number, new: number, unit: unit, progress: progress)
            .frame(width: 164 * unit, height: 390 * unit)
            .onChange(of: number) { old, _ in
                previous = old
                progress = 0
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.46)) {
                    progress = 1
                }
            }
    }
}

struct FlipLeaves: View, Animatable {
    let old: Character
    let new: Character
    let unit: CGFloat
    var progress: Double
    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    // Both leaves pivot on the same horizontal seam.
    func leaf(_ digit: Character, top: Bool, angle: Double = 0) -> some View {
        let edge: Alignment = top ? .top : .bottom
        return ClockDigit(number: digit)
            .fill(Color(white: 0.8))
            .frame(width: 164 * unit, height: 390 * unit)
            .frame(height: 195 * unit, alignment: edge)
            .clipped()
            .background(Color(white: 0.067))
            .overlay(Color.black.opacity(abs(angle) / 150))
            .compositingGroup()
            .rotation3DEffect(.degrees(angle), axis: (x: 1, y: 0, z: 0),
                              anchor: top ? .bottom : .top, perspective: 0.34)
            .frame(height: 390 * unit, alignment: edge)
    }

    @ViewBuilder var body: some View {
        if progress >= 1 || old == new {
            ClockDigit(number: new).fill(Color(white: 0.8))
        } else {
            ZStack {
                leaf(new, top: true)
                leaf(old, top: false)
                if progress < 0.5 {
                    leaf(old, top: true, angle: -180 * progress)
                } else {
                    leaf(new, top: false, angle: 180 * (1 - progress))
                }
            }
        }
    }
}

// Draw each numeral on the same 164 × 390 grid so the split never shifts.
struct ClockDigit: Shape {
    let number: Character

    func path(in rect: CGRect) -> Path {
        var p = Path()
        func move(_ x: CGFloat, _ y: CGFloat) { p.move(to: CGPoint(x:x,y:y)) }
        func line(_ x: CGFloat, _ y: CGFloat) { p.addLine(to: CGPoint(x:x,y:y)) }
        func curve(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) {
            p.addCurve(to: CGPoint(x:x,y:y), control1: CGPoint(x:a,y:b), control2: CGPoint(x:c,y:d))
        }
        func loop(_ top: CGFloat, _ bottom: CGFloat) {
            p.addRoundedRect(in: CGRect(x:27,y:top,width:110,height:bottom-top),cornerSize: CGSize(width:55,height:55))
        }
        func six() {
            move(137,104); line(137,83)
            curve(27,83,137,9,27,9); line(27,303)
            loop(173,363)
        }
        switch number {
        case "0": loop(27,363)
        case "1": move(25,87); line(98,34); line(98,387)
        case "2":
            move(27,114); line(27,84); curve(137,84,27,8,137,8)
            line(137,108); curve(121,166,137,135,133,144)
            line(27,342); line(27,360); line(164,360)
        case "3":
            move(27,104); line(27,83); curve(137,83,27,9,137,9)
            line(137,137); curve(82,192,137,174,119,192)
            line(60,192); line(82,192); curve(137,247,119,192,137,210)
            line(137,307); curve(27,307,137,381,27,381); line(27,287)
        case "4":
            move(114,387); line(114,30); line(101,30); line(27,239); line(27,265); line(164,265)
        case "5":
            move(164,30); line(32,30); line(32,210)
            curve(137,223,32,154,137,150)
            line(137,307); curve(27,307,137,381,27,381); line(27,293)
        case "6","9": six()
        case "7": move(0,30); line(137,30); line(137,59); line(43,380)
        default: loop(27,191); loop(191,363)
        }
        if number == "9" {
            p = p.applying(CGAffineTransform(translationX:164,y:390).scaledBy(x:-1,y:-1))
        }
        return p.strokedPath(StrokeStyle(lineWidth:54,lineJoin:.miter))
            .applying(CGAffineTransform(scaleX:rect.width/164,y:rect.height/390))
    }
}

final class MusicPlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    private let tracks = (Bundle.main.urls(forResourcesWithExtension: "mp3", subdirectory: "music") ?? [])
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    private var nextTrackIndex = 0
    private var player: AVAudioPlayer?
    private var deadline: Date?

    func start(until end: Date) {
        deadline = end
        guard player == nil else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback)
            try AVAudioSession.sharedInstance().setActive(true)
            playNext()
        } catch {
            print("Music unavailable: \(error)")
        }
    }

    private func playNext() {
        guard let deadline, Date() < deadline else { stop(); return }
        for _ in tracks.indices {
            let url = tracks[nextTrackIndex]
            nextTrackIndex = (nextTrackIndex + 1) % tracks.count
            guard let next = try? AVAudioPlayer(contentsOf: url) else { continue }
            next.delegate = self
            if next.play() {
                player = next
                return
            }
        }
        stop()
    }

    func audioPlayerDidFinishPlaying(_ finished: AVAudioPlayer, successfully flag: Bool) {
        guard finished === player else { return }
        playNext()
    }

    func stop() {
        guard deadline != nil else { return }
        deadline = nil
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
