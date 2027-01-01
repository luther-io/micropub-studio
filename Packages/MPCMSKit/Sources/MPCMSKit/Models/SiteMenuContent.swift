import SwiftUI

public struct SiteMenuContent: View {
    let accounts: [Account]
    let selected: SiteID?
    let select: (SiteID) -> Void

    public init(accounts: [Account], selected: SiteID?, select: @escaping (SiteID) -> Void) {
        self.accounts = accounts
        self.selected = selected
        self.select = select
    }

    public var body: some View {
        ForEach(accounts) { account in
            if !account.sites.isEmpty {
                Section(account.serverName) {
                    ForEach(account.sites) { site in
                        Button {
                            select(site.id)
                        } label: {
                            Label(site.label, systemImage: selected == site.id ? "checkmark" : "globe")
                        }
                    }
                }
            }
        }
    }
}
