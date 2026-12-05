import SwiftUI
import GameController
import AVFoundation
import CoreLocation
import Combine

@main
struct ControllerLEDApp: App {
var body: some Scene {
    WindowGroup {
        ContentView()
    }
}
}

final class BackgroundKeeper {
private let engine = AVAudioEngine()
private let player = AVAudioPlayerNode()
private var configured = false
private(set) var isRunning = false
private var observers: [NSObjectProtocol] = []

func start() {
    isRunning = true
    activate()

    if observers.isEmpty {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let self = self, self.isRunning else { return }
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt ?? 0
            if AVAudioSession.InterruptionType(rawValue: raw) == .ended {
                self.activate()
            }
        })
        observers.append(center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self, self.isRunning else { return }
            self.configured = false
            self.activate()
        })
    }
}

func stop() {
    isRunning = false
    player.stop()
    engine.stop()
}

func restartIfNeeded() {
    guard isRunning else { return }
    if !engine.isRunning || !player.isPlaying {
        activate()
    }
}

private func activate() {
    do {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try session.setActive(true)

        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        if !configured {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
            configured = true
        }

        player.stop()
        let frames: AVAudioFrameCount = 44100
        if let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) {
            buffer.frameLength = frames
            if let data = buffer.floatChannelData?[0] {
                for i in 0..<Int(frames) {
                    data[i] = Float.random(in: -0.0001...0.0001)
                }
            }
            player.scheduleBuffer(buffer, at: nil, options: .loops)
        }

        if !engine.isRunning {
            try engine.start()
        }
        player.play()
    } catch {
        print("BackgroundKeeper audio error: \(error)")
    }
}
}

final class LocationKeeper: NSObject, ObservableObject, CLLocationManagerDelegate {
private let manager = CLLocationManager()
@Published var isAuthorized = false

override init() {
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
    manager.allowsBackgroundLocationUpdates = true
    manager.pausesLocationUpdatesAutomatically = false
}

func requestPermissionAndStart() {
    manager.requestWhenInUseAuthorization()
    manager.startUpdatingLocation()
}

func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    switch manager.authorizationStatus {
    case .authorizedWhenInUse, .authorizedAlways:
        isAuthorized = true
        manager.startUpdatingLocation()
    default:
        isAuthorized = false
    }
}
}

final class ControllerLEDManager: ObservableObject {
@Published var connectedControllers: [String] = []
@Published var selectedColor: Color = .cyan
@Published var keepAliveEnabled: Bool = true
@Published var statusMessage: String = "Searching for controllers..."

private let audioKeeper = BackgroundKeeper()
private var cancellables = Set<AnyCancellable>()

init() {
    refreshControllers()
    registerObservers()
    if keepAliveEnabled {
        audioKeeper.start()
    }
}

private func registerObservers() {
    NotificationCenter.default.publisher(for: .GCControllerDidConnect)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.refreshControllers()
            self?.applyColorToAllControllers()
        }
        .store(in: &cancellables)

    NotificationCenter.default.publisher(for: .GCControllerDidDisconnect)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.refreshControllers()
        }
        .store(in: &cancellables)
}

func refreshControllers() {
    let controllers = GCController.controllers()
    connectedControllers = controllers.map { $0.vendorName ?? "Game Controller" }
    if controllers.isEmpty {
        statusMessage = "No controller connected"
    } else {
        statusMessage = "\(controllers.count) controller(s) connected"
    }
}

func applyColorToAllControllers() {
    let uiColor = UIColor(selectedColor)
    var red: CGFloat = 0
    var green: CGFloat = 0
    var blue: CGFloat = 0
    var alpha: CGFloat = 0
    uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)

    var updatedCount = 0
    for controller in GCController.controllers() {
        if let light = controller.light {
            light.color = GCColor(
                red: Float(red),
                green: Float(green),
                blue: Float(blue)
            )
            updatedCount += 1
        }
    }

    if GCController.controllers().isEmpty {
        statusMessage = "Connect a DualSense / DualShock / supported controller first"
    } else if updatedCount == 0 {
        statusMessage = "Connected controller does not expose light API"
    } else {
        statusMessage = "Updated LED on \(updatedCount) controller(s)"
    }
}

func setKeepAlive(_ enabled: Bool) {
    keepAliveEnabled = enabled
    if enabled {
        audioKeeper.start()
    } else {
        audioKeeper.stop()
    }
}

func ensureBackgroundRunning() {
    audioKeeper.restartIfNeeded()
}
}

struct ContentView: View {
@StateObject private var manager = ControllerLEDManager()
@StateObject private var locationKeeper = LocationKeeper()
@Environment(\.scenePhase) private var scenePhase

private let presets: [(String, Color)] = [
    ("Cyan", .cyan),
    ("Red", .red),
    ("Green", .green),
    ("Purple", .purple),
    ("Amber", .orange),
    ("White", .white)
]

var body: some View {
    NavigationView {
        Form {
            Section(header: Text("Controller LED")) {
                ColorPicker("LED Color", selection: $manager.selectedColor, supportsOpacity: false)
                    .onChange(of: manager.selectedColor) { _ in
                        manager.applyColorToAllControllers()
                    }

                LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], spacing: 10) {
                    ForEach(presets, id: \.0) { name, color in
                        Button(action: {
                            manager.selectedColor = color
                            manager.applyColorToAllControllers()
                        }) {
                            HStack {
                                Circle()
                                    .fill(color)
                                    .frame(width: 16, height: 16)
                                Text(name)
                                    .foregroundColor(.primary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(Color(.secondarySystemBackground))
                            .cornerRadius(8)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Button("Apply Color Now") {
                    manager.applyColorToAllControllers()
                }
            }

            Section(header: Text("Connected Controllers")) {
                if manager.connectedControllers.isEmpty {
                    Text("None detected")
                        .foregroundColor(.secondary)
                } else {
                    ForEach(Array(manager.connectedControllers.enumerated()), id: \.offset) { idx, name in
                        Text("\(idx + 1). \(name)")
                    }
                }
                Text(manager.statusMessage)
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }

            Section(header: Text("Background Keep-Alive")) {
                Toggle("Audio Keep-Alive", isOn: Binding(
                    get: { manager.keepAliveEnabled },
                    set: { manager.setKeepAlive($0) }
                ))
                Button("Enable Location Keep-Alive") {
                    locationKeeper.requestPermissionAndStart()
                }
            }
        }
        .navigationTitle("Controller LED")
    }
    .onChange(of: scenePhase) { newPhase in
        if newPhase == .active {
            manager.refreshControllers()
            manager.ensureBackgroundRunning()
        } else if newPhase == .background {
            manager.ensureBackgroundRunning()
        }
    }
}
}
