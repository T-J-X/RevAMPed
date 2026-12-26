import PlaybackKit
import SwiftUI

/// A native chooser over actual HAL output facts. All actions return to the one existing authority.
/// Republish `snapshot` from the owning observable facade; this view does not poll or start audio.
public struct OutputDevicePanel: View {
    private let snapshot: OutputPanelSnapshot
    private let select: @MainActor (OutputDevicePreference, OutputRoutingContext) -> Void
    private let refresh: @MainActor (OutputRoutingContext) -> Void

    public init(snapshot: OutputPanelSnapshot,
                select: @escaping @MainActor (OutputDevicePreference, OutputRoutingContext) -> Void,
                refresh: @escaping @MainActor (OutputRoutingContext) -> Void) {
        self.snapshot = snapshot
        self.select = select
        self.refresh = refresh
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                OutputPanelHeader(isResolving: snapshot.isResolving) { refresh(snapshot.context) }
                OutputStatusLine(status: snapshot.status)
                VStack(alignment: .leading, spacing: 8) {
                    FollowSystemOutputRow(name: snapshot.defaultDevice?.displayName,
                                          isRequested: snapshot.followsSystemDefault) {
                        select(.systemDefault, snapshot.context)
                    }
                    Divider().padding(.vertical, 4)
                    if snapshot.rows.isEmpty {
                        Text(snapshot.isComplete ? OutputCopy.noDevices : OutputCopy.inventoryMissing)
                            .foregroundStyle(.secondary)
                            .padding(.vertical, 12)
                    }
                    LazyVStack(spacing: 4) {
                        ForEach(snapshot.rows) { device in
                            OutputDeviceRow(device: device) {
                                guard device.isSelectable, let preference = device.preference else { return }
                                select(preference, snapshot.context)
                            }
                        }
                    }
                }
                if let device = snapshot.configuredDevice {
                    OutputSignalFacts(device: device)
                }
                Text(OutputCopy.appOnly).font(.caption).foregroundStyle(.secondary)
            }
            .padding(24)
        }
    }
}

/// Compact native Menu for the existing mini player/toolbar. macOS supplies keyboard navigation.
public struct OutputDeviceMenu: View {
    private let snapshot: OutputPanelSnapshot
    private let select: @MainActor (OutputDevicePreference, OutputRoutingContext) -> Void
    private let showDetails: @MainActor () -> Void

    public init(snapshot: OutputPanelSnapshot,
                select: @escaping @MainActor (OutputDevicePreference, OutputRoutingContext) -> Void,
                showDetails: @escaping @MainActor () -> Void) {
        self.snapshot = snapshot
        self.select = select
        self.showDetails = showDetails
    }

    public var body: some View {
        Menu {
            Button { select(.systemDefault, snapshot.context) } label: {
                Label(OutputCopy.followMac, systemImage: snapshot.followsSystemDefault ? "checkmark" : "desktopcomputer")
            }
            Divider()
            ForEach(snapshot.rows) { device in
                Button {
                    guard device.isSelectable, let preference = device.preference else { return }
                    select(preference, snapshot.context)
                } label: {
                    Label {
                        OutputDeviceName(name: device.displayName)
                    } icon: {
                        Image(systemName: device.isRequested ? "checkmark" : device.transport.outputSymbol)
                    }
                }
                .disabled(!device.isSelectable)
            }
            Divider()
            Button(action: showDetails) { Text(OutputCopy.outputDetails) }
        } label: {
            Label(OutputCopy.output, systemImage: "hifispeaker")
                .labelStyle(.iconOnly)
                .frame(width: 28, height: 28)
        }
        .help(Text(OutputCopy.chooseOutput))
        .accessibilityValue(snapshot.requestedDevice.map {
            $0.displayName.isEmpty ? Text(OutputCopy.unnamedDevice) : Text($0.displayName)
        } ?? Text(OutputCopy.outputUnknown))
    }
}

private struct OutputPanelHeader: View {
    let isResolving: Bool
    let refresh: @MainActor () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                OutputPanelHeading()
                Spacer(minLength: 8)
                OutputRefreshControls(isResolving: isResolving, refresh: refresh)
            }
            VStack(alignment: .leading, spacing: 12) {
                OutputPanelHeading()
                OutputRefreshControls(isResolving: isResolving, refresh: refresh)
            }
        }
    }
}

private struct OutputPanelHeading: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(OutputCopy.output).font(.largeTitle).fontWeight(.bold)
            Text(OutputCopy.destination).font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

