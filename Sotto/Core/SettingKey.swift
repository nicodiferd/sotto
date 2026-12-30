import SwiftUI

/// A setting that lives next to the code that uses it:
///
///     extension SettingKey where Value == Double {
///         static let pause = SettingKey("hearing.pause", 0.4)
///     }
///     settings[.pause] = 0.6
///
/// The name starts with the lane, and is never reused for something else.
/// A saved value that no longer decodes reads as the default.
struct SettingKey<Value: Codable> {
    let name: String
    let defaultValue: Value

    init(_ name: String, _ defaultValue: Value) {
        self.name = name
        self.defaultValue = defaultValue
    }

    /// The name it is stored under.
    var stored: String { "value." + name }
}

extension AppSettings {
    /// Published: a view that observes the settings follows every change.
    subscript<Value>(key: SettingKey<Value>) -> Value {
        get {
            if let known = values[key.stored] as? Value { return known }
            let saved = defaults.data(forKey: key.stored).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
            let value = saved ?? key.defaultValue
            values[key.stored] = value
            return value
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            objectWillChange.send()
            values[key.stored] = newValue
            defaults.set(data, forKey: key.stored)
            onChange?(key.stored)
        }
    }

    func binding<Value>(_ key: SettingKey<Value>) -> Binding<Value> {
        Binding(get: { self[key] }, set: { self[key] = $0 })
    }

    /// Back to the default, also when the default changes in a later version.
    func reset<Value>(_ key: SettingKey<Value>) {
        objectWillChange.send()
        values[key.stored] = nil
        defaults.removeObject(forKey: key.stored)
        onChange?(key.stored)
    }
}
