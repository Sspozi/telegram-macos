import CLoomHost
import Foundation
import LoomCore
import LoomTelegramAPI
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCore

enum EmojiSegment: Hashable {}

enum EmojiesLoomSession {
    typealias Lists = (media: [String: [RecentMediaItem]], reactions: [String: [RecentReactionItem]], gifts: [RecentStarGiftItem])
}

func isDefaultStatusesPackId(_ reference: StickerPackReference?) -> Bool { reference == .iconStatusEmoji }

extension StarGift.UniqueGift {
    struct Color { let loomSRGBHex: String }

    var file: TelegramMediaFile? { attributes.lazy.compactMap { if case let .model(_, file, _, _) = $0 { return file } else { return nil } }.first }

    var backdrop: [Color]? {
        attributes.lazy.compactMap { attribute in
            guard case let .backdrop(_, _, inner, outer, _, _, _) = attribute else { return nil }
            return [inner, outer].map { Color(loomSRGBHex: String(format: "#%06x", UInt32(bitPattern: $0) & 0xffffff)) }
        }.first
    }
}

extension TelegramMediaFile {
    var emojiReference: StickerPackReference? {
        attributes.lazy.compactMap { if case let .CustomEmoji(_, _, _, reference) = $0 { return reference } else { return nil } }.first
    }
}

final class ClientEmoji {
    typealias Insert = (_ text: String, _ file: TelegramMediaFile?) -> Void

    private static let previewLimit = 400
    private static let segments: Value = .list(EmojiOrderingTable.categories.enumerated().map { index, glyphs in
        ["id": .int(index + 1), "glyphs": .list(glyphs.split(separator: " ").map { .string(String($0)) })]
    })

    private let account: Account
    private let engine: TelegramEngine
    private let media: ClientMedia
    private let sample: Bool
    private let insert: Insert
    private let isSelf = ValuePromise(false, ignoreRepeated: true)
    private let isDark = ValuePromise(false, ignoreRepeated: true)
    private let records = EmojiesPackRecords()
    private var frame = EmojiesFrame()
    private var found = EmojiesFrame()
    private var search: EmojiSearchContext?
    private(set) var screen: Screen!

    init(_ app: ClientApp, account: Account, engine: TelegramEngine, media: ClientMedia, insert: @escaping Insert) throws {
        (self.account, self.engine, self.media, self.insert) = (account, engine, media, insert)
        sample = app.sample
        screen = try app.screen("entertainment.emojies", background: "clear", state: ["width": 350], libraries: { [weak self] libraries in self?.bind(libraries) })
        ClientGrid.watch(screen, field: "searchField")
        screen.draw { [weak self] name, canvas, rect in self?.draw(name, canvas, rect) ?? false }
    }

    func show(isSelf: Bool, isDark: Bool) {
        self.isSelf.set(isSelf)
        self.isDark.set(isDark)
    }

    private func bind(_ libraries: LoomLibraries) {
        func source<T>(_ name: String, _ make: @escaping ([Value]) -> Signal<T, NoError>, _ value: @escaping (T) -> Value) {
            libraries.implementSource(name) { arguments, _, emit in
                let disposable = (make(arguments) |> deliverOnMainQueue).start(next: { emit(value($0)) })
                return { disposable.dispose() }
            }
        }
        source("stickers.emojiWindow", { [weak self] _ in self?.window() ?? .complete() }) { [weak self] frame, fields in
            self?.frame = frame
            return fields
        }
        source("stickers.emojiKeywords", { [weak self] in self?.keywords($0.first?.asString ?? "") ?? .single(.null) }) { $0 }
        source("stickers.emojiFound", { [weak self] in self?.results($0) ?? .single(nil) }) { [weak self] result in
            guard let result else { return .null }
            self?.found = result.0
            return result.1
        }
        source("emojiPanel.mediaSelection", { _ in .single([]) }) { .list($0) }
        libraries.implementAction("emojiPanel.insertEmoji") { [weak self] arguments, _ in
            guard let self, let text = arguments.first?.asString, !text.isEmpty else { return }
            insert(text, nil)
            _ = saveUsedEmoji([text], postbox: account.postbox).startStandalone()
        }
        libraries.implementAction("emojiPanel.insertCustomEmoji") { [weak self] arguments, _ in
            guard let self, let item = arguments.first?.asString.flatMap(item), let file = file(item) else { return }
            insert(item.label.isEmpty ? "🙂" : item.label, file)
            _ = saveAnimatedUsedEmoji([item.fileId], postbox: account.postbox).startStandalone()
        }
        libraries.implementAction("stickers.setSkinTone") { [weak self] arguments, _ in
            func text(_ index: Int) -> String? { arguments.indices.contains(index) ? arguments[index].asString.flatMap { $0.isEmpty ? nil : $0 } : nil }
            guard let self, let emoji = text(0) else { return }
            _ = modifySkinEmoji(emoji, modifier: text(1), recentEmoji: text(2), postbox: account.postbox).startStandalone()
        }
        libraries.implementAction("stickers.forgetEmoji") { [weak self] arguments, _ in
            guard let self, let emoji = arguments.first?.asString else { return }
            _ = removeUsedEmoji(emoji, postbox: account.postbox).startStandalone()
        }
        libraries.implementAction("stickers.forgetAnimatedEmoji") { [weak self] arguments, _ in
            guard let self, let item = arguments.first?.asString.flatMap(item) else { return }
            _ = removeAnimatedUsedEmoji(item.fileId, postbox: account.postbox).startStandalone()
        }
        libraries.implementAction("stickers.moreEmoji") { [weak self] _, _ in self?.search?.loadMore() }
        libraries.implementAction("stickers.install") { [weak self] arguments, _ in
            for id in arguments.first?.asList ?? [] { self?.install(id.text) }
        }
    }

