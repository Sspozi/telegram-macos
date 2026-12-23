import CLoomHost
import Foundation
import LoomCore
import LoomTelegramAPI
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCore

public enum LoomEmojiWindow {
    public typealias Keywords = (String, Bool) -> Signal<[String], NoError>
}

final class ClientStickers: LoomMediaViewport {
    typealias Send = (_ file: TelegramMediaFile, _ silent: Bool, _ pack: ItemCollectionId?) -> Void

    private static let prefix = "stickerPanel:"
    private static let supported: Set<String> = ["favorite", "unfavorite", "silent", "removeRecent", "remove"]

    private let account: Account
    private let engine: TelegramEngine
    private let media: ClientMedia
    private let avatars: ClientAvatars
    private let sample: Bool
    private let send: Send
    private let place = ValuePromise(PeerId(0), ignoreRepeated: true)
    private let grid = ClientGrid()
    private var browser: LoomStickerBrowser?
    private var lookup: LoomStickerBrowser.Lookup?
    private var choosing: ((PeerActivitySpace, Bool) -> Void)?
    private var space: PeerActivitySpace?
    private var typed: Date?
    private var categories: [String: EmojiSearchCategories.Group] = [:]
    private var waiting: [String: Disposable] = [:]
    private var pinned: (name: String, file: TelegramMediaFile)?
    private(set) var screen: Screen!

    init(_ app: ClientApp, account: Account, engine: TelegramEngine, media: ClientMedia, avatars: ClientAvatars, send: @escaping Send) throws {
        (self.account, self.engine, self.media, self.avatars, self.send, sample) = (account, engine, media, avatars, send, app.sample)
        browser = LoomStickerBrowser(source, (category: { [weak self] in self?.categories[$0] }, language: { Platform.current.input.keyboardLocale },
                                              resolve: { [weak self] in self?.resolve($0, $1) }), { [weak self] in self?.keywords($0, $1) ?? .single([]) })
        let backend = ClientPanelBackend(engine) { [browser] in $0.stickerBrowser = { _ in browser } }
        screen = try app.screen("entertainment.stickers", background: "clear", state: ["bottomInset": 56, "menuPanel": true, "width": 350], backend: { _ in backend }, libraries: { [weak self, weak app] libraries in
            if let self { LoomMediaCommand.install(libraries, host: self) }
            ClientPanelBackend.menu(libraries, app, Self.supported)
        })
        grid.attach(screen)
        grid.scrolled = { [weak self] in self?.choose() }
        screen.draw { [weak self] name, canvas, rect in self?.draw(name, canvas, rect) ?? false }
    }

    deinit { waiting.values.forEach { $0.dispose() } }

    func show(_ place: PeerAndThreadId) {
        space = place.space
        self.place.set(place.peerId)
    }

    func hide() {
        guard typed != nil, let space else { return }
        typed = nil
        choosing?(space, false)
    }

    private func choose() {
        guard let space, space.peerId != account.peerId, typed.map({ Date().timeIntervalSince($0) > 4 }) ?? true else { return }
        typed = Date()
        choosing?(space, true)
    }

    private var source: LoomStickerBrowser.Grid {
        (queue: .concurrentDefaultQueue(), peer: place.get(), blocked: { false }, bind: { [weak self] lookup, _, peers in
            self?.lookup = lookup
            for peer in peers { _ = self?.avatars.name(peer) }
        }, activity: { [weak self] in self?.choosing = $0 }, avatar: { "peer:\($0.toInt64())" }, featured: { [sample] packs, update in
            guard !sample else {
                update(0, true, false)
                return {}
            }
            let disposable = (packs |> deliverOnMainQueue).start(next: { update($0.count, true, $0.contains(where: \.unread)) })
            return { disposable.dispose() }
        }, categories: sample ? nil : .combinedChatStickers, icons: { [weak self] found in
            found |> deliverOnMainQueue |> map { categories in
                let groups = categories?.groups ?? []
                self?.categories = Dictionary(groups.map { (String($0.id), $0) }, uniquingKeysWith: { first, _ in first })
                return groups.map { ($0, nil) }
            }
        }, restriction: { [place, engine] emit in
            let peer = place.get() |> mapToSignal { engine.data.subscribe(TelegramEngine.EngineData.Item.Peer.Peer(id: $0)) }
            let disposable = (peer |> deliverOnMainQueue).start(next: { peer in
                let peer = peer?._asPeer(), channel = peer as? TelegramChannel, ban = channel?.hasBannedPermission(.banSendStickers)
                let isBanned = (peer as? TelegramGroup)?.hasBannedPermission(.banSendStickers) == true
                emit(ban?.0 ?? (isBanned ? 0 : nil), ban?.1 ?? false, channel?.sendPaidMessageStars?.value)
            })
            return { disposable.dispose() }
        })
    }

