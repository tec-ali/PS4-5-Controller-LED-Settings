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

// Plays inaudible audio so iOS keeps the app alive in the background.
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
                        // Extremely quiet noise (about -80 dB), inaudible but not pure silence
                        data[i] = Float.random(in: -0.0001...0.0001)
                    }
                }
                player.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            }

            if !engine.isRunning { try engine.start() }
            player.play()
        } catch {
            print("Background audio error: \(error)")
        }
    }

    func stop() {
        isRunning = false
        player.stop()
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

// Keeps the app alive in the background via location updates.
// Coordinates are never stored or sent anywhere.
final class LocationKeeper: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private(set) var isRunning = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = 3000
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .other
    }

    func start() {
        isRunning = true
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse, .authorizedAlways:
            begin()
        default:
            print("Location permission denied")
        }
    }

    private func begin() {
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
    }

    func stop() {
        isRunning = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard isRunning else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            begin()
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // Intentionally ignored. The updates only keep the app alive.
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        print("Location error: \(error)")
    }
}

class ControllerManager: ObservableObject {
    @Published var connectedController: GCController?
    @Published var controllerName: String = "No controller connected"
    @Published var batteryLevel: Float = 0.0

    @Published var selectedColor: Color = .blue {
        didSet {
            updateLightColor(selectedColor)
        }
    }

    @Published var isRainbowActive: Bool = false {
        didSet {
            if isRainbowActive {
                startRainbowEffect()
            } else {
                stopRainbowEffect()
                updateLightColor(selectedColor)
            }
        }
    }

    // Speed from 1 (slow) to 10 (fast)
    @Published var rainbowSpeed: Double = 5.0

    @Published var runInBackground: Bool = false {
        didSet {
            if runInBackground {
                backgroundKeeper.start()
            } else {
                backgroundKeeper.stop()
            }
        }
    }

    @Published var runWithLocation: Bool = false {
        didSet {
            if runWithLocation {
                locationKeeper.start()
            } else {
                locationKeeper.stop()
            }
        }
    }

    private let backgroundKeeper = BackgroundKeeper()
    private let locationKeeper = LocationKeeper()
    private var rainbowTimer: Timer?
    private var hue: Double = 0.0

    init() {
        setupNotifications()
        checkForConnectedControllers()
        GCController.shouldMonitorBackgroundEvents = true

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.backgroundKeeper.restartIfNeeded()
            if !self.isRainbowActive { self.updateLightColor(self.selectedColor) }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            guard let self = self else { return }
            self.backgroundKeeper.restartIfNeeded()
            if !self.isRainbowActive { self.updateLightColor(self.selectedColor) }
        }
    }

    private func setupNotifications() {
        NotificationCenter.default.addObserver(
            forName: .GCControllerDidConnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.checkForConnectedControllers()
        }

        NotificationCenter.default.addObserver(
            forName: .GCControllerDidDisconnect,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.checkForConnectedControllers()
        }
    }

    func checkForConnectedControllers() {
        if let controller = GCController.controllers().first {
            self.connectedController = controller
            self.controllerName = controller.vendorName ?? "PlayStation Controller"
            self.batteryLevel = controller.battery?.batteryLevel ?? 0.0
            updateLightColor(selectedColor)
        } else {
            self.connectedController = nil
            self.controllerName = "No controller connected"
            self.batteryLevel = 0.0
            isRainbowActive = false
        }
    }

    func updateLightColor(_ color: Color) {
        guard let light = connectedController?.light else { return }

        let uiColor = UIColor(color)
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0

        uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)

        light.color = GCColor(
            red: Float(red),
            green: Float(green),
            blue: Float(blue)
        )
    }

    private func startRainbowEffect() {
        rainbowTimer?.invalidate()
        rainbowTimer = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            // Read the speed on every tick so the slider works live
            self.hue += self.rainbowSpeed * 0.001
            if self.hue > 1.0 { self.hue -= 1.0 }
            let rainbowColor = Color(hue: self.hue, saturation: 1.0, brightness: 1.0)
            self.updateLightColor(rainbowColor)
        }
    }

    private func stopRainbowEffect() {
        rainbowTimer?.invalidate()
        rainbowTimer = nil
    }
}

struct ContentView: View {
    @StateObject private var manager = ControllerManager()

    let presetColors: [Color] = [.red, .green, .blue, .purple, .orange, .cyan, .pink, .white]

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 25) {
                    VStack(spacing: 10) {
                        Image(systemName: manager.connectedController != nil ? "gamecontroller.fill" : "gamecontroller")
                            .font(.system(size: 50))
                            .foregroundColor(manager.connectedController != nil ? manager.selectedColor : .gray)

                        Text(manager.controllerName)
                            .font(.headline)

                        if manager.connectedController != nil {
                            Text("Battery: \(Int(manager.batteryLevel * 100))%")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        } else {
                            Text("Connect your PS4/PS5 controller in the iOS Bluetooth settings.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(16)

                    VStack(alignment: .leading, spacing: 15) {
                        Text("Choose color")
                            .font(.headline)

                        ColorPicker("Custom LED color", selection: $manager.selectedColor, supportsOpacity: false)
                            .disabled(manager.connectedController == nil || manager.isRainbowActive)

                        LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 4), spacing: 12) {
                            ForEach(presetColors, id: \.self) { color in
                                Circle()
                                    .fill(color)
                                    .frame(height: 45)
                                    .overlay(
                                        Circle().stroke(Color.primary, lineWidth: manager.selectedColor == color ? 3 : 0)
                                    )
                                    .onTapGesture {
                                        manager.isRainbowActive = false
                                        manager.selectedColor = color
                                    }
                            }
                        }
                        .disabled(manager.connectedController == nil)
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(16)

                    VStack(alignment: .leading, spacing: 15) {
                        Toggle("Rainbow mode (RGB)", isOn: $manager.isRainbowActive)
                            .disabled(manager.connectedController == nil)

                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("Rainbow speed")
                                Spacer()
                                Text("\(Int(manager.rainbowSpeed))")
                                    .foregroundColor(.secondary)
                            }
                            HStack {
                                Image(systemName: "tortoise.fill")
                                Slider(value: $manager.rainbowSpeed, in: 1...10, step: 1)
                                Image(systemName: "hare.fill")
                            }
                            .foregroundColor(.secondary)
                        }
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(16)

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Run in background", isOn: $manager.runInBackground)
                        Text("Keeps the app alive when you leave it, so the LED effects keep running. Uses a silent audio session and increases battery usage.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(16)

                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Keep alive with location", isOn: $manager.runWithLocation)
                        Text("Uses low-accuracy location updates to keep the app running in the background. Your location data never leaves your device. It is not stored or sent anywhere.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding()
                    .background(Color(.secondarySystemBackground))
                    .cornerRadius(16)
                }
                .padding()
            }
            .navigationTitle("Controller LED")
        }
        .navigationViewStyle(.stack)
    }
}
