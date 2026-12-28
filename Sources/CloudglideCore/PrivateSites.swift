import Foundation

/// Banks and password managers in a browser. No picture is taken of them and nothing on them is touched.
/// The same list as the extension's `lib/sites.js`. A test compares the two.
public enum PrivateSites {
    public static let hosts: Set<String> = [
        "1password.com", "1password.ca", "1password.eu", "bitwarden.com", "bitwarden.eu", "lastpass.com", "dashlane.com", "keepersecurity.com", "keepersecurity.eu",
        "nordpass.com", "pass.proton.me", "roboform.com", "passwords.google.com", "vault.zoho.com",
        "chase.com", "bankofamerica.com", "wellsfargo.com", "citi.com", "citibank.com", "capitalone.com", "usbank.com", "pnc.com", "schwab.com", "fidelity.com", "vanguard.com",
        "americanexpress.com", "discover.com", "ally.com", "sofi.com", "chime.com", "paypal.com", "venmo.com", "wise.com", "revolut.com", "monzo.com", "barclays.co.uk",
        "hsbc.com", "hsbc.co.uk", "lloydsbank.com", "natwest.com", "santander.co.uk", "coinbase.com", "kraken.com",
        "n26.com", "ing.nl", "ing.de", "ing.com", "ing.es", "ing.it", "ing.be", "ing.pl", "bbva.es", "bbva.com", "bbva.mx", "santander.com", "santander.es",
        "santander.com.mx", "santander.com.br", "banamex.com", "banorte.com", "hsbc.com.mx", "itau.com.br", "bradesco.com.br", "nubank.com.br",
        "bnpparibas.com", "mabanque.bnpparibas", "societegenerale.fr", "credit-agricole.fr", "creditmutuel.fr", "boursorama.com", "lcl.fr", "cic.fr",
        "dkb.de", "comdirect.de", "consorsbank.de", "traderepublic.com", "intesasanpaolo.com", "unicredit.it", "unicredit.de", "fineco.it",
        "abnamro.nl", "bunq.com", "asnbank.nl", "kbc.be", "belfius.be", "ubs.com", "postfinance.ch", "nordea.com", "nordea.se", "nordea.dk", "nordea.fi", "seb.se",
        "handelsbanken.se", "dnb.no", "barclays.com", "barclaycard.co.uk", "halifax-online.co.uk", "nationwide.co.uk", "starlingbank.com", "rbs.co.uk", "tsb.co.uk",
        "rbc.com", "rbcroyalbank.com", "td.com", "bmo.com", "cibc.com", "commbank.com.au", "westpac.com.au", "anz.com", "nab.com.au",
        "truist.com", "regions.com", "key.com", "navyfederal.org", "usaa.com", "robinhood.com", "etrade.com", "interactivebrokers.com",
        "morganstanley.com", "binance.com", "crypto.com", "cash.app", "klarna.com", "skrill.com", "payoneer.com",
    ]

    private static let bankName = #"(^|-)bank(ing)?(-|$)|bank(ing)?$|^bankof|^banc(o|a)|banc(o|a)$|banque|sparkasse|raiffeisen|creditunion|bancaire"#
    private static let notABank = #"(food|power|data|blood|seed|eye|milk|time|image|clip|question|test|word|world|river|west|out|bur|song|piggy|gene|bio|job|idea|tool)-?bank$|^bancor$|^bancal"#

    public static func isPrivate(host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count > 1 else { return false }
        if (0..<(parts.count - 1)).contains(where: { hosts.contains(parts[$0...].joined(separator: ".")) }) { return true }
        return parts.contains { $0.range(of: bankName, options: .regularExpression) != nil && $0.range(of: notABank, options: .regularExpression) == nil }
    }

    /// `address` as a browser shows it, so it may come without "https://". Search words are not an address.
    public static func isPrivate(address: String) -> Bool { host(in: address).map(isPrivate(host:)) ?? false }

    public static func host(in address: String) -> String? {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(where: \.isWhitespace) else { return nil }
        guard let host = URL(string: text.contains("://") ? text : "https://" + text)?.host?.lowercased(), host.contains(".") else { return nil }
        return host
    }

    /// Password managers and the Mac's own password windows, by id or by name, so that a renamed copy counts too.
    /// From Freefall (`FreefallCore/PasswordManagers.swift`, MIT).
    public static func isVault(bundleID: String, app: String, window: String = "") -> Bool {
        let policy = SafetyPolicy()
        if !bundleID.isEmpty, policy.forbiddenBundleIDs.contains(where: { $0.caseInsensitiveCompare(bundleID) == .orderedSame }) { return true }
        func plain(_ text: String) -> String { String(text.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
        if bundleID == "com.apple.systempreferences", plain(window) == "passwords" { return true }
        let name = plain(app)
        return name == "passwords" || ["1password", "bitwarden", "keepassxc", "keepass", "dashlane", "lastpass", "protonpass", "keychainaccess", "nordpass", "enpass", "strongbox"].contains { name.hasPrefix($0) }
    }
}
