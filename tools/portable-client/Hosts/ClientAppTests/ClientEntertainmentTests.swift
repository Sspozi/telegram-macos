@testable import ClientApp
import ClientTestSupport
import Foundation
import LoomCore
import Postbox
import SwiftSignalKit
import TelegramCore
import XCTest

final class ClientEntertainmentTests: XCTestCase {
    private func open(_ tab: String) throws -> SampleApp {
        let sample = try SampleApp(self, opensSettings: false)
        try sample.chat("Design Review")
        try sample.settle("history") { sample.history != nil }
        try sample.tap("entertainment")
        try sample.settle("panel") { sample.app.window?.value("panel").isTruthy == true && sample.panel(tab) != nil }
        _ = sample.app.screens[ClientEntertainment.name]?.emitted?("show", [.string(tab)])
        sample.draw(10)
        return sample
    }

    private func sent(_ sample: SampleApp) throws -> TelegramMediaFile {
        let peer = try XCTUnwrap(sample.history?.peerId)
        let message = first(sample.account.postbox.aroundMessageHistoryViewForLocation(.peer(peerId: peer, threadId: nil), anchor: .upperBound, ignoreMessagesInTimestampRange: nil, ignoreMessageIds: Set(), count: 5, fixedCombinedReadStates: nil, topTaggedMessageIdNamespaces: Set(), tag: nil, appendMessagesFromTheSameGroup: false, namespaces: .all, orderStatistics: []), where: { $0.0.entries.last?.message.flags.contains(.Unsent) == true || $0.0.entries.last?.message.flags.contains(.Failed) == true })?.0.entries.last?.message
        return try XCTUnwrap(message?.media.first as? TelegramMediaFile)
    }

    private func isOpen(_ sample: SampleApp) -> Bool { sample.app.window?.value("panel").isTruthy == true }

    func testTypingInTheEmojiSearchStaysThere() throws {
        let sample = try open("emoji")
        try sample.tap("searchField", tab: "emoji")
        for letter in ["s", "m", "i"] {
            sample.type(letter)
            sample.draw(3)
        }
        XCTAssertEqual(sample.panel("emoji")?.value("query"), "smi")
        XCTAssertEqual(sample.app.window?.value("draft"), "")
    }

    func testAStickerIsSentAndClosesThePanel() throws {
        let sample = try open("stickers")
        try sample.tap("cell.pack.0_21.21001", tab: "stickers")
        try sample.settle("closed panel") { !isOpen(sample) }
        XCTAssertEqual(try sent(sample).fileId.id, 21001)
    }

    func testATabScrollsToItsPack() throws {
        let sample = try open("stickers")
        try sample.tap("tab.pack.0_23", tab: "stickers")
        try sample.settle("the pack") { sample.panel("stickers")?.value("topSection").asString == "pack.0_23" || sample.panel("stickers")?.value("selected") == "pack.0_23" }
        sample.draw(20)
        XCTAssertGreaterThan(sample.panel("stickers")?.value("offset").asDouble ?? 0, 300)
        XCTAssertNoThrow(try sample.tap("cell.pack.0_23.23000", tab: "stickers"))
    }

    func testStickersAreFoundByPackAndEscapeLeavesTheSearchFirst() throws {
        let sample = try open("stickers")
        try sample.tap("search", tab: "stickers")
        sample.type("gems")
        try sample.settle("the pack") { (sample.panel("stickers")?.value("search").fields?["found"]?.asList?.count ?? 0) == 1 }
        _ = sample.app.window?.emitted?("panelEscape", [])
        sample.draw(3)
        XCTAssertEqual(sample.panel("stickers")?.value("query"), "")
        XCTAssertTrue(isOpen(sample))
        _ = sample.app.window?.emitted?("panelEscape", [])
        try sample.settle("closed panel") { !isOpen(sample) }
    }

    func testAStickerBecomesAFavorite() throws {
        let sample = try open("stickers")
        try sample.tap("cell.pack.0_21.21004", tab: "stickers", button: 1)
        try sample.pick("Add to Favorites")
        try sample.settle("the note") { sample.dialog == "Sticker Added to Favorites" }
    }

    func testAGifIsSentWithoutSound() throws {
        let sample = try open("gifs")
        let id = try XCTUnwrap(sample.panel("gifs")?.value("saved").fields?["items"]?.asList?.first?.fields?["id"]?.asString)
        try sample.tap(id, tab: "gifs", button: 1)
        try sample.pick("Send Without Sound")
        try sample.settle("closed panel") { !isOpen(sample) }
        XCTAssertTrue(try sent(sample).isAnimated)
    }

    func testPackKeysAreReadBack() {
        XCTAssertEqual(ClientStickers.collection("0_21"), ItemCollectionId(namespace: 0, id: 21))
        XCTAssertNil(ClientStickers.collection("21"))
        XCTAssertEqual(ClientPanelBackend.value(["😀", 5, 1.5] as [Any]), ["😀", 5, 1.5])
        XCTAssertEqual(ClientPanelBackend.value(nil), .null)
    }
}