    private func keywords(_ text: String, _ isComplete: Bool) -> Signal<[String], NoError> {
        guard !sample else { return .single([]) }
        return engine.stickers.searchEmojiKeywords(inputLanguageCode: Platform.current.input.keyboardLocale, query: text, completeMatch: isComplete) |> map { $0.flatMap(\.emoticons) }
    }

    private func asset(_ name: String) -> LoomStickerBrowser.Asset? {
        guard name.hasPrefix(Self.prefix) else { return nil }
        let parts = name.dropFirst(Self.prefix.count).split(separator: ":").map(String.init)
        return parts.count == 3 ? lookup?(parts[0], parts[1], parts[2]) : nil
    }

    static func collection(_ key: String) -> ItemCollectionId? {
        let parts = key.split(separator: "_")
        guard parts.count == 2, let namespace = Int32(parts[0]), let id = Int64(parts[1]) else { return nil }
        return ItemCollectionId(namespace: namespace, id: id)
    }

    private func resolve(_ name: String, _ done: @escaping (TelegramMediaFile) -> Void) {
        if let pinned, pinned.name == name { return done(pinned.file) }
        guard let asset = asset(name) else { return }
        if let file = asset.file { return done(file) }
        let _ = (asset.pending ?? .complete()).start(next: { if let file = $0 { done(file) } })
    }

    private func draw(_ name: String, _ canvas: Canvas, _ rect: CGRect) -> Bool {
        if avatars.draw(name, canvas, rect, on: screen) { return true }
        guard name.hasPrefix(Self.prefix) else { return false }
        if name.hasPrefix(Self.prefix + "g:") { return media.custom(String(name.split(separator: ":")[2]), canvas, rect, on: screen) }
        guard let asset = asset(name) else { return true }
        if let file = asset.file {
            waiting.removeValue(forKey: name)?.dispose()
            media.teach(file)
            return media.custom(String(file.fileId.id), canvas, rect, on: screen)
        }
        if let id = asset.emoji { return media.custom(String(id), canvas, rect, on: screen) }
        if let pending = asset.pending, waiting[name] == nil { waiting[name] = (pending |> deliverOnMainQueue).start(next: { _ in loom_host_redraw() }) }
        return true
    }

    func observeRelease(_ update: @escaping (Bool, Value?, Double) -> Void) -> () -> Void {
        update(false, nil, 0)
        return {}
    }

    func viewport(_ call: LoomCall, scrolled: Bool) -> (Value, Double)? { grid.position.map { ($0.key, $0.offset) } }

    func perform(_ command: LoomMediaCommand, _ call: LoomCall) {
        switch command {
        case let .scroll(header, section, revision, event):
            _ = lookup?("prefetch", section, "")
            let offset = grid.scroll(to: header)
            call.send(event, [revision, offset.map(Value.double) ?? .null])
        case .top: grid.scrollToTop()
        case let .send(name, pack, silent, _): resolve(name) { [send] in send($0, silent, Self.collection(pack)) }
        case let .pin(name):
            pinned = nil
            if !name.isEmpty { resolve(name) { [weak self] in self?.pinned = (name, $0) } }
        default: break
        }
    }
}
