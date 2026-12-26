import SwiftUI
import DesignSystem
import RevAMPedDomain

struct ConnectView: View {
    let model: AppModel
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                WelcomeComposition()
                VStack(alignment: .leading, spacing: 12) {
                    Text("Your collection,\nin full colour.")
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Stream from Plex. Keep your favourites with you.")
                        .font(.title3)
                        .foregroundStyle(Prism.secondaryText)
                }
                if let code = model.pinCode {
                    VStack(alignment: .leading, spacing: 16) {
                        Label("Finish connecting in your browser", systemImage: "safari")
                            .font(.headline)
                        Text(code).font(.title.monospaced().bold()).textSelection(.enabled)
                        if let url = model.authURL {
                            Button("Open Plex sign-in", systemImage: "arrow.up.forward") { openURL(url) }
                                .buttonStyle(.glassProminent)
                                .controlSize(.large)
                        }
                        Button("Cancel sign-in", role: .cancel) { model.cancelSignIn() }
                    }
                } else {
                    Button {
                        Task { await model.signIn() }
                    } label: {
                        Label(model.isLoading ? "Connecting…" : "Connect with Plex", systemImage: "arrow.up.forward")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.extraLarge)
                    .disabled(model.isLoading)
                    .accessibilityIdentifier("plex.connect")
                }
                if let error = model.error { StatusMessage(title: error) }
                Text("Sign in securely with Plex. Your music stays on your server.")
                    .font(.footnote)
                    .foregroundStyle(Prism.secondaryText)
            }
            .frame(maxWidth: 560)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct WelcomeComposition: View {
    var body: some View {
        ZStack {
            PrismRibbon().frame(height: 190).rotationEffect(.degrees(-13))
            VStack(alignment: .leading, spacing: 10) {
                Text("R")
                    .font(.system(size: 82, weight: .black, design: .rounded))
                Text("RevAMPed")
                    .font(.system(.headline, design: .rounded, weight: .bold))
            }
            .foregroundStyle(.white)
            .padding(24)
            .frame(width: 168, height: 178, alignment: .leading)
            .background {
                LinearGradient(colors: [Prism.ink, Color(red: 0.16, green: 0.13, blue: 0.38)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .clipShape(.rect(cornerRadius: 18))
            .rotationEffect(.degrees(-6))
            .shadow(color: Prism.ink.opacity(0.2), radius: 20, x: 0, y: 18)
        }
        .frame(height: 220)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("RevAMPed")
    }
}

struct SourceSelectionView: View {
    let model: AppModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Image(systemName: "externaldrive.connected.to.line.below")
                    .font(.largeTitle).foregroundStyle(Prism.azure)
                Text(model.selectedServer == nil ? "Find your music" : "Choose a music library")
                    .font(.largeTitle.bold())
                Text("Choose the server and music library you want to browse.")
                    .foregroundStyle(Prism.secondaryText)
                if model.isLoading { ProgressView("Looking for your music…") }
                if let error = model.error { StatusMessage(title: error) }
                if model.servers.isEmpty && !model.isLoading && model.error == nil {
                    Text(model.status ?? "No servers are loaded. Refresh to look for your Plex music server.")
                        .foregroundStyle(Prism.secondaryText)
                }
                SourceChoices(model: model)
                Button("Refresh servers", systemImage: "arrow.clockwise") {
                    Task { await model.refresh() }
                }
                .buttonStyle(.glass)
                .disabled(model.isLoading)
            }
            .padding(24)
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct SourceChoices: View {
    let model: AppModel

    var body: some View {
        GlassEffectContainer(spacing: 8) {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(model.servers) { server in
                Button {
                    Task { await model.chooseServer(server) }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "server.rack")
                        Text(server.name).frame(maxWidth: .infinity, alignment: .leading)
                        if model.selectedServer?.id == server.id { Image(systemName: "checkmark.circle.fill") }
                    }
                    .padding(12)
                }
                .buttonStyle(.glass)
                .disabled(model.isLoading)
            }
            if model.selectedServer != nil {
                Text("Music libraries").font(.headline).padding(.top, 12)
                ForEach(model.libraries) { library in
                    Button {
                        Task { await model.chooseLibrary(library) }
                    } label: {
                        Label(library.title, systemImage: "music.note.house")
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.glass)
                    .disabled(model.isLoading)
                }
                if model.libraries.isEmpty && !model.isLoading && model.error == nil {
                    Text("No music libraries are available on this server.").foregroundStyle(Prism.secondaryText)
                }
            }
        }
        }
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel
    let switchProfile: () -> Void
    @Environment(AppIconController.self) private var appIconController
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsSignOut = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Appearance", selection: $model.appearance) {
                        Text("System").tag("system")
                        Text("Light").tag("light")
                        Text("Dark").tag("dark")
                    }
                    .pickerStyle(.segmented)
                }
                Section("App icon") {
                    AppIconSettingsView(controller: appIconController)
                }
                Section {
                    Toggle("Find Lyrics Automatically", isOn: $model.findLyricsAutomatically)
                        .accessibilityIdentifier("settings.lyrics.automatic")
                } header: {
                    Text("Lyrics")
                } footer: {
                    Text("When Lyrics is visible, RevAMPed can send the recording’s title, artist, album and duration to LRCLIB. Lyrics added from your files come first. Online lyrics stay only for this session; a metadata match may not identify the exact edition.")
                }
                Section("Your music") {
                    if model.isDesignStudy {
                        LabeledContent("Collection", value: "Synthetic design study")
                        Text("Original abstract artwork and generated audio for interface testing. No Plex account is connected.")
                            .font(.footnote).foregroundStyle(Prism.secondaryText)
                    } else if model.accountID != nil {
                        if let name = model.selectedProfileName {
                            LabeledContent("Plex profile", value: name)
                        }
                        NavigationLink("Server and library") { SourceSelectionView(model: model).navigationTitle("Your music") }
                        LabeledContent("Server", value: model.selectedServer?.name ?? "Not selected")
                        LabeledContent("Library", value: model.selectedLibrary?.title ?? "Not selected")
                    } else {
                        Text("Connect with Plex from Listen to browse your collection.")
                    }
                    if model.authorizationAccountID != nil && !model.isDesignStudy {
                        Button("Switch Plex profile", systemImage: "person.2") { switchProfile() }
                            .accessibilityIdentifier("plex.switchProfile")
                    }
                }
                Section("On this device") {
                    LabeledContent("Downloaded tracks", value: model.offlineTracks.count.formatted())
                    LabeledContent("Music storage", value: model.downloadedBytes.formatted(.byteCount(style: .file)))
                    Text("Remove local copies from Downloads. Your original music stays on Plex.")
                        .font(.footnote).foregroundStyle(Prism.secondaryText)
                }
                if model.accountID != nil && !model.isDesignStudy {
                    Section {
                        Button("Sign out of Plex", role: .destructive) { confirmsSignOut = true }
                    }
                }
            }
            .navigationTitle("Settings")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Sign out of Plex?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                Button("Sign out", role: .destructive) { model.signOut(); dismiss() }
            } message: {
                Text("Playback will stop. You can reconnect to your account later.")
            }
        }
    }
}
