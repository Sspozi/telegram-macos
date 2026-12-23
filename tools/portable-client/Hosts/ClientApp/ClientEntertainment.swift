import CLoomHost
import Foundation
import LoomCore
import Postbox
import TelegramCore

final class ClientEntertainment {
    static let name = "entertainment"

    private let emoji: ClientEmoji
    private(set) var screen: Screen!

    init(_ app: ClientApp, account: Account, engine: TelegramEngine, media: ClientMedia, insert: @escaping ClientEmoji.Insert) throws {
        emoji = try ClientEmoji(app, account: account, engine: engine, media: media, insert: insert)
        screen = try app.screen("entertainment.panel", background: "clear", state: ["data": ["tabs": ["emoji"], "backing": .null, "overrideDark": .null, "dark": false]], libraries: { _ in })
        screen.embedded = { [weak self] in $0 == "entertainment.page:emoji" ? self?.emoji.screen : nil }
        screen.emitted = { [weak self] name, arguments in
            guard name == "scrollUp" else { return false }
            _ = self?.emoji.screen.send("scrollup")
            return true
        }
    }

    func show(isSelf: Bool, isDark: Bool) { emoji.show(isSelf: isSelf, isDark: isDark) }
}
