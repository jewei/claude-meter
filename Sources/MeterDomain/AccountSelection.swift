/// Chooses the account that owns the menu bar, the hero, and the first card.
public enum AccountSelection {
    /// An exact pin wins and never falls back to another account: a missing pinned account
    /// gives nil. Without a pin, the observed account nearest its limit wins. Ties keep input
    /// order, and an account with only unknown windows ranks below a known 0%.
    ///
    /// Pass accounts resolved at the render time (``AccountUsage/resolved(at:isStale:)``), so
    /// an expired window ranks by its reset value.
    public static func primary(in accounts: [AccountUsage], pinned: AccountID?) -> AccountUsage? {
        if let pinned {
            return accounts.first { $0.hasObservation && $0.id == pinned }
        }
        var selected: AccountUsage?
        var leaderPressure = -Double.infinity
        for account in accounts where account.hasObservation {
            let p = account.pressure
            if selected != nil && p <= leaderPressure { continue }
            selected = account
            leaderPressure = p
        }
        return selected
    }
}
