import CLoomHost
import Foundation
import LoomCore
import Postbox
import TelegramCore

final class ClientEntertainment {
    struct Actions {
        let insert: ClientEmoji.Insert
        let send: ClientStickers.Send
        let save: (TelegramMediaFile) -> Void
    }

    static let name = "entertainment"
    private static let tabs = ["emoji", "stickers", "gifs"]

    private let emoji: ClientEmoji
    private let stickers: ClientStickers
    private let gifs: ClientGifs
    private(set) var screen: Screen!

    init(_ app: ClientApp, account: Account, engine: TelegramEngine, media: ClientMedia, avatars: ClientAvatars, actions: Actions) throws {
        emoji = try ClientEmoji(app, account: account, engine: engine, media: media, insert: actions.insert)
        stickers = try ClientStickers(app, account: account, engine: engine, media: media, avatars: avatars, send: actions.send)
        gifs = try ClientGifs(app, engine: engine, media: media, save: actions.save) { actions.send($0, $1, nil) }
        screen = try app.screen("entertainment.panel", background: "clear", libraries: { _ in })
        screen.embedded = { [weak self] name in self?.page(String(name.dropFirst("entertainment.page:".count))) }
        screen.emitted = { [weak self] name, arguments in self?.handle(name, arguments) ?? false }
    }

    private func page(_ tab: String) -> Screen? {
        switch tab {
        case "emoji": return emoji.screen
        case "stickers": return stickers.screen
        case "gifs": return gifs.screen
        default: return nil
        }
    }

    private func handle(_ name: String, _ arguments: [Value]) -> Bool {
        let tab = arguments.first?.asString ?? ""
        switch name {
        case "show": if let index = Self.tabs.firstIndex(of: tab) { _ = screen.send("pick", [.int(index)]) }
        case "scrollUp": _ = page(tab)?.send("scrollup")
        case "selected", "paging", "attach", "sectionChrome", "showPages", "activate", "hidePages", "deactivate": break
        default: return false
        }
        return true
    }

    func escape() -> Bool {
        let index = screen.value("page").asInt ?? 0
        guard Self.tabs.indices.contains(index), let page = page(Self.tabs[index]), ["query", "category", "selectedCategory", "search"].contains(where: { !page.value($0).text.isEmpty }) else { return false }
        return page.send("closeSearch") || page.send("key", ["escape"])
    }

    private func dress(_ palette: Palette?) {
        guard let palette else { return }
        let ink = palette.ink(.token("background"), "background"), isDark = palette.isDark
        screen.show(["data": ["tabs": .list(Self.tabs.map(Value.string)), "backing": ["red": .double(ink.r), "green": .double(ink.g), "blue": .double(ink.b)], "overrideDark": .null, "dark": .bool(isDark)]])
    }

    func show(_ place: PeerAndThreadId, isSelf: Bool, palette: Palette?) {
        dress(palette)
        let isDark = palette?.isDark == true
        emoji.show(isSelf: isSelf, isDark: isDark)
        stickers.show(place)
        gifs.show(place.peerId)
    }

    func hide() {
        stickers.hide()
        gifs.hide()
    }
}
