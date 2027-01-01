import Foundation

enum L10n {
    static func string(_ key: String, _ arguments: CVarArg...) -> String {
        let value = Bundle.module.localizedString(forKey: key, value: nil, table: nil)
        return arguments.isEmpty ? value : String(format: value, arguments: arguments)
    }
}
