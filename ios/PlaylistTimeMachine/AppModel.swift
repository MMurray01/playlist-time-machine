import Foundation
import UIKit

enum AppleMusicSavePhase: Equatable {
    case editing
    case saving
    case saved
    case failed
}

@MainActor
final class AppModel: ObservableObject {
    @Published var yearText = ""
    @Published var limits = YearWindow.limits()
    @Published var chartConnected = true
    @Published var homeError: String?
    @Published var isBuilding = false

    @Published var document: PlaylistDocument?
    @Published var titleDraft = ""
    @Published var browse: BrowseMode = .flow
    @Published var status = ""
    @Published var playlistError: String?
    @Published var showMusicSettings = false
    @Published var isWorking = false
    @Published var appleMusicSavePhase: AppleMusicSavePhase = .editing
    @Published var appleMusicSaveDetail = ""
    @Published var appleMusicSaveIncomplete = false
    @Published var appleMusicOfferReady = false
    @Published var appleMusicOfferPhase: SubscriptionOfferPhase = .inactive
    @Published var artworkImage: UIImage?
    @Published var showCollage = false
    @Published var showAppleMusicSave = false
    @Published var shareLink: ShareLink?
    @Published var libraryDescription = ""
    @Published var savedNote = ""
    @Published var savedURL: URL?
    @Published var toastMessage: String?
    @Published var toastIsError = false
    @Published var shareDraft: ShareDraft?
    @Published var selectedHit: ApiHit?

    private var generation = 0
    private var shareTitle = ""
    private var artworkTask: Task<Void, Never>?
    private var playlistHits: [ApiHit] = []
    private var appleMusicSaveTask: Task<Void, Never>?
    private var appleMusicSaveTicket = AppleMusicSaveTrack.noTask
    private var savePlayback: PlaybackController?
    private var toastTask: Task<Void, Never>?
    private var savedPromptTask: Task<Void, Never>?

    var typedYear: Int? { YearWindow.typedYear(yearText) }

    var validYear: Int? {
        guard let year = typedYear, YearWindow.isValid(year, limits: limits) else { return nil }
        return year
    }

    var windowHint: String {
        if let year = validYear {
            let window = YearWindow.window(year)
            return "Class of \(YearWindow.digits(year)) includes every No. 1 from \(YearWindow.digits(window.start)) through \(YearWindow.digits(window.end))."
        }
        if let year = typedYear {
            return YearWindow.message(year, limits: limits)
        }
        return "Enter the year you graduated high school, from \(YearWindow.digits(limits.min)) through \(YearWindow.digits(limits.max))."
    }

    var sliderYear: Int { validYear ?? limits.min }

    var showingPlaylist: Bool { document != nil }

    init() {
        if let stored = UserDefaults.standard.string(forKey: "ptm-graduation-year"),
           YearWindow.typedYear(stored) != nil {
            yearText = stored
        }
        if UserDefaults.standard.string(forKey: "ptm-results-view") == BrowseMode.list.rawValue {
            browse = .list
        }
    }

    func loadLimits() async {
        do {
            let result = try await PlaylistAPI.limits()
            limits = result.limits
            chartConnected = result.chartConnected
            if let error = result.error, !result.chartConnected {
                homeError = error
            }
        } catch {
            homeError = error.localizedDescription
        }
    }

    func step(_ delta: Int) {
        let base = validYear ?? min(limits.max, max(limits.min, 1984))
        let next = min(limits.max, max(limits.min, base + delta))
        yearText = String(next)
    }

    func build() async {
        guard let year = validYear else {
            if let typed = typedYear {
                homeError = YearWindow.message(typed, limits: limits)
            } else {
                homeError = "Enter the year you graduated high school, from \(limits.min) through \(limits.max)."
            }
            return
        }
        homeError = nil
        await loadYear(year)
    }

    func open(url: URL) {
        guard let id = DeepLink.shareID(from: url) else { return }
        Task { await loadShare(id: id) }
    }

