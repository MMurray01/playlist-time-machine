import SwiftUI

struct SaveToAppleMusicSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var playback: PlaybackController
    @State private var snapshot = ""
    @State private var committed = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    HStack(spacing: 8) {
                        Image(systemName: "applelogo")
                        Text("Apple Music")
                    }
                    .font(.title3.weight(.semibold))
                    .foregroundColor(Theme.ink)
                    Text("Save to Apple Music")
                        .font(.title.weight(.bold))
                        .foregroundColor(Theme.ink)
                    Text("This adds the playlist to your Apple Music library.")
                        .font(.subheadline)
                        .foregroundColor(Theme.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Name your Playlist")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(Theme.ink)
                    TextField(
                        "",
                        text: $model.titleDraft,
                        prompt: Text(placeholder).foregroundColor(Theme.placeholder)
                    )
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.done)
                    .disabled(SubscriptionOfferFlow.blocksTitleEdit(
                        saving: model.appleMusicSavePhase == .saving,
                        offer: model.appleMusicOfferPhase
                    ))
                    .onSubmit { model.commitTitle() }
                    .onChange(of: model.titleDraft) { value in
                        if value.count > 80 {
                            model.titleDraft = String(value.prefix(80))
                        }
                    }

                    saveStatus

                    if model.showMusicSettings {
                        Button("Open Settings") { model.openAppSettings() }
                            .buttonStyle(SecondaryButtonStyle())
                    }

                    if SubscriptionOfferFlow.acceptsOfferTap(
                        failed: model.appleMusicSavePhase == .failed,
                        offerReady: model.appleMusicOfferReady,
                        offer: model.appleMusicOfferPhase
                    ) {
                        Button("See Apple Music subscription") {
                            model.presentAppleMusicOffer()
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    }
                    if SubscriptionOfferFlow.acceptsRetry(
                        failed: model.appleMusicSavePhase == .failed,
                        offer: model.appleMusicOfferPhase
                    ) {
                        if model.appleMusicOfferReady {
                            Button("Retry") { startSave() }
                                .buttonStyle(SecondaryButtonStyle())
                        } else {
                            Button("Retry") { startSave() }
                                .buttonStyle(PrimaryButtonStyle())
                        }
                    }
                    if SubscriptionOfferFlow.showsIdleSaveButton(
                        editing: model.appleMusicSavePhase == .editing,
                        offer: model.appleMusicOfferPhase
                    ) {
                        Button("Save to Apple Music") { startSave() }
                            .buttonStyle(PrimaryButtonStyle(enabled: canSave))
                            .disabled(!canSave)
                    }
                }
                .padding(24)
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.paper.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        close()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .foregroundColor(Theme.ink)
                    }
                    .accessibilityLabel("Close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            snapshot = model.titleDraft
            if model.appleMusicSaveIncomplete {
                model.appleMusicSavePhase = .saved
            } else if model.appleMusicSavePhase != .saving && model.appleMusicSavePhase != .failed {
                model.appleMusicSavePhase = .editing
            }
        }
        .onDisappear {
            if !committed {
                model.titleDraft = snapshot
            }
        }
    }

    @ViewBuilder
    private var saveStatus: some View {
        if model.appleMusicOfferPhase == .loading {
            statusLine(LibrarySavePolicy.needsSubscriptionMessage, color: Theme.ink)
            progressRow(SubscriptionOfferFlow.message(phase: .loading))
        } else if SubscriptionOfferFlow.showsProgress(
            saving: model.appleMusicSavePhase == .saving,
            offer: model.appleMusicOfferPhase
        ) {
            progressRow(model.appleMusicSaveDetail)
        } else {
            switch model.appleMusicSavePhase {
            case .saving:
                EmptyView()
            case .saved:
                statusLine(
                    model.appleMusicSaveIncomplete ? model.appleMusicSaveDetail : "Saved to Apple Music",
                    color: Theme.ink
                )
            case .failed:
                statusLine(
                    model.playlistError ?? "Apple Music could not save the playlist.",
                    color: model.appleMusicOfferReady ? Theme.ink : Theme.dangerInk
                )
            case .editing:
                EmptyView()
            }
        }
    }

    private func statusLine(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.body.weight(.semibold))
            .foregroundColor(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func progressRow(_ text: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            ProgressView()
                .accessibilityHidden(true)
            Text(text)
                .font(.body.weight(.semibold))
                .foregroundColor(Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var placeholder: String {
        YearWindow.defaultTitle(model.document?.playlist.graduationYear ?? 0)
    }

    private var canSave: Bool {
        !model.isWorking && !(model.document?.playlist.hits.isEmpty ?? true)
    }

    private func startSave() {
        committed = true
        model.commitTitle()
        model.beginAppleMusicSave(playback: playback)
    }

    private func close() {
        model.abortSubscriptionOffer()
        model.showAppleMusicSave = false
    }
}
