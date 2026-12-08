import Foundation

enum InterfaceLanguage: String, CaseIterable {
    case system
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    private static let key = "interfaceLanguage"
    @TaskLocal static var override: Self?

    static func load(from preferences: UserDefaults) -> Self {
        preferences.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .system
    }

    func save(in preferences: UserDefaults) {
        preferences.set(rawValue, forKey: Self.key)
    }

    func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> Self {
        guard self == .system else { return self }
        let primary = preferredLanguages.first?.split(separator: "-").first
        return primary?.lowercased() == "en" ? .english : .simplifiedChinese
    }

    static var current: Self { override ?? load(from: .standard).resolved() }

    var name: InterfaceText {
        switch self {
        case .system: "跟随系统"
        case .simplifiedChinese: .verbatim("简体中文")
        case .english: .verbatim("English")
        }
    }

    static func selfCheck() throws {
        let suite = "VoxInput.InterfaceLanguage.\(UUID().uuidString)"
        guard let preferences = UserDefaults(suiteName: suite) else {
            throw AudioInputError("Could not create a language preference fixture.")
        }
        defer { preferences.removePersistentDomain(forName: suite) }
        guard load(from: preferences) == .system,
              load(from: preferences).resolved(preferredLanguages: ["en-GB", "zh-Hans"]) == .english,
              load(from: preferences).resolved(preferredLanguages: ["ja", "en"]) == .simplifiedChinese else {
            throw AudioInputError("A missing language preference must use the primary macOS language.")
        }
        Self.english.save(in: preferences)
        guard let reopened = UserDefaults(suiteName: suite),
              load(from: reopened).resolved(preferredLanguages: ["zh-Hans"]) == .english else {
            throw AudioInputError("The explicit interface language did not persist.")
        }
        Self.system.save(in: preferences)
        guard load(from: reopened).resolved(preferredLanguages: ["zh-Hans"]) == .simplifiedChinese else {
            throw AudioInputError("Returning to the system language did not clear the override.")
        }

        let error = AudioInputError("请在系统设置中允许 VoxInput 访问麦克风。", reason: .microphone)
        let notice = FeedbackState.errorTitle(for: error.reason)
        let progress: InterfaceText = "正在下载 \("SenseVoice")… \(50)% · \("1 MB")/s"
        guard notice.string(in: .english) == "Microphone Access Required",
              notice.string(in: .simplifiedChinese) == "需要麦克风权限",
              progress.string(in: .english) == "Downloading SenseVoice… 50% · 1 MB/s",
              progress.string(in: .simplifiedChinese) == "正在下载 SenseVoice… 50% · 1 MB/s",
              Configuration.Source.payAsYouGo.titleText.string(in: .english) == "Qwen · Pay as You Go" else {
            throw AudioInputError("The same feedback and errors must render in either interface language.")
        }
    }
}

enum InterfaceText: ExpressibleByStringInterpolation, Equatable, Sendable {
    case resource(LocalizedStringResource)
    case verbatim(String)

    static let bundle = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main : Bundle.module

    init(stringLiteral value: String) {
        self.init(String.LocalizationValue(stringLiteral: value))
    }

    init(stringInterpolation: StringInterpolation) {
        self.init(String.LocalizationValue(stringInterpolation: stringInterpolation.value))
    }

    private init(_ value: String.LocalizationValue) {
        self = .resource(LocalizedStringResource(value, bundle: .atURL(Self.bundle.bundleURL)))
    }

    init(error: any Error) {
        self = (error as? AudioInputError)?.text
            ?? (error as? DictionaryEntry.ValidationError)?.text
            ?? .verbatim(error.localizedDescription)
    }

    func string(in language: InterfaceLanguage) -> String {
        switch self {
        case .resource(var resource):
            resource.locale = Locale(identifier: language.resolved().rawValue)
            return String(localized: resource)
        case .verbatim(let text):
            return text
        }
    }

    var string: String { string(in: .current) }

    static func lines(_ messages: [Self]) -> Self {
        guard let first = messages.first else { return .verbatim("") }
        return messages.dropFirst().reduce(first) { "\($0)\n\($1)" }
    }

    struct StringInterpolation: StringInterpolationProtocol {
        fileprivate var value: String.LocalizationValue.StringInterpolation

        init(literalCapacity: Int, interpolationCount: Int) {
            value = .init(literalCapacity: literalCapacity, interpolationCount: interpolationCount)
        }

        mutating func appendLiteral(_ literal: String) { value.appendLiteral(literal) }

        mutating func appendInterpolation<T>(_ argument: T) {
            value.appendInterpolation(String(describing: argument))
        }

        mutating func appendInterpolation(_ text: InterfaceText) {
            switch text {
            case .resource(let resource): value.appendInterpolation(resource)
            case .verbatim(let string): value.appendInterpolation(string)
            }
        }
    }
}

func localized(_ text: InterfaceText) -> String { text.string }