private struct OutputRefreshControls: View {
    let isResolving: Bool
    let refresh: @MainActor () -> Void
    var body: some View {
        HStack(spacing: 10) {
            if isResolving {
                ProgressView().controlSize(.small).accessibilityLabel(Text(OutputCopy.checking))
            }
            Button(action: refresh) {
                Label(OutputCopy.refresh, systemImage: "arrow.clockwise")
            }
            .buttonStyle(.glass)
        }
    }
}

private struct OutputStatusLine: View {
    let status: OutputRoutingStatus

    var body: some View {
        switch status {
        case .idle:
            Label(OutputCopy.chooseOutput, systemImage: "hifispeaker").foregroundStyle(.secondary)
        case .resolving:
            Label(OutputCopy.checking, systemImage: "arrow.triangle.2.circlepath").foregroundStyle(.secondary)
        case .configurationAccepted:
            Label(OutputCopy.configured, systemImage: "checkmark.circle")
        case .deviceConfirmed:
            Label(OutputCopy.observed, systemImage: "checkmark.circle.fill")
        case .unavailable(let issue), .failed(let issue):
            Label(issue.outputExplanation, systemImage: "exclamationmark.triangle").foregroundStyle(.primary)
        }
    }
}

private struct FollowSystemOutputRow: View {
    let name: String?
    let isRequested: Bool
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "desktopcomputer").font(.title2).frame(width: 32)
                VStack(alignment: .leading, spacing: 3) {
                    Text(OutputCopy.followMac).font(.headline)
                    if let name, !name.isEmpty { Text(name).font(.subheadline).foregroundStyle(.secondary) }
                    else { Text(OutputCopy.followsDefault).font(.subheadline).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 8)
                OutputChoiceMark(isRequested: isRequested)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(isRequested ? Color.accentColor.opacity(0.1) : .clear, in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isRequested ? .isSelected : [])
        .accessibilityHint(Text(OutputCopy.followsDefault))
    }
}

private struct OutputDeviceRow: View {
    let device: OutputPanelDevice
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: device.transport.outputSymbol).font(.title2).frame(width: 32)
                VStack(alignment: .leading, spacing: 3) {
                    if device.displayName.isEmpty { Text(OutputCopy.unnamedDevice).font(.headline) }
                    else { Text(device.displayName).font(.headline) }
                    Text(device.transport.outputName).font(.subheadline).foregroundStyle(.secondary)
                    if let issue = device.issue {
                        Text(issue.outputExplanation).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                OutputChoiceMark(isRequested: device.isRequested)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .background(device.isRequested ? Color.accentColor.opacity(0.1) : .clear, in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .disabled(!device.isSelectable)
        .accessibilityAddTraits(device.isRequested ? .isSelected : [])
    }
}

private struct OutputChoiceMark: View {
    let isRequested: Bool
    var body: some View {
        Image(systemName: isRequested ? "checkmark.circle.fill" : "circle")
            .font(.title3)
            .foregroundStyle(isRequested ? Color.accentColor : Color.secondary)
            .accessibilityHidden(true)
    }
}

private struct OutputSignalFacts: View {
    let device: OutputPanelDevice

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                OutputDeviceName(name: device.displayName)
                    .font(.headline)
                LabeledContent { Text(device.transport.outputName) } label: { Text(OutputCopy.connection) }
                OutputRateFact(title: OutputCopy.nominalRate, rate: device.nominalPCMRate)
                OutputRateFact(title: OutputCopy.measuredRate, rate: device.measuredDevicePCMRate)
                Text(OutputCopy.rateScope).font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 12)
        } label: {
            Label(OutputCopy.signalPath, systemImage: "point.3.connected.trianglepath.dotted")
                .font(.headline)
        }
    }
}

private struct OutputDeviceName: View {
    let name: String
    var body: some View {
        if name.isEmpty { Text(OutputCopy.unnamedDevice) }
        else { Text(name) }
    }
}

private struct OutputRateFact: View {
    let title: LocalizedStringResource
    let rate: Double?

    var body: some View {
        LabeledContent {
            if let rate {
                Text("\(rate / 1_000, format: .number.precision(.significantDigits(1...6))) kHz", tableName: "AudioOutput", bundle: .main)
                    .monospacedDigit()
            } else { Text(OutputCopy.notReported).foregroundStyle(.secondary) }
        } label: { Text(title) }
    }
}
