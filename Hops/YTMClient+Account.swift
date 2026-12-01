import Foundation

/// The signed-in account's song actions: rating a song, and adding to, taking out of and
/// making playlists. Ported from the desktop app's src/ytm.rs (`song_rating`, `set_like`,
/// `remove_other_half_like`, `dislike`, `write`, `create_playlist_with`, `add_videos`,
/// `remove_videos`). Every one needs a sign-in and throws `AccountError.signInRequired`
/// ("Sign in to do that") without one.
extension YTMClient {
    /// What an add does with songs the playlist has already (desktop `Duplicates`).
    enum DuplicatePolicy {
        /// Add nothing if any are there, and say so (`PlaylistAddResult.alreadyThere`).
        case ask
        /// Add only the songs it doesn't have.
        case skip
        /// Add them all, a second time for some.
        case add

        /// DEDUPE_OPTION_SKIP skips the check, not the songs: it's the one that adds twice.
        var dedupeOption: String {
            switch self {
            case .ask: return "DEDUPE_OPTION_CHECK"
            case .skip: return "DEDUPE_OPTION_DROP_DUPLICATE"
            case .add: return "DEDUPE_OPTION_SKIP"
            }
        }
    }

    enum PlaylistAddResult {
        case added
        /// `.ask` found songs the playlist has already, and added none: offer
        /// "Add anyway" (`.add`) or "Add the new ones" (`.skip`).
        case alreadyThere
    }

    // MARK: Ratings

    /// The account's current rating of `videoId`, nil when the answer doesn't say.
    func songRating(_ videoId: String) async throws -> SongRating? {
        try requireAccount()
        let v = try await webCall("next", ["videoId": videoId, "isAudioOnly": true], signedIn: true)
        return Self.parseSongRating(v, videoId: videoId)
    }

    func like(_ videoId: String) async throws {
        likeClock += 1
        likeMarks[videoId] = likeClock
        try await accountWrite("like/like", ["target": ["videoId": videoId]])
    }

    func dislike(_ videoId: String) async throws {
        likeClock += 1
        likeMarks[videoId] = likeClock
        try await accountWrite("like/dislike", ["target": ["videoId": videoId]])
    }

    /// Take a like away, then the like of the song's other version if it has one (a music
    /// video and its song are liked separately, and with Premium Liked Music lists a liked
    /// music video as its song, so the one shown may not hold the like). Returns the other
    /// version's id when its like went too. Only the first step can fail the call: the
    /// other version's is a best effort, as the song's own like is gone either way.
    @discardableResult
    func removeLike(_ videoId: String) async throws -> String? {
        let account = accountKey
        let mark = likeClock
        try await accountWrite("like/removelike", ["target": ["videoId": videoId]])
        do {
            return try await removeOtherHalfLike(videoId, account: account, mark: mark)
        } catch {
            return nil
        }
    }

    /// Clear a dislike (back to no rating). Unlike `removeLike`, nothing else is touched.
    func removeDislike(_ videoId: String) async throws {
        try await accountWrite("like/removelike", ["target": ["videoId": videoId]])
    }

    /// Set the rating to `rating`, given the one it has now (`current`, nil if unknown):
    /// `.indifferent` from a like goes through `removeLike`, so the other version's goes too.
    func setRating(_ videoId: String, to rating: SongRating, from current: SongRating?) async throws {
        switch rating {
        case .like:
            try await like(videoId)
        case .dislike:
            try await dislike(videoId)
        case .indifferent:
            if current == .dislike {
                try await removeDislike(videoId)
            } else {
                _ = try await removeLike(videoId)
            }
        }
    }

    private func removeOtherHalfLike(_ videoId: String, account: String?, mark: Int) async throws -> String? {
        guard account != nil, accountKey == account else { return nil }
        let body: [String: Any] = ["videoId": videoId, "isAudioOnly": true, "enablePersistentPlaylistPanel": true]
        let v = try await webCall("next", body, signedIn: true)
        guard let other = Self.otherHalf(v, videoId: videoId) else { return nil }
        // Paced as the desktop's LIKE_GAP.
        try await Task.sleep(nanoseconds: 400_000_000)
        // Either song liked again meanwhile: leave that like alone.
        guard accountKey == account, (likeMarks[other] ?? 0) <= mark, (likeMarks[videoId] ?? 0) <= mark else { return nil }
        try await accountWrite("like/removelike", ["target": ["videoId": other]])
        return other
    }

