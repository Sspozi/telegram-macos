import Foundation
import LoomCore
import LoomTelegramAPI
import Postbox
import SwiftSignalKit
import TelegramCore

final class ClientPanelBackend: LoomAppDataBackend {
    let hub = LoomAppDataHub()
    private let engine: TelegramEngine
    private let backend: LoomAppDataAccountBackend

    init(_ engine: TelegramEngine, _ change: (inout LoomAppDataAccountHooks) -> Void) {
        var hooks = LoomAppDataAccountHooks(folderSharing: { LoomFolderSharingEngine($0) })
        change(&hooks)
        self.engine = engine
        backend = LoomAppDataAccountBackend(engine, hooks)
    }

    static func menu(_ libraries: LoomLibraries, _ app: ClientApp?, _ supported: Set<String>) {
        libraries.implementAction("ui.menu") { [weak app] arguments, call in
            let choices = (arguments.count > 1 ? arguments[1].asList ?? [] : []).filter { supported.contains($0.fields?["id"]?.asString ?? "") }
            if !choices.isEmpty { app?.choose(choices) { call.send(arguments.first?.asString ?? "", [$0]) } }
        }
    }

    static func value(_ json: Any?) -> Value {
        switch json {
        case let text as String: return .string(text)
        case let number as NSNumber: return number.doubleValue == number.doubleValue.rounded() ? .int(number.intValue) : .double(number.doubleValue)
        case let list as [Any]: return .list(list.map(value))
        default: return .null
        }
    }

    func observePremium(_ update: @escaping (Bool) -> Void) -> () -> Void {
        let disposable = (engine.data.subscribe(TelegramEngine.EngineData.Item.Peer.Peer(id: engine.account.peerId)) |> deliverOnMainQueue).start(next: { update($0?.isPremium == true) })
        return { disposable.dispose() }
    }

    func start(_ request: LoomReadRequest, _ emit: @escaping (LoomAppDataUpdate) -> Void) -> () -> Void {
        let values: AppDataSignal
        switch request.fields {
        case let .config(key): values = engine.data.subscribe(TelegramEngine.EngineData.Item.Configuration.App()) |> map { Self.value($0.data?[key]) } |> distinctUntilChanged |> map { LoomAppDataUpdate($0) }
        case let .animatedEmoji(emojis): values = backend.animatedEmoji(emojis)
        default: return {}
        }
        let disposable = (values |> deliverOnMainQueue).start(next: emit)
        return { disposable.dispose() }
    }

    func startScoped(_ request: LoomReadRequest, for call: LoomCall, _ emit: @escaping (LoomAppDataUpdate) -> Void) -> () -> Void {
        switch request.operation.handler {
        case .stickerBrowser: return backend.hooks.stickerBrowser(call)?.start(engine, request, emit) ?? {}
        case .gifs: return backend.gifSource(request, call, emit)
        default: return start(request, emit)
        }
    }

    func startScoped(_ request: LoomReadRequest, _ call: LoomCall, _ emit: @escaping (Value) -> Void) -> () -> Void { startScoped(request, for: call) { emit($0.value) } }

    func present(_ native: Any, for call: LoomCall) {}

    func setting(_ key: String) -> LoomAppSetting? { nil }

    func perform(_ request: LoomActionRequest, _ call: LoomCall) {
        switch request.fields {
        case .clearRecentStickers: let _ = engine.stickers.clearRecentlyUsedStickers().start()
        case .searchGifs, .cancelGifSearch, .setGifSaved: backend.performGif(request, call)
        default: backend.hooks.stickerBrowser(call)?.perform(engine, request, call)
        }
    }

    func write(_ request: LoomWriteRequest, _ call: LoomCall) {
        let packs = Namespaces.ItemCollection.CloudStickerPacks
        switch request.fields {
        case let .installSet(id):
            guard let added = backend.hooks.stickerBrowser(call)?.install(engine, id) else { return call.fail("pack") }
            backend.complete(call, added, value: Value.string)
        case let .removeStickerPack("stickers", id, archive):
            guard let id = Int64(id) else { return call.fail("invalid") }
            backend.complete(call, engine.stickers.removeStickerPackInteractively(id: ItemCollectionId(namespace: packs, id: id), option: archive == true ? .archive : .delete))
        case let .reorderStickerPacks("stickers", items):
            backend.complete(call, engine.loomReorderStickerPacks(namespace: packs, ids: items.compactMap { Int64($0.text) }))
        default: call.fail("unsupported")
        }
    }
}

extension TelegramEngine {
    func loomReadOrderedMedia(listId: Int32, limit: Int) -> Signal<[RecentMediaItem], NoError> {
        let key = PostboxViewKey.orderedItemList(id: listId)
        return account.postbox.combinedView(keys: [key]) |> map { views in
            ((views.views[key] as? OrderedItemListView)?.items ?? []).prefix(limit).compactMap { $0.contents.get(RecentMediaItem.self) }
        }
    }

    func loomReadSyncedFeaturedStickerPacks() -> Signal<[FeaturedStickerPackItem], NoError> { account.viewTracker.featuredStickerPacks() }

    func loomReorderStickerPacks(namespace: ItemCollectionId.Namespace, ids: [Int64]) -> Signal<Void, NoError> {
        account.postbox.transaction { transaction in
            let infos = transaction.getItemCollectionsInfos(namespace: namespace)
            let order = Dictionary(ids.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            let sorted = infos.enumerated().sorted { (order[$0.element.0.id] ?? ids.count + $0.offset) < (order[$1.element.0.id] ?? ids.count + $1.offset) }.map(\.element)
            guard sorted.map(\.0) != infos.map(\.0) else { return }
            addSynchronizeInstalledStickerPacksOperation(transaction: transaction, namespace: namespace, content: .sync, noDelay: false)
            transaction.replaceItemCollectionInfos(namespace: namespace, itemCollectionInfos: sorted)
        }
    }
}
