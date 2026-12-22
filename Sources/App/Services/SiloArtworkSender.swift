//
//  SiloArtworkSender.swift
//  Arya
//
//  Sends one image into its Silo slot. Shared by Update Silo and the full
//  library scan, so both follow the same rules: posters, backdrops and logos
//  are uploaded (a collection takes no logo); a title card is offered to Silo as a one-time link, because
//  Silo can only set an episode still from a URL.
//

import Foundation

struct SiloArtworkSender: Sendable {
    let silo: SiloService
    let tokens: SiloFetchTokens
    let server: String
    let apiKey: String
    /// This app's address as Silo sees it; nil = title cards cannot be sent.
    let callbackBase: String?

    enum SendError: Error, CustomStringConvertible {
        case noCallback
        case noSlot(AssetType)

        var description: String {
            switch self {
            case .noCallback:
                return "Silo cannot reach this app: set SILO_CALLBACK_URL in .env (e.g. http://192.168.1.10:9292)."
            case .noSlot(let type):
                return "Silo has no slot for \(type.rawValue.lowercased())."
            }
        }
    }

    func send(type: AssetType, contentId: String, path: String) async throws {
        switch type {
        case .showPoster, .moviePoster, .seasonPoster:
            try await upload(.poster, contentId, path)
        case .showBackdrop, .movieBackdrop:
            try await upload(.backdrop, contentId, path)
        case .logo:
            try await upload(.logo, contentId, path)
        case .episodeTitleCard:
            guard let callbackBase else { throw SendError.noCallback }
            let token = await tokens.register(path: path)
            do {
                try await silo.applyImage(server: server, apiKey: apiKey, contentId: contentId, type: "still",
                                          imageURL: "\(callbackBase)/silo-fetch/\(token)")
                await tokens.remove(token)
            } catch {
                await tokens.remove(token)
                throw error
            }
        case .collectionPoster:
            try await silo.uploadCollectionImage(
                server: server, apiKey: apiKey, collectionId: contentId, slot: .poster, filePath: path)
        case .collectionBackdrop:
            try await silo.uploadCollectionImage(
                server: server, apiKey: apiKey, collectionId: contentId, slot: .backdrop, filePath: path)
        case .squareArt:
            throw SendError.noSlot(type)
        }
    }

    private func upload(_ slot: SiloService.ImageSlot, _ contentId: String, _ path: String) async throws {
        try await silo.uploadImage(server: server, apiKey: apiKey, contentId: contentId, slot: slot, filePath: path)
    }

    /// Silo's error, plus a hint when a title card failed in a way that
    /// usually means Silo could not open this app's link.
    func message(for error: SiloService.SiloError, type: AssetType) -> String {
        guard type == .episodeTitleCard, case .http(let code, _) = error, code >= 500 || code == 400 else {
            return error.description
        }
        return error.description + " Silo may not be able to reach \(callbackBase ?? "this app"); "
            + "set SILO_CALLBACK_URL to an address Silo can open."
    }
}
