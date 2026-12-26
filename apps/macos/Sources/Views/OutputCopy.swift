import PlaybackKit
import Foundation

enum OutputCopy {
    private static var bundle: LocalizedStringResource.BundleDescription { .atURL(Bundle.main.bundleURL) }
    static var output: LocalizedStringResource { .init("Output", table: "AudioOutput", bundle: bundle) }
    static var destination: LocalizedStringResource { .init("Choose where your music plays.", table: "AudioOutput", bundle: bundle) }
    static var followMac: LocalizedStringResource { .init("Follow macOS", table: "AudioOutput", bundle: bundle) }
    static var followsDefault: LocalizedStringResource { .init("Use the Mac's current default output.", table: "AudioOutput", bundle: bundle) }
    static var chooseOutput: LocalizedStringResource { .init("Choose an output for RevAMPed", table: "AudioOutput", bundle: bundle) }
    static var outputDetails: LocalizedStringResource { .init("Output details…", table: "AudioOutput", bundle: bundle) }
    static var refresh: LocalizedStringResource { .init("Refresh", table: "AudioOutput", bundle: bundle) }
    static var checking: LocalizedStringResource { .init("Checking available outputs…", table: "AudioOutput", bundle: bundle) }
    static var configured: LocalizedStringResource { .init("App output configured", table: "AudioOutput", bundle: bundle) }
    static var observed: LocalizedStringResource { .init("App output observed", table: "AudioOutput", bundle: bundle) }
    static var noDevices: LocalizedStringResource { .init("No selectable audio outputs are available.", table: "AudioOutput", bundle: bundle) }
    static var inventoryMissing: LocalizedStringResource { .init("Available outputs couldn't be read. Refresh to try again.", table: "AudioOutput", bundle: bundle) }
    static var unnamedDevice: LocalizedStringResource { .init("Unnamed audio output", table: "AudioOutput", bundle: bundle) }
    static var outputUnknown: LocalizedStringResource { .init("Output unavailable", table: "AudioOutput", bundle: bundle) }
    static var appOnly: LocalizedStringResource { .init("This choice applies to RevAMPed. Your Mac's default output stays unchanged.", table: "AudioOutput", bundle: bundle) }
    static var signalPath: LocalizedStringResource { .init("Signal path", table: "AudioOutput", bundle: bundle) }
    static var connection: LocalizedStringResource { .init("Connection", table: "AudioOutput", bundle: bundle) }
    static var nominalRate: LocalizedStringResource { .init("Reported device PCM rate", table: "AudioOutput", bundle: bundle) }
    static var measuredRate: LocalizedStringResource { .init("Measured device clock", table: "AudioOutput", bundle: bundle) }
    static var notReported: LocalizedStringResource { .init("Not reported", table: "AudioOutput", bundle: bundle) }
    static var rateScope: LocalizedStringResource { .init("Device clock rates don't reveal a wireless codec or measure headphone quality.", table: "AudioOutput", bundle: bundle) }
}

extension OutputDeviceTransport {
    var outputName: LocalizedStringResource {
        let bundle = LocalizedStringResource.BundleDescription.atURL(Bundle.main.bundleURL)
        return switch self {
        case .builtIn: .init("Built-in output", table: "AudioOutput", bundle: bundle)
        case .usb: .init("USB", table: "AudioOutput", bundle: bundle)
        case .bluetooth: .init("Bluetooth", table: "AudioOutput", bundle: bundle)
        case .bluetoothLE: .init("Bluetooth LE", table: "AudioOutput", bundle: bundle)
        case .hdmi: .init("HDMI", table: "AudioOutput", bundle: bundle)
        case .displayPort: .init("DisplayPort", table: "AudioOutput", bundle: bundle)
        case .airPlay: .init("AirPlay", table: "AudioOutput", bundle: bundle)
        case .thunderbolt: .init("Thunderbolt", table: "AudioOutput", bundle: bundle)
        case .fireWire: .init("FireWire", table: "AudioOutput", bundle: bundle)
        case .pci: .init("PCI", table: "AudioOutput", bundle: bundle)
        case .aggregate: .init("Aggregate device", table: "AudioOutput", bundle: bundle)
        case .virtual: .init("Virtual output", table: "AudioOutput", bundle: bundle)
        case .network: .init("Network output", table: "AudioOutput", bundle: bundle)
        case .unknown: .init("Connection not reported", table: "AudioOutput", bundle: bundle)
        }
    }

    var outputSymbol: String {
        switch self {
        case .builtIn: "hifispeaker.fill"
        case .usb, .thunderbolt, .fireWire, .pci: "cable.connector"
        case .bluetooth, .bluetoothLE: "wave.3.right"
        case .hdmi, .displayPort: "display"
        case .airPlay: "airplay.audio"
        case .aggregate: "square.stack.3d.up"
        case .virtual: "slider.horizontal.3"
        case .network: "network"
        case .unknown: "hifispeaker"
        }
    }
}

extension OutputRouteIssue {
    var outputExplanation: LocalizedStringResource {
        let bundle = LocalizedStringResource.BundleDescription.atURL(Bundle.main.bundleURL)
        return switch self {
        case .inventoryUnavailable: .init("Available outputs couldn't be read. Refresh to try again.", table: "AudioOutput", bundle: bundle)
        case .deviceMissing: .init("Your chosen output is disconnected. Reconnect it or choose another output.", table: "AudioOutput", bundle: bundle)
        case .ambiguousDeviceUID, .ambiguousHardwareID: .init("macOS reported conflicting device identities. Refresh to try again.", table: "AudioOutput", bundle: bundle)
        case .deviceNotAlive: .init("This output isn't available right now.", table: "AudioOutput", bundle: bundle)
        case .livenessUnknown, .visibilityUnknown, .outputChannelsUnknown: .init("macOS hasn't reported enough information to select this output.", table: "AudioOutput", bundle: bundle)
        case .noOutputChannels: .init("This device has no audio output channels.", table: "AudioOutput", bundle: bundle)
        case .deviceHidden: .init("This output is hidden by macOS.", table: "AudioOutput", bundle: bundle)
        case .deviceUIDMissing: .init("This output has no stable device identity.", table: "AudioOutput", bundle: bundle)
        case .systemDefaultUnavailable: .init("The Mac's default output isn't available right now.", table: "AudioOutput", bundle: bundle)
        case .commandRejected: .init("The output couldn't be changed. Refresh or choose another output.", table: "AudioOutput", bundle: bundle)
        case .configurationReadbackMismatch, .actualDeviceMismatch: .init("The output didn't match your choice. Playback is paused; try again.", table: "AudioOutput", bundle: bundle)
        }
    }
}
