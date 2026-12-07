import Foundation

/// Lightweight bundle localization helper compatible with pure `swiftc` builds
/// (reads `en.lproj` / `ko.lproj` `Localizable.strings` inside `Melisma.app/Contents/Resources`).
@inline(__always)
func L(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: nil, table: nil)
}
