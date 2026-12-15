import SwiftUI

extension EnvironmentValues {
    /// The time views show instead of the clock's. Snapshot tests pin it; nil, the default, follows the clock.
    @Entry public var fixedNow: Date?
}

extension Date {
    /// "in 2 hours", "yesterday": the same as `.relative(presentation: .named)`, but relative to `now`
    /// instead of the clock.
    public func relative(to now: Date) -> String {
        now.formatted(Date.AnchoredRelativeFormatStyle(anchor: self, presentation: .named))
    }
}
