//
//  TagsController.swift
//  Arya
//
//  The tag editor: genres, collections and labels of a movie or show, in
//  every place it is found (the mapped Plex library, the 4K one, and Silo).
//
//    GET  /api/tags/:type/:tmdbId?title=&year=[&searchTitle=&searchYear=]
//         Each copy with its tags. searchTitle / searchYear are tried on a
//         server that does not have the title under its TMDB name.
//    GET  /api/tags/suggestions/:type
//         Tags already in use on the servers.
//    POST /api/tags/apply
//         { mediaType, targets: [{ id, itemId }], add, remove }
//         Changes are made to the tags as they are at that moment, not as
//         they were when the dialog opened, so other edits are kept.
//

import Vapor

struct TagTargetDTO: Content {
    /// "plex", "plex4k" or "silo".
    let id: String
    let name: String
    let itemId: String
    /// The server's own name for the item, "Title (Year)".
    let itemTitle: String
    let tags: TagSet
    /// Collections the server fills by itself: the title can't be taken out.
    let fixedCollections: [String]
    let labelsSupported: Bool
    /// Set when the server ties the item to another TMDB title.
    let caution: String?
}

struct TagNoteDTO: Content {
    let id: String
    let name: String
    let message: String
    /// The title was looked for and is not there, so another name may help.
    let notFound: Bool
}

struct TagsResponse: Content {
    let targets: [TagTargetDTO]
    let notes: [TagNoteDTO]
}

struct TagTargetRef: Content {
    let id: String
    let itemId: String
}

struct TagApplyRequest: Content {
    let mediaType: String
    let targets: [TagTargetRef]
    let add: TagSet
    let remove: TagSet
}

struct TagResultDTO: Content {
    let id: String
    let name: String
    let errors: [String]
}

struct TagApplyResponse: Content {
    let results: [TagResultDTO]
}

struct TagsController: RouteCollection {
    private enum Target: String, CaseIterable {
        case plex, plex4k, silo
        var name: String {
            switch self {
            case .plex: return "Plex"
            case .plex4k: return "Plex 4K"
            case .silo: return "Silo"
            }
        }
    }

    private enum Lookup {
        case found(TagTargetDTO)
        case note(TagNoteDTO)
    }

    private struct Title {
        let tmdbId: Int
        let type: MediaType
        let title: String
        let year: String
        let searchTitle: String
        let searchYear: String
    }

    func boot(routes: RoutesBuilder) throws {
        let tags = routes.grouped("tags")
        tags.get("suggestions", ":type", use: suggestions)
        tags.get(":type", ":tmdbId", use: read)
        tags.post("apply", use: apply)
    }

    private func mediaType(_ raw: String?) throws -> MediaType {
        guard let raw, let type = MediaType(rawValue: raw), type != .collection else {
            throw Abort(.badRequest, reason: "Use tv or movie.")
        }
        return type
    }

    /// The mapped Plex libraries for a type: standard, then 4K.
    private func plexSections(_ state: AppState, _ type: MediaType) async -> [(target: Target, sectionId: String)] {
        let standard = await state.configStore.mapping(for: type, uhd: false).sectionId
        let uhd = await state.configStore.mapping(for: type, uhd: true).sectionId
        var out: [(target: Target, sectionId: String)] = []
        if !standard.isEmpty { out.append((.plex, standard)) }
        if !uhd.isEmpty, uhd != standard { out.append((.plex4k, uhd)) }
        return out
    }

    // MARK: - Read