    private func item(_ key: String) -> EmojiesItem? { EmojiesItem.parseKey(key).flatMap { frame.items[$0] ?? found.items[$0] } }
    private func file(_ item: EmojiesItem) -> TelegramMediaFile? { item.attached?.file._parse() }
    private func pack(_ id: String) -> EmojiesPack? { frame.packs[id] ?? found.packs[id] }

    private func install(_ id: String) {
        guard let pack = pack(id) else { return }
        _ = (engine.stickers.loadedStickerPack(reference: .id(id: pack.info.id.id, accessHash: pack.info.accessHash), forceActualized: false)
            |> mapToSignal { result -> Signal<[StickerPackItem], NoError> in if case let .result(_, items, _) = result { return .single(items) } else { return .complete() } }
            |> take(1) |> mapToSignal { [engine] in engine.stickers.addStickerPackInteractively(info: pack.info, items: $0) }).startStandalone()
    }

    private func installed() -> Signal<[EmojiesPack], NoError> {
        let namespace = Namespaces.ItemCollection.CloudEmojiPacks, key = PostboxViewKey.itemCollectionInfos(namespaces: [namespace]), postbox = account.postbox
        return postbox.combinedView(keys: [key]) |> mapToSignal { view in
            let entries = (view.views[key] as? ItemCollectionInfosView)?.entriesByNamespace[namespace] ?? []
            return postbox.transaction { transaction in
                entries.compactMap { entry in
                    guard let info = entry.info as? StickerPackCollectionInfo else { return nil }
                    let items = transaction.getItemCollectionItems(collectionId: info.id).compactMap { $0 as? StickerPackItem }
                    return EmojiesPack(kind: .installed, info: info, items: items.map(EmojiesItem.init), first: items.first)
                }
            }
        }
    }