    func chooseBrowse(_ mode: BrowseMode) {
        clearTransientNotices()
        browse = mode
        UserDefaults.standard.set(mode.rawValue, forKey: "ptm-results-view")
    }

    func commitTitle() {
        titleDraft = String(titleDraft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        renderArtwork()
    }

    func refreshArtwork() {
        renderArtwork()
    }

    /// Empty names keep the field blank and fall back to "Class of YEAR".
    func playlistName() -> String {
        YearWindow.cleanTitle(titleDraft, graduationYear: document?.playlist.graduationYear ?? 0)
    }

    func renderPrintArtwork() async -> UIImage? {
        guard let document, let artwork = document.artwork else { return nil }
        let startYear = document.playlist.startYear
        let endYear = document.playlist.endYear
        _ = await ensureShare(surfaceError: false)
        return await PlaylistImages.renderPrintArtwork(artwork, startYear: startYear, endYear: endYear)
    }

    func openAppSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func share() async {
        guard let document else { return }
        isWorking = true
        playlistError = nil
        status = "Preparing the playlist to share."
        defer { isWorking = false }
        guard let link = await ensureShare(surfaceError: true) else { return }
        let image = await PlaylistImages.renderStory(
            title: playlistName(),
            link: link.url,
            hits: playlistHits.isEmpty ? document.playlist.hits : playlistHits
        )
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("class-of-\(document.playlist.graduationYear)-story.png")
        if let data = image.pngData() {
            try? data.write(to: file, options: .atomic)
            shareDraft = ShareDraft(items: [link.message, file])
        } else {
            shareDraft = ShareDraft(items: [link.message])
        }
        status = ""
    }

    func beginAppleMusicSave(playback: PlaybackController) {
        guard let document else { return }
        if appleMusicSaveIncomplete {
            appleMusicSavePhase = .saved
            if savedNote.isEmpty { savedNote = appleMusicSaveDetail }
            return
        }
        let started = AppleMusicSaveTrack.begin(taskTicket: appleMusicSaveTicket, generation: generation)
        if started == appleMusicSaveTicket {
            return
        }
        appleMusicSaveTicket = started
        isWorking = true
        appleMusicSavePhase = .saving
        appleMusicSaveDetail = LibrarySavePolicy.checkingLabel
        appleMusicOfferReady = false
        // Drop any offer before the dismiss callback can run, or it would
        // write the subscription explanation over this new attempt.
        appleMusicOfferPhase = .inactive
        playback.showOffer = false
        playlistError = nil
        showMusicSettings = false
        dismissSavedPrompt()
        status = ""
        savePlayback = playback
        UIAccessibility.post(notification: .announcement, argument: LibrarySavePolicy.checkingLabel)
        let hits = playlistHits.isEmpty ? document.playlist.hits : playlistHits
        let name = playlistName()
        // The share URL is optional. The description already on hand is enough.
        // Waiting here on POST /api/share held up the capability check and the write.
        let description = libraryDescription.isEmpty ? document.library.description : libraryDescription
        let songID = hits.compactMap(\.catalog?.catalogId).first
        let ticket = started
        // Detached from the sheet. Dismissing the view cancels tasks created in
        // that view, and this write has to keep running after the X is tapped.
        // Leaving the playlist drops this reference and ignores the result.
        // The task itself is not cancelled.
        // Yield first. MusicAuthorization and MusicSubscription.current can take
        // the main thread before SwiftUI draws, so the Save button would sit
        // unchanged until the subscription offer finally appeared.
        Task { @MainActor in
            await Task.yield()
            guard AppleMusicSaveTrack.isCurrent(taskTicket: self.appleMusicSaveTicket, ticket: ticket, generation: self.generation) else { return }
            self.appleMusicSaveTask = Task.detached { [weak self] in
                guard let self else { return }
                let access = await LibrarySaver.access(songID: songID)
                switch access {
                case .allowed:
                    await self.markAppleMusicSaving(ticket: ticket)
                    let outcome = await LibrarySaver.save(hits: hits, name: name, description: description)
                    await self.recordAppleMusicSave(outcome, ticket: ticket)
                case .needsOffer(let id):
                    await self.recordAppleMusicSave(.needsOffer(songID: id), ticket: ticket)
                case .notAuthorized:
                    await self.recordAppleMusicSave(.notAuthorized, ticket: ticket)
                case .failed(let message):
                    await self.recordAppleMusicSave(.failed(message), ticket: ticket)
                }
            }
        }
    }

    /// Shows the Apple Music offer only after the sheet is already in a loading state.
    func presentAppleMusicOffer() {
        guard SubscriptionOfferFlow.acceptsOfferTap(
            failed: appleMusicSavePhase == .failed,
            offerReady: appleMusicOfferReady,
            offer: appleMusicOfferPhase
        ) else { return }
        let next = SubscriptionOfferFlow.reduce(phase: appleMusicOfferPhase, event: .request)
        guard next == .loading else { return }
        appleMusicOfferPhase = .loading
        isWorking = true
        let label = SubscriptionOfferFlow.message(phase: .loading)
        appleMusicSaveDetail = label
        playlistError = LibrarySavePolicy.needsSubscriptionMessage
        var songID: String?
        if let playback = savePlayback {
            songID = playback.offerSongID
        }
        savePlayback?.prepareSubscriptionOffer(songID: songID, message: .addMusic)
        savePlayback?.showOffer = true
        UIAccessibility.post(notification: .announcement, argument: label)
    }

    func noteSubscriptionOfferLoaded(_ success: Bool) {
        let event: SubscriptionOfferEvent = success ? .loaded : .loadFailed
        let next = SubscriptionOfferFlow.reduce(phase: appleMusicOfferPhase, event: event)
        if success {
            guard next == .visible, appleMusicOfferPhase == .loading else { return }
            appleMusicOfferPhase = .visible
            appleMusicSavePhase = .failed
            appleMusicOfferReady = true
            appleMusicSaveDetail = SubscriptionOfferFlow.message(phase: .visible)
            playlistError = LibrarySavePolicy.needsSubscriptionMessage
            UIAccessibility.post(notification: .announcement, argument: appleMusicSaveDetail)
            return
        }
        guard appleMusicOfferPhase == .loading || appleMusicOfferPhase == .visible else { return }
        appleMusicOfferPhase = next
        settleSubscriptionOffer(message: SubscriptionOfferFlow.message(phase: .failed))
    }

    func noteSubscriptionOfferDismissed() {
        let next = SubscriptionOfferFlow.reduce(phase: appleMusicOfferPhase, event: .presentationEnded)
        guard next != appleMusicOfferPhase else { return }
        appleMusicOfferPhase = next
        settleSubscriptionOffer(message: SubscriptionOfferFlow.message(phase: next))
    }

    /// Stops an offer that has not been accepted. Closing the save sheet calls this
    /// so the upsell cannot appear later with no explanation on screen.
    func abortSubscriptionOffer() {
        guard appleMusicOfferPhase == .loading || appleMusicOfferPhase == .visible else { return }
        appleMusicOfferPhase = .inactive
        savePlayback?.showOffer = false
        if appleMusicOfferReady {
            settleSubscriptionOffer(message: LibrarySavePolicy.needsSubscriptionMessage)
        }
    }

    private func settleSubscriptionOffer(message: String) {
        appleMusicSavePhase = .failed
        appleMusicOfferReady = true
        isWorking = false
        showMusicSettings = false
        playlistError = message
        appleMusicSaveDetail = message
        status = ""
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    private func markAppleMusicSaving(ticket: Int) {
        guard AppleMusicSaveTrack.isCurrent(taskTicket: appleMusicSaveTicket, ticket: ticket, generation: generation) else { return }
        appleMusicSaveDetail = LibrarySavePolicy.savingLabel
        UIAccessibility.post(notification: .announcement, argument: LibrarySavePolicy.savingLabel)
    }

    private func recordAppleMusicSave(_ outcome: LibrarySaveOutcome, ticket: Int) {
        let held = appleMusicSaveTicket
        guard AppleMusicSaveTrack.clearsWorking(taskTicket: held, ticket: ticket, generation: generation) else { return }
        appleMusicSaveTicket = AppleMusicSaveTrack.nextTaskTicket(taskTicket: held, ticket: ticket, generation: generation)
        isWorking = false
        appleMusicSaveTask = nil
        appleMusicOfferPhase = .inactive
        let playback = savePlayback
        switch outcome {
        case .saved(let count, let requested, let url, let missing, let incomplete):
            savedURL = url
            appleMusicSaveIncomplete = incomplete
            savedNote = LibrarySavePolicy.savedNote(
                count: count,
                requested: requested,
                missingCount: missing.count,
                incomplete: incomplete
            )
            appleMusicSaveDetail = savedNote
            playlistError = nil
            showMusicSettings = false
            appleMusicOfferReady = false
            status = ""
            appleMusicSavePhase = .saved
            showToast(LibrarySavePolicy.successToast(incomplete: incomplete), isError: false)
            UIAccessibility.post(notification: .announcement, argument: savedNote)
            scheduleSavedPromptDismissal()
        case .needsOffer(let songID):
            playback?.prepareSubscriptionOffer(songID: songID, message: .addMusic)
            playback?.showOffer = false
            appleMusicOfferReady = true
            playlistError = LibrarySavePolicy.needsSubscriptionMessage
            appleMusicSaveDetail = LibrarySavePolicy.needsSubscriptionMessage
            showMusicSettings = false
            status = ""
            appleMusicSavePhase = .failed
            UIAccessibility.post(notification: .announcement, argument: LibrarySavePolicy.needsSubscriptionMessage)
        case .notAuthorized:
            showMusicSettings = true
            appleMusicOfferReady = false
            playlistError = "Apple Music access is off, so the playlist was not saved. 30-second previews still play here, and Listen on Apple Music still opens the song. Allow Apple Music for Playlist Time Machine in Settings to save it."
            status = ""
            appleMusicSavePhase = .failed
            showToast("Apple Music could not save the playlist.", isError: true)
        case .failed(let message):
            appleMusicOfferReady = false
            playlistError = message
            status = ""
            appleMusicSavePhase = .failed
            showToast(message, isError: true)
        }
    }

    private func showToast(_ message: String, isError: Bool) {
        toastMessage = message
        toastIsError = isError
        toastTask?.cancel()
        let ticket = generation
        toastTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, ticket == self.generation, self.toastMessage == message else { return }
            self.toastMessage = nil
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        toastMessage = nil
    }

    func dismissSavedPrompt() {
        savedPromptTask?.cancel()
        savedPromptTask = nil
        savedNote = ""
        savedURL = nil
    }

    func openSavedPlaylist() {
        let url = savedURL
        dismissSavedPrompt()
        if let url {
            UIApplication.shared.open(url)
        }
    }

    private func scheduleSavedPromptDismissal() {
        savedPromptTask?.cancel()
        let ticket = generation
        savedPromptTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, ticket == self.generation else { return }
            savedNote = ""
            savedURL = nil
        }
    }

    private func clearTransientNotices() {
        dismissSavedPrompt()
        dismissToast()
    }

    func backToYear() {
        generation += 1
        detachInFlightSave()
        resetSaveChrome()
        document = nil
        playlistHits = []
        artworkImage = nil
        showCollage = false
        shareLink = nil
        status = ""
        clearTransientNotices()
        selectedHit = nil
    }

    /// Drops the UI reference for a save that belonged to the previous playlist.
    /// The detached work is left running so a library write is not aborted.
    private func detachInFlightSave() {
        appleMusicSaveTicket = AppleMusicSaveTrack.release()
        appleMusicSaveTask = nil
        isWorking = false
    }

    private func resetSaveChrome() {
        guard PlaylistSaveChrome.clearsSaveChrome(replacedDocument: true) else { return }
        appleMusicSaveIncomplete = PlaylistSaveChrome.kept(value: appleMusicSaveIncomplete, replacedDocument: true)
        appleMusicOfferReady = PlaylistSaveChrome.kept(value: appleMusicOfferReady, replacedDocument: true)
        // Inactive before the binding drops, so the dismiss callback does not
        // write the subscription explanation onto the next playlist.
        appleMusicOfferPhase = .inactive
        savePlayback?.showOffer = false
        appleMusicSavePhase = .editing
        appleMusicSaveDetail = ""
        showMusicSettings = false
        playlistError = nil
        showAppleMusicSave = false
    }

    private func loadShare(id: String) async {
        generation += 1
        detachInFlightSave()
        let ticket = generation
        isBuilding = true
        homeError = nil
        playlistError = nil
        clearTransientNotices()
        defer { if ticket == generation { isBuilding = false } }
        do {
            let loaded = try await PlaylistAPI.sharedPlaylist(id: id)
            guard ticket == generation else { return }
            apply(loaded)
        } catch {
            guard ticket == generation else { return }
            document = nil
            homeError = error.localizedDescription
        }
    }

    private func loadYear(_ year: Int) async {
        generation += 1
        detachInFlightSave()
        let ticket = generation
        if document == nil { isBuilding = true } else { isWorking = true }
        homeError = nil
        playlistError = nil
        clearTransientNotices()
        defer {
            if ticket == generation {
                isBuilding = false
                isWorking = false
            }
        }
        do {
            let loaded = try await PlaylistAPI.playlist(year: year, genres: [])
            guard ticket == generation else { return }
            UserDefaults.standard.set(String(year), forKey: "ptm-graduation-year")
            yearText = String(year)
            apply(loaded)
            let shareTicket = generation
            Task { await self.ensureShare(surfaceError: false, documentTicket: shareTicket) }
        } catch {
            guard ticket == generation else { return }
            if document == nil {
                homeError = error.localizedDescription
            } else {
                playlistError = error.localizedDescription
            }
        }
    }

    private func apply(_ loaded: PlaylistDocument) {
        resetSaveChrome()
        document = loaded
        if loaded.recipient != nil {
            yearText = String(loaded.playlist.graduationYear)
        }
        titleDraft = ""
        limits = loaded.limits
        if let share = loaded.share {
            shareLink = share
            shareTitle = loaded.playlist.title
            libraryDescription = loaded.library.description
        } else {
            shareLink = nil
            shareTitle = ""
            libraryDescription = loaded.library.description
        }
        playlistHits = loaded.playlist.hits
        status = loaded.filterMessage ?? ""
        clearTransientNotices()
        renderArtwork()
    }

    private func renderArtwork() {
        artworkTask?.cancel()
        guard let artwork = document?.artwork, let playlist = document?.playlist else {
            artworkImage = nil
            return
        }
        let startYear = playlist.startYear
        let endYear = playlist.endYear
        artworkTask = Task {
            let image = await PlaylistImages.renderArtwork(artwork, startYear: startYear, endYear: endYear)
            if Task.isCancelled { return }
            artworkImage = image
        }
    }

    @discardableResult
    private func ensureShare(surfaceError: Bool, documentTicket: Int? = nil) async -> ShareLink? {
        let ticket = documentTicket ?? generation
        guard let document else { return nil }
        if document.recipient != nil, let existing = document.share {
            shareLink = existing
            libraryDescription = document.library.description
            renderArtwork()
            return existing
        }
        let title = YearWindow.cleanTitle(titleDraft, graduationYear: document.playlist.graduationYear)
        if let shareLink, shareTitle == title {
            return shareLink
        }
        do {
            let year = document.playlist.graduationYear
            let created = try await PlaylistAPI.share(graduationYear: year, title: title)
            guard generation == ticket else { return nil }
            guard self.document?.playlist.graduationYear == year else { return nil }
            shareLink = created.link
            shareTitle = title
            libraryDescription = created.libraryDescription
            renderArtwork()
            return created.link
        } catch {
            if ShareErrorRouting.replacesPlaylistError(explicit: surfaceError, sameDocument: generation == ticket) {
                playlistError = error.localizedDescription
                status = ""
            }
            return nil
        }
    }
}
