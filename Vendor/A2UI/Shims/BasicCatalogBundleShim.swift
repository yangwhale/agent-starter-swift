import Foundation

extension Bundle {
    /// Provides the `Bundle.module` accessor expected by vendored BasicCatalog
    /// (`PluralizeFunction.swift`) without modifying official upstream sources.
    static var module: Bundle { .main }
}