    private func window() -> Signal<(EmojiesFrame, Value), NoError> {
        let featured: Signal<[FeaturedStickerPackItem], NoError> = sample ? .single([]) : .single([]) |> then(account.viewTracker.featuredEmojiPacks())
        let categories: Signal<EmojiSearchCategories?, NoError> = sample ? .single(nil) : .single(nil) |> then(engine.stickers.emojiSearchCategories(kind: .emoji))
        let peer = engine.data.subscribe(TelegramEngine.EngineData.Item.Peer.Peer(id: account.peerId))
        return combineLatest(queue: .concurrentDefaultQueue(), installed(), featured, categories, recentUsedEmoji(postbox: account.postbox), peer, combineLatest(isSelf.get(), isDark.get()))
        |> map { [records] installed, featured, categories, recent, peer, host in
            var frame = EmojiesFrame()
            frame.ready = true
            let packs = installed + featured.map { EmojiesPack(kind: .featured, info: $0.info._parse(), items: $0.topItems.map(EmojiesItem.init), first: $0.topItems.first) }
            frame.add(packs)
            let premium = peer?.isPremium == true, known = Dictionary(packs.flatMap(\.items).map { ($0.fileId, $0) }, uniquingKeysWith: { first, _ in first })
            let recents = frame.list(recent.animated.compactMap { known[$0] })
            let (values, candidates) = records.update(packs)
            frame.candidates = candidates
            return (frame, [
                "ready": true, "mode": "emoji", "isPremium": .bool(premium), "userIsPremium": .bool(premium), "ignorePremium": false, "isSelfChat": .bool(host.0), "isGlass": true, "showsGlassSurface": false,
                "dark": .bool(host.1), "customTint": .null, "bottomInset": 56, "canDrag": false, "canSendLarge": false, "debugFocusFilter": false, "packs": .list(values), "previewBudget": 0,
                "categories": .list((categories?.groups ?? []).map { ["id": .string(String($0.id)), "title": .string($0.title), "identifiers": .list($0.identifiers.map(Value.string))] }),
                "messageEffects": .list([]), "segments": Self.segments, "recentEmoji": .list(recent.emojies.map(Value.string)),
                "skins": .list(recent.skinModifiers.map { ["base": .string($0.emoji), "modifier": .string($0.modifier)] }), "recentAnimated": recents,
                "topics": .list([]), "topicIcon": .null, "topReactions": .list([]), "recentReactions": .list([]), "reactions": .null, "statusDefaults": .list([]), "recentStatus": .list([]),
                "featuredStatus": .list([]), "statusSearch": .list([]), "gifts": .list([]), "expirationDate": .null, "timestamp": .int(Int(Date().timeIntervalSince1970)),
            ])
        }
    }

    private func keywords(_ query: String) -> Signal<Value, NoError> {
        guard !query.isEmpty else { return .single(.null) }
        let language = Platform.current.input.keyboardLocale
        let words: Signal<[EmojiKeywordItem], NoError> = sample ? .single([]) : engine.stickers.searchEmojiKeywords(inputLanguageCode: language, query: query, completeMatch: false)
        return words |> delay(0.15, queue: .mainQueue()) |> map { items in
            var seen = Set<String>()
            return ["query": .string(query), "values": .list(items.flatMap(\.emoticons).filter { seen.insert($0).inserted }.map(Value.string))]
        }
    }

    private func results(_ arguments: [Value]) -> Signal<(EmojiesFrame, Value)?, NoError> {
        func texts(_ index: Int) -> [String] { (arguments.indices.contains(index) ? arguments[index].asList : nil)?.compactMap(\.asString) ?? [] }
        let query = arguments.first?.asString ?? "", values = texts(1), tokens = Set(texts(2))
        guard !query.isEmpty || !values.isEmpty else { return .single(nil) }
        let candidates = frame.candidates
        let remote: Signal<([TelegramMediaFile], Bool)?, NoError>
        if sample || !(arguments.indices.contains(3) && arguments[3].isTruthy) {
            remote = .single(nil)
        } else {
            let context = engine.stickers.emojiSearchContext(query: query.isEmpty ? nil : query, emoticon: values, inputLanguageCode: query.isEmpty ? "" : Platform.current.input.keyboardLocale)
            search = context
            remote = context.state |> map { ($0.items, $0.isLoadingMore) }
        }
        return remote |> map { page in
            var next = EmojiesFrame()
            let local = candidates.compactMap { tokens.isDisjoint(with: $0.1) ? nil : EmojiesItem($0.0) }
            let fields: Value = ["query": .string(query), "values": .list(values.map(Value.string)), "loading": .bool(page?.1 ?? false), "more": .bool(page != nil),
                                 "items": next.files(page?.0 ?? []), "local": next.list(local), "infos": .list([]), "entries": .list([])]
            return (next, fields)
        }
    }

    private func draw(_ name: String, _ canvas: Canvas, _ rect: CGRect) -> Bool {
        let parts = name.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        let file: TelegramMediaFile?
        switch (parts[0], parts.count) {
        case ("emojiesFile", 3): file = item(parts[1]).flatMap(self.file)
        case ("emojiesTab", 4) where parts[1] == "fid": return media.custom(parts[2], canvas, rect, on: screen)
        case ("emojiesTab", 4): file = pack(parts[2]).flatMap { ($0.first ?? $0.items.first?.attached)?.file._parse() }
        case ("emojiesCat", 2): return media.custom(parts[1], canvas, rect, on: screen)
        default: return false
        }
        guard let file else { return true }
        media.teach(file)
        return media.custom(String(file.fileId.id), canvas, rect, on: screen)
    }
}