    /// The account's rating in a `next` answer for `videoId` (desktop `parse_song_rating`):
    /// the segmented like button's entity, newest value from `frameworkUpdates` first, but
    /// only when the answer is about `videoId`; else the older overlay's like button whose
    /// target is `videoId`.
    static func parseSongRating(_ v: JSON, videoId: String) -> SongRating? {
        let overlay = v["playerOverlays"]["playerOverlayRenderer"]
        if v["currentVideoEndpoint"]["watchEndpoint"]["videoId"].string == videoId {
            let mutations = v["frameworkUpdates"]["entityBatchUpdate"]["mutations"].array
            let buttons = overlay["videoActionBar"]["videoActionBarViewModel"]["buttons"].array
            for raw in buttons {
                let button: JSON = raw["buttonViewModel"].exists ? raw["buttonViewModel"] : raw
                var likeModel: JSON = button["segmentedLikeDislikeButtonViewModel"]["likeButtonViewModel"]
                if likeModel["likeButtonViewModel"].exists { likeModel = likeModel["likeButtonViewModel"] }
                let entity = likeModel["likeStatusEntity"]
                var updated: SongRating?
                if let key = likeModel["likeStatusEntityKey"].string ?? entity["key"].string {
                    for mutation in mutations.reversed() {
                        let payload = mutation["payload"]["likeStatusEntity"]
                        guard payload["key"].string == key else { continue }
                        if let r = SongRating(status: payload["likeStatus"].string) {
                            updated = r
                            break
                        }
                    }
                }
                if let r = updated { return r }
                if let r = SongRating(status: entity["likeStatus"].string) { return r }
            }
        }
        // Older player overlays carry the target and rating directly.
        for action in overlay["actions"].array {
            let button = action["likeButtonRenderer"]
            guard button["target"]["videoId"].string == videoId else { continue }
            if let r = SongRating(status: button["likeStatus"].string) { return r }
        }
        return nil
    }

    /// The other version (song or music video) a `next` answer pairs with `videoId`, on
    /// Premium accounts (desktop `parse_other_half`).
    static func otherHalf(_ v: JSON, videoId: String) -> String? {
        let panel = v["contents"]["singleColumnMusicWatchNextResultsRenderer"]["tabbedRenderer"]["watchNextTabbedResultsRenderer"]["tabs"][0]["tabRenderer"]["content"]["musicQueueRenderer"]["content"]["playlistPanelRenderer"]
        for item in panel["contents"].array {
            let wrapper = item["playlistPanelVideoWrapperRenderer"]
            guard wrapper["primaryRenderer"]["playlistPanelVideoRenderer"]["videoId"].string == videoId else { continue }
            for counterpart in wrapper["counterpart"].array {
                if let id = counterpart["counterpartRenderer"]["playlistPanelVideoRenderer"]["videoId"].string {
                    return id
                }
            }
        }
        return nil
    }

    // MARK: Playlists

    /// The playlists a song can be added to: the library's playlists whose ids start
    /// with "PL", as the desktop's picker lists them ("LM", "SE" and the like are
    /// automatic lists). Saved playlists of other people start with "PL" too; adding to
    /// one is refused (`AccountError.rejected`).
    func editablePlaylists() async throws -> [Card] {
        try requireAccount()
        let cards = try await libraryPlaylists()
        return cards.filter { card in
            guard case .route(.playlist(let id)) = card.kind else { return false }
            return id.hasPrefix("PL")
        }
    }