    @Sendable
    func read(req: Request) async throws -> TagsResponse {
        let state = try req.appStateOrAbort()
        let type = try mediaType(req.parameters.get("type"))
        guard let tmdbId = req.parameters.get("tmdbId", as: Int.self), tmdbId > 0 else {
            throw Abort(.badRequest, reason: "Invalid TMDB id.")
        }
        func query(_ name: String) -> String {
            (req.query[String.self, at: name] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let wanted = Title(tmdbId: tmdbId, type: type, title: query("title"), year: query("year"),
                           searchTitle: query("searchTitle"), searchYear: query("searchYear"))
        guard !wanted.title.isEmpty else { throw Abort(.badRequest, reason: "Missing title.") }

        let conn = await state.connection()
        let sections = conn.plexConfigured ? await plexSections(state, type) : []
        var lookups = await withTaskGroup(of: (Int, Lookup).self) { group in
            for (i, section) in sections.enumerated() {
                group.addTask { (i, await self.readPlex(state, conn, wanted, section.target, section.sectionId)) }
            }
            if let key = conn.siloAPIKey {
                group.addTask { (sections.count, await self.readSilo(state, conn.siloServer, key, wanted)) }
            }
            var out: [(Int, Lookup)] = []
            for await result in group { out.append(result) }
            return out.sorted { $0.0 < $1.0 }.map { $0.1 }
        }
        if conn.plexConfigured && sections.isEmpty {
            lookups.insert(note(.plex, "No Plex library is chosen for \(type == .tv ? "shows" : "movies"). Set it in Settings."), at: 0)
        }

        var targets: [TagTargetDTO] = [], notes: [TagNoteDTO] = []
        for lookup in lookups {
            switch lookup {
            case .found(let target): targets.append(target)
            case .note(let note): notes.append(note)
            }
        }
        // Most titles have one Plex copy: that is not worth a remark.
        let plexIds = [Target.plex.rawValue, Target.plex4k.rawValue]
        if targets.contains(where: { plexIds.contains($0.id) }) {
            notes.removeAll { $0.notFound && plexIds.contains($0.id) }
        }
        return TagsResponse(targets: targets, notes: notes)
    }

    private func note(_ target: Target, _ message: String, notFound: Bool = false) -> Lookup {
        .note(TagNoteDTO(id: target.rawValue, name: target.name, message: message, notFound: notFound))
    }

    private func readPlex(_ state: AppState, _ conn: EffectiveConnection, _ wanted: Title,
                          _ target: Target, _ sectionId: String) async -> Lookup {
        let plex = state.plex, server = conn.plexServer, token = conn.plexToken
        do {
            var key = try await plex.findByTmdbGuid(
                server: server, token: token, sectionId: sectionId,
                title: wanted.title, tmdbId: wanted.tmdbId, type: wanted.type)
            // A show's row lists no files to check, so prefer its exact name.
            if key == nil, wanted.type == .tv {
                key = try await plex.findByExactTitle(
                    server: server, token: token, sectionId: sectionId,
                    title: wanted.title, year: wanted.year, type: wanted.type)
            }
            if key == nil {
                key = try await plex.searchMedia(
                    server: server, token: token, sectionId: sectionId, title: wanted.title, year: wanted.year,
                    tmdbId: String(wanted.tmdbId), searchType: wanted.type)?.ratingKey
            }
            if key == nil, !wanted.searchTitle.isEmpty {
                key = try await plex.findByExactTitle(
                    server: server, token: token, sectionId: sectionId,
                    title: wanted.searchTitle, year: wanted.searchYear, type: wanted.type)
            }
            if key == nil, !wanted.searchTitle.isEmpty {
                key = try await plex.searchMedia(
                    server: server, token: token, sectionId: sectionId, title: wanted.searchTitle,
                    year: wanted.searchYear, tmdbId: String(wanted.tmdbId), searchType: wanted.type)?.ratingKey
            }
            guard let key, let item = try await plex.tagItem(server: server, token: token, ratingKey: key) else {
                return note(target, "This title was not found.", notFound: true)
            }
            let other = item.tmdbId.map { $0 != String(wanted.tmdbId) } ?? false
            return .found(TagTargetDTO(
                id: target.rawValue, name: target.name, itemId: key, itemTitle: item.displayName,
                tags: item.tags, fixedCollections: [], labelsSupported: true,
                caution: other ? "\(target.name) has \(item.displayName) as TMDB ID \(item.tmdbId ?? ""), not "
                    + "\(wanted.tmdbId). Tick it only if it is the right title." : nil))
        } catch {
            return note(target, "Could not read it: \(Self.describe(error))")
        }
    }

    private func readSilo(_ state: AppState, _ server: String, _ apiKey: String, _ wanted: Title) async -> Lookup {
        let silo = state.silo, isMovie = wanted.type == .movie
        do {
            var found = try await silo.findItem(server: server, apiKey: apiKey, tmdbId: wanted.tmdbId, isMovie: isMovie,
                                                title: wanted.title, year: wanted.year)
            var close: [String] = []
            if found == nil, !wanted.searchTitle.isEmpty {
                let rows = try await silo.catalog(server: server, apiKey: apiKey, isMovie: isMovie)
                switch SiloTitleMatch.find(title: wanted.searchTitle, year: wanted.searchYear,
                                           tmdbId: wanted.tmdbId, in: rows) {
                case .match(let item): found = item
                case .none(let names), .several(let names): close = names
                }
            }
            guard let found else {
                let hint = close.isEmpty ? "" : " Close: \(close.joined(separator: ", "))."
                return note(.silo, "This title was not found.\(hint)", notFound: true)
            }
            guard let item = try await Self.siloItem(silo, server, apiKey, found.contentId).item else {
                return note(.silo, "This title was not found.", notFound: true)
            }
            return .found(TagTargetDTO(
                id: Target.silo.rawValue, name: Target.silo.name, itemId: found.contentId,
                itemTitle: found.displayName, tags: item.tags,
                fixedCollections: TagSet.unique(item.collections.filter { !$0.isManual }.map(\.title)),
                labelsSupported: item.customTags != nil, caution: nil))
        } catch {
            return note(.silo, "Could not read it: \(Self.describe(error))")
        }
    }

    private static func siloItem(
        _ silo: SiloService, _ server: String, _ apiKey: String, _ contentId: String
    ) async throws -> (item: SiloService.TagItem?, all: [SiloService.Collection]) {
        let profile = try await silo.primaryProfileId(server: server, apiKey: apiKey)
        let all = try await silo.collections(server: server, apiKey: apiKey)
        return (try await silo.tagItem(server: server, apiKey: apiKey, profileId: profile,
                                       contentId: contentId, all: all), all)
    }

    // MARK: - Suggestions

    @Sendable
    func suggestions(req: Request) async throws -> TagSet {
        let state = try req.appStateOrAbort()
        let type = try mediaType(req.parameters.get("type"))
        let conn = await state.connection()
        let sections = conn.plexConfigured ? await plexSections(state, type) : []
        // Plex first: its spelling is kept where Silo has the tag in lower case.
        var found: [TagSet] = []
        for section in sections {
            found.append(await state.plex.tagsInUse(server: conn.plexServer, token: conn.plexToken,
                                                    sectionId: section.sectionId, type: type))
        }
        if let key = conn.siloAPIKey {
            found.append(await state.silo.tagsInUse(server: conn.siloServer, apiKey: key, isMovie: type == .movie))
        }
        var out = TagSet()
        for kind in TagKind.allCases {
            out[kind] = TagSet.unique(found.flatMap { $0[kind] })
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
        return out
    }

    // MARK: - Apply

    @Sendable
    func apply(req: Request) async throws -> TagApplyResponse {
        let state = try req.appStateOrAbort()
        let body = try req.content.decode(TagApplyRequest.self)
        let type = try mediaType(body.mediaType)
        let add = body.add.cleaned, remove = body.remove.cleaned
        guard !add.isEmpty || !remove.isEmpty else { throw Abort(.badRequest, reason: "Nothing to change.") }
        guard !body.targets.isEmpty else { throw Abort(.badRequest, reason: "Choose at least one server.") }
        let targets = try body.targets.map { ref -> (Target, String) in
            guard let target = Target(rawValue: ref.id), !ref.itemId.isEmpty,
                  target == .silo || ref.itemId.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                throw Abort(.badRequest, reason: "Unknown item '\(ref.id)'.")
            }
            return (target, ref.itemId)
        }
        let conn = await state.connection()

        // One after the other: Plex HD and 4K are the same server.
        var results: [TagResultDTO] = []
        for (target, itemId) in targets {
            var errors: [String]
            do {
                errors = target == .silo
                    ? try await applySilo(state, conn, itemId, add, remove)
                    : try await applyPlex(state, conn, itemId, type, add, remove)
            } catch {
                errors = [Self.describe(error)]
            }
            results.append(TagResultDTO(id: target.rawValue, name: target.name, errors: errors))
            req.logger.info("Tags: \(target.name) \(itemId): \(errors.isEmpty ? "updated" : errors.joined(separator: " "))")
        }
        return TagApplyResponse(results: results)
    }

    private func applyPlex(_ state: AppState, _ conn: EffectiveConnection, _ key: String, _ type: MediaType,
                           _ add: TagSet, _ remove: TagSet) async throws -> [String] {
        try conn.requirePlex()
        let plex = state.plex, server = conn.plexServer, token = conn.plexToken
        guard let item = try await plex.tagItem(server: server, token: token, ratingKey: key),
              item.typeValue == (type == .tv ? 2 : 1) else {
            return ["The item is no longer in Plex."]
        }
        try await plex.editTags(server: server, token: token, item: item, add: add, remove: remove)

        // Plex answers 200 to edits it ignores, so look at what it stored.
        var problems: [String] = []
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(nanoseconds: 700_000_000) }
            guard let after = try await plex.tagItem(server: server, token: token, ratingKey: key) else { break }
            problems = TagKind.allCases.flatMap { kind -> [String] in
                let left = TagChange(current: after.tags[kind], add: add[kind], remove: remove[kind])
                return left.added.map { "Plex did not add the \(kind.rawValue) '\($0)'." }
                    + left.removed.map { "Plex did not remove the \(kind.rawValue) '\($0)'." }
            }
            if problems.isEmpty { break }
        }
        return problems
    }

