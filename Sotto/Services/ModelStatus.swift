import AVFoundation
import ApplicationServices
import Foundation

enum ModelState: Equatable {
    case notDownloaded
    case downloading(Double)
    case loading
    case ready
    case failed(String)

    var isBusy: Bool {
        switch self {
        case .downloading, .loading: return true
        default: return false
        }
    }
}

/// Load state of the models, shown on the Home, Dictionary and Settings screens.
@MainActor
final class ModelStatus: ObservableObject {
    @Published var speech: ModelState = .notDownloaded
    @Published var polish: ModelState = .notDownloaded
    /// The keyword listening model used for dictionary words.
    @Published var boost: ModelState = .notDownloaded
    /// How many dictionary words the speech model is listening for right now.
    @Published var boostedTerms = 0
}

/// Live view of the two macOS permissions Sotto uses.
@MainActor
final class Permissions: ObservableObject {
    @Published private(set) var microphone: AVAuthorizationStatus = .notDetermined
    @Published private(set) var accessibility = false
    private var timer: Timer?

    init() {
        refresh()
    }

    func startWatching() {
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        if Practice.isOn {
            // Shown as given so the screens look as usual. Nothing uses them.
            microphone = .authorized
            accessibility = true
            return
        }
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        if mic != microphone { microphone = mic }
        let trusted = AXIsProcessTrusted()
        if trusted != accessibility { accessibility = trusted }
    }

    func requestMicrophone() async -> Bool {
        guard !Practice.isOn else { return false }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        refresh()
        return granted
    }
}