    /// Add songs to a playlist in one request (desktop `add_videos`). With `.ask`, a
    /// refusal that offers to add them anyway means some are there already:
    /// `.alreadyThere`, and none went in. Any other refusal throws `AccountError.rejected`.
    func addToPlaylist(_ playlistId: String, videoIds: [String], duplicates: DuplicatePolicy = .ask) async throws -> PlaylistAddResult {
        try requireAccount()
        guard !videoIds.isEmpty else { return .added }
        let option = duplicates.dedupeOption
        var actions = [[String: Any]]()
        for videoId in videoIds {
            let action: [String: Any] = ["action": "ACTION_ADD_VIDEO", "addedVideoId": videoId, "dedupeOption": option]
            actions.append(action)
        }
        let body: [String: Any] = ["playlistId": Self.editableListId(playlistId), "actions": actions]
        // Not `accountWrite`: the duplicates answer is a refusal, and must be read first.
        let v = try await webCall("browse/edit_playlist", body, retry: false, signedIn: true, resend: false)
        if duplicates == .ask && Self.asksAboutDuplicates(v) { return .alreadyThere }
        if Self.refused(v) { throw AccountError.rejected }
        return .added
    }

    func addToPlaylist(_ playlistId: String, videoId: String, duplicates: DuplicatePolicy = .ask) async throws -> PlaylistAddResult {
        try await addToPlaylist(playlistId, videoIds: [videoId], duplicates: duplicates)
    }

    /// Take entries out of a playlist in one request (desktop `remove_videos`): each a
    /// song and its entry id in that playlist (`Track.setVideoId`, set on a playlist's rows).
    func removeFromPlaylist(_ playlistId: String, entries: [(videoId: String, setVideoId: String)]) async throws {
        var actions = [[String: Any]]()
        for entry in entries {
            let action: [String: Any] = ["action": "ACTION_REMOVE_VIDEO", "removedVideoId": entry.videoId, "setVideoId": entry.setVideoId]
            actions.append(action)
        }
        let body: [String: Any] = ["playlistId": Self.editableListId(playlistId), "actions": actions]
        try await accountWrite("browse/edit_playlist", body)
    }

    /// Take `track` (a row of that playlist, so it has its `setVideoId`) out of a playlist.
    func removeFromPlaylist(_ playlistId: String, track: Track) async throws {
        guard let setVideoId = track.setVideoId else { throw AccountError.notInPlaylist }
        try await removeFromPlaylist(playlistId, entries: [(videoId: track.id, setVideoId: setVideoId)])
    }

    /// Make a private playlist holding `videoIds` (may be empty) and return its id
    /// (desktop `create_playlist_with`). "<" and ">" are taken out of the title: YouTube
    /// Music refuses titles with them.
    func createPlaylist(title: String, videoIds: [String]) async throws -> String {
        let stripped: String = title.filter { $0 != "<" && $0 != ">" }
        let cleaned = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw AccountError.emptyTitle }
        var body: [String: Any] = ["title": cleaned, "description": "", "privacyStatus": "PRIVATE"]
        if !videoIds.isEmpty { body["videoIds"] = videoIds }
        let v = try await accountWrite("playlist/create", body)
        guard let id = v["playlistId"].string, !id.isEmpty else { throw AccountError.noPlaylist }
        return id
    }

    // MARK: Plumbing

    /// A change on the account (desktop `write`): a signed-in call, sent once (the usual
    /// retry re-sends the whole call, which for a change could make it twice), that throws
    /// unless the answer's `status`, when there is one, says SUCCEEDED.
    @discardableResult
    private func accountWrite(_ endpoint: String, _ body: [String: Any]) async throws -> JSON {
        try requireAccount()
        let v = try await webCall(endpoint, body, retry: false, signedIn: true, resend: false)
        if Self.refused(v) { throw AccountError.rejected }
        return v
    }

    private func requireAccount() throws {
        guard isSignedIn else { throw AccountError.signInRequired }
    }

    /// A `status` that isn't a success. No status at all counts as done, as on desktop.
    static func refused(_ v: JSON) -> Bool {
        guard let status = v["status"].string else { return false }
        return !status.contains("SUCCEEDED")
    }

    /// A refused add that offers to add the songs anyway (a toast for one, a dialog for
    /// more): that offer is the same add with the check skipped, in any language.
    static func asksAboutDuplicates(_ v: JSON) -> Bool {
        refused(v) && v["actions"].containsString("DEDUPE_OPTION_SKIP")
    }

    /// A playlist id as edits take it: without the "VL" browse prefix.
    static func editableListId(_ id: String) -> String {
        id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
    }
}