    private func applySilo(_ state: AppState, _ conn: EffectiveConnection, _ contentId: String,
                           _ add: TagSet, _ remove: TagSet) async throws -> [String] {
        guard let apiKey = conn.siloAPIKey else { throw SiloService.SiloError.notConfigured }
        let silo = state.silo, server = conn.siloServer
        let (found, all) = try await Self.siloItem(silo, server, apiKey, contentId)
        guard let item = found else { return ["The item is no longer in Silo."] }
        var errors: [String] = []

        let genres = TagChange(current: item.genres, add: add.genres, remove: remove.genres)
        let labels = TagChange(current: item.customTags ?? [], add: add.labels, remove: remove.labels)
        let canLabel = item.customTags != nil
        if !canLabel && !labels.isEmpty {
            errors.append("This version of Silo has no custom tags, so the labels were not saved there.")
        }
        do {
            try await silo.setTags(server: server, apiKey: apiKey, item: item,
                                   genres: genres.isEmpty ? nil : genres.result,
                                   customTags: labels.isEmpty || !canLabel ? nil : labels.result)
        } catch {
            errors.append(Self.describe(error))
        }

        // Each collection is a call of its own: one failing leaves the others.
        for title in remove.collections {
            for c in item.collections where TagSet.key(c.title) == TagSet.key(title) {
                guard c.isManual else {
                    errors.append("Silo fills the collection '\(c.title)' by itself, so the title stays in it.")
                    continue
                }
                do {
                    try await silo.removeFromCollection(server: server, apiKey: apiKey, collectionId: c.id, contentId: contentId)
                } catch { errors.append("Collection '\(c.title)': \(Self.describe(error))") }
            }
        }
        let inside = Set(item.collections.map { TagSet.key($0.title) })
        for title in add.collections where !inside.contains(TagSet.key(title)) {
            // Silo can hold one of the same name per library.
            let here = all.filter { c in
                TagSet.key(c.title) == TagSet.key(title) && !Set(c.libraries).isDisjoint(with: item.libraryIds)
            }
            do {
                if here.isEmpty {
                    let made = try await silo.createCollection(server: server, apiKey: apiKey, title: title,
                                                               libraryIds: item.libraryIds)
                    try await silo.addToCollection(server: server, apiKey: apiKey, collection: made, contentId: contentId)
                } else if here.contains(where: \.isManual) {
                    for c in here where c.isManual {
                        try await silo.addToCollection(server: server, apiKey: apiKey, collection: c, contentId: contentId)
                    }
                } else {
                    errors.append("Silo fills the collection '\(title)' by itself, so titles can't be added to it.")
                }
            } catch { errors.append("Collection '\(title)': \(Self.describe(error))") }
        }
        return errors
    }

    /// Never the raw URLError: its text can hold the address with the token.
    private static func describe(_ error: Error) -> String {
        switch error {
        case let e as SiloService.SiloError: return e.description
        case let e as PlexHTTPError: return e.errorDescription ?? "Plex refused the request."
        case let e as AbortError: return e.reason
        case let e as URLError:
            switch e.code {
            case .userAuthenticationRequired: return "The server rejected the token. Check it in Settings."
            case .timedOut: return "The server took too long to answer."
            default: return "The server could not be reached."
            }
        default: return "Unexpected error."
        }
    }
}
