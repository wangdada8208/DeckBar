#if os(macOS)
import Observation
#endif

@MainActor
#if os(macOS)
@Observable
#endif
public final class DisplayPresentation: Identifiable {
    public nonisolated let id: DisplayID
    public private(set) var item: DisplayItem

    public init(_ item: DisplayItem) {
        id = item.id
        self.item = item
    }

    public func apply(_ item: DisplayItem) {
        if self.item != item { self.item = item }
    }
}

@MainActor
#if os(macOS)
@Observable
#endif
public final class DisplayPresentationList {
    public private(set) var cards: [DisplayPresentation] = []

    public init() {}

    public func apply(_ displays: [DisplayItem]) {
        let existing = Dictionary(uniqueKeysWithValues: cards.map { ($0.id, $0) })
        let updated = displays.map { display in
            let card = existing[display.id] ?? DisplayPresentation(display)
            card.apply(display)
            return card
        }
        if updated.map(\.id) != cards.map(\.id) { cards = updated }
    }
}

@MainActor
#if os(macOS)
@Observable
#endif
public final class MenuBarTitle {
    public private(set) var text = ""

    public init() {}

    @discardableResult
    public func apply(_ text: String) -> Bool {
        guard self.text != text else { return false }
        self.text = text
        return true
    }
}
