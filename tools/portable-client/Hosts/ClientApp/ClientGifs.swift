import CLoomHost
import Foundation
import LoomCore
import LoomTelegramAPI
import Postbox
import SwiftSignalKit
import TelegramCore

final class ClientGifs {
    typealias Send = (_ file: TelegramMediaFile, _ silent: Bool) -> Void

    private static let prefix = "gif:"
    private static let sticker = "gifs-emoji:"
    private static let supported: Set<String> = ["remove", "save", "silent", "saveAs"]

    private let media: ClientMedia
    private let send: Send
    private let save: (TelegramMediaFile) -> Void
    private let grid = ClientGrid()
    private var place = PeerId(0)
    private var feeds: [String: [String: TelegramMediaFile]] = [:]
    private var requests: [String: Disposable] = [:]
    private var pinned: (id: String, file: TelegramMediaFile)?
    private var ban: (Int32, Bool)?
    private let watching = MetaDisposable()
    private let engine: TelegramEngine
    private(set) var screen: Screen!

    init(_ app: ClientApp, engine: TelegramEngine, media: ClientMedia, save: @escaping (TelegramMediaFile) -> Void, send: @escaping Send) throws {
        (self.engine, self.media, self.save, self.send) = (engine, media, save, send)
        let backend = ClientPanelBackend(engine) { [weak self] hooks in
            hooks.stickerName = { file in
                media.teach(file)
                return Self.sticker + String(file.fileId.id)
            }
            hooks.gifMedia = { _ in self?.binding }
        }
        screen = try app.screen("entertainment.gifs", background: "clear", state: ["bottomInset": 56, "width": 350], backend: { _ in backend }, libraries: { [weak app] in ClientPanelBackend.menu($0, app, Self.supported) })
        grid.attach(screen)
        grid.ended = { [weak self] in _ = self?.screen.send("scrollEnd") }
        screen.emitted = { [weak self] in self?.handle($0, $1) ?? false }
        screen.draw { [weak self] name, canvas, rect in self?.draw(name, canvas, rect) ?? false }
        _ = screen.send("appear")
    }

    deinit {
        watching.dispose()
        requests.values.forEach { $0.dispose() }
    }

    func show(_ place: PeerId) {
        self.place = place
        watching.set((engine.data.subscribe(TelegramEngine.EngineData.Item.Peer.Peer(id: place)) |> deliverOnMainQueue).start(next: { [weak self] peer in
            let peer = peer?._asPeer(), isBanned = (peer as? TelegramGroup)?.hasBannedPermission(.banSendGifs) == true
            self?.ban = (peer as? TelegramChannel)?.hasBannedPermission(.banSendGifs) ?? (isBanned ? (0, false) : nil)
            _ = self?.screen.send("chatUpdated")
        }))
        _ = screen.send("willAppear")
    }

    func hide() { _ = screen.send("willDisappear") }

    private var binding: LoomAppDataAccountHooks.GifMedia {
        (file: { [weak self] in self?.file($0) }, bind: { [weak self] key, files, replaces in
            guard let self else { return }
            feeds[key] = replaces ? files : feeds[key, default: [:]].merging(files) { $1 }
        }, request: { [weak self] key, task in
            guard let self else { return }
            for (name, old) in requests where key.isEmpty || name == key {
                old.dispose()
                requests[name] = nil
            }
            if let task { requests[key] = task } else { feeds[key] = nil }
        }, restriction: { [weak self] in self?.ban })
    }

    private func file(_ id: String) -> TelegramMediaFile? { feeds.values.lazy.compactMap { $0[id] }.first ?? (pinned?.id == id ? pinned?.file : nil) }

    private func handle(_ name: String, _ arguments: [Value]) -> Bool {
        let id = arguments.first?.text ?? ""
        switch name {
        case "retainMedia":
            let kept = Set(arguments.first?.asList?.map(\.text) ?? [])
            feeds = feeds.filter { kept.contains($0.key) }
        case "pinMenu": pinned = file(id).map { (id, $0) }
        case "scrollToTop": grid.scrollToTop()
        case "sendMedia":
            let file = file(id)
            if let file { send(file, arguments.count > 1 && arguments[1].isTruthy) }
            _ = screen.send("sent", [.bool(file != nil)])
        case "saveAs": if let file = file(id) { save(file) }
        case "visibility", "closePicker", "captionMedia", "peek", "dragMedia": break
        default: return false
        }
        return true
    }

    private func draw(_ name: String, _ canvas: Canvas, _ rect: CGRect) -> Bool {
        if name.hasPrefix(Self.sticker) { return media.custom(String(name.dropFirst(Self.sticker.count).prefix { $0 != ":" }), canvas, rect, on: screen) }
        guard name.hasPrefix(Self.prefix) else { return false }
        if file(String(name.dropFirst(Self.prefix.count))).map({ media.tile($0, canvas, rect) }) != true { canvas.fill(rect, screen.ink("surface")) }
        return true
    }
}
