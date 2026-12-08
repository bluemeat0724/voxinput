import AppKit

@MainActor
enum InterfaceCopy {
    private final class Bindings {
        var properties: [String: (NSObject) -> Void] = [:]
    }

    private static let bindings = NSMapTable<NSObject, Bindings>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory
    )

    static func bind<Object: NSObject>(_ object: Object, _ property: String, _ apply: @escaping (Object) -> Void) {
        let values = bindings.object(forKey: object) ?? Bindings()
        values.properties[property] = { if let object = $0 as? Object { apply(object) } }
        bindings.setObject(values, forKey: object)
        apply(object)
    }

    static func set<Object: NSObject>(
        _ object: Object, _ property: String, _ text: InterfaceText, _ apply: @escaping (Object, String) -> Void
    ) {
        bind(object, property) { apply($0, text.string) }
    }

    static func refresh() {
        for case let object as NSObject in bindings.keyEnumerator().allObjects {
            guard let values = bindings.object(forKey: object) else { continue }
            for apply in values.properties.values { apply(object) }
        }
    }
}

extension NSButton {
    convenience init(localizedTitle: InterfaceText, target: AnyObject?, action: Selector?) {
        self.init(title: "", target: target, action: action)
        InterfaceCopy.set(self, "title", localizedTitle) { $0.title = $1 }
    }

    convenience init(localizedCheckbox: InterfaceText, target: AnyObject?, action: Selector?) {
        self.init(checkboxWithTitle: "", target: target, action: action)
        InterfaceCopy.set(self, "title", localizedCheckbox) { $0.title = $1 }
    }
}

extension NSMenuItem {
    @MainActor
    convenience init(localizedTitle: InterfaceText, action: Selector?, keyEquivalent: String) {
        self.init(title: "", action: action, keyEquivalent: keyEquivalent)
        InterfaceCopy.set(self, "title", localizedTitle) { $0.title = $1 }
    }
}

extension NSTextField {
    convenience init(localizedLabel: InterfaceText) {
        self.init(labelWithString: "")
        setText(localizedLabel)
    }

    convenience init(localizedWrappingLabel: InterfaceText) {
        self.init(wrappingLabelWithString: "")
        setText(localizedWrappingLabel)
    }

    func setText(_ text: InterfaceText) { InterfaceCopy.set(self, "stringValue", text) { $0.stringValue = $1 } }
}

extension NSView {
    func setLocalizedAccessibilityLabel(_ text: InterfaceText) {
        InterfaceCopy.bind(self, "accessibilityLabel") { $0.setAccessibilityLabel(text.string) }
    }

    func setLocalizedAccessibilityHelp(_ text: InterfaceText) {
        InterfaceCopy.bind(self, "accessibilityHelp") { $0.setAccessibilityHelp(text.string) }
    }
}

extension NSPopUpButton {
    @discardableResult
    func addLocalizedItem(_ title: InterfaceText) -> NSMenuItem {
        let item = NSMenuItem(localizedTitle: title, action: nil, keyEquivalent: "")
        menu?.addItem(item)
        return item
    }
}

extension NSSegmentedControl {
    convenience init(localizedLabels: [InterfaceText], target: AnyObject?, action: Selector?) {
        self.init(labels: localizedLabels.map(\.string), trackingMode: .selectOne, target: target, action: action)
        InterfaceCopy.bind(self, "labels") { control in
            for (index, label) in localizedLabels.enumerated() { control.setLabel(label.string, forSegment: index) }
        }
    }
}
