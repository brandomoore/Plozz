#if canImport(SwiftUI)
import SwiftUI
import CoreModels
import CoreUI

#if os(iOS)
public struct SavedServerSignInActions: View {
    let accounts: [Account]
    let use: (Account) throws -> Void
    @State private var failed = false

    public init(accounts: [Account], use: @escaping (Account) throws -> Void) {
        self.accounts = accounts
        self.use = use
    }

    public var body: some View {
        if !accounts.isEmpty {
            choices
        }
    }

    private var choices: some View {
        VStack(spacing: PlozzTheme.Spacing.small) {
            if accounts.count <= 2 {
                ForEach(accounts) { account in
                    Button { select(account) } label: {
                        Label("Sign in as \(account.userName)", systemImage: "person.crop.circle")
                            .plozzPageActionLabel()
                    }
                    .plozzPageActionButton(role: .secondary)
                }
            } else {
                Menu {
                    ForEach(accounts) { account in
                        Button("Sign in as \(account.userName)") { select(account) }
                    }
                } label: {
                    Label("Saved Sign-ins", systemImage: "person.2")
                        .plozzPageActionLabel()
                }
                .plozzPageActionButton(role: .secondary)
            }
            if failed {
                InlineErrorMessage(Text("This saved sign-in is unavailable. Sign in again."))
                    .font(.callout)
            }
        }
    }

    private func select(_ account: Account) {
        do { try use(account) } catch { failed = true }
    }
}
#endif

/// Keep the fresh sign-in active while offering verified alternatives.
public struct SavedServerSignInChoices<Fresh: View>: View {
    let accounts: [Account]
    let use: (Account) throws -> Void
    let fresh: Fresh
    @State private var failed = false

    public init(
        accounts: [Account], use: @escaping (Account) throws -> Void, @ViewBuilder fresh: () -> Fresh
    ) {
        self.accounts = accounts
        self.use = use
        self.fresh = fresh()
    }

    public var body: some View {
        fresh.safeAreaInset(edge: .bottom, spacing: 0) {
            if !accounts.isEmpty {
                VStack(spacing: PlozzTheme.Spacing.small) {
                    if accounts.count <= 2 {
                        actions.buttonStyle(.bordered)
                    } else {
                        Menu("Saved Sign-ins") { actions }
                    }
                    if failed {
                        Text("This saved sign-in is unavailable. Sign in again.")
                            .font(.footnote)
                    }
                }
                .padding(.vertical, PlozzTheme.Spacing.small)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var actions: some View {
        ForEach(accounts) { account in
            Button("Sign in as \(account.userName)") {
                do { try use(account) } catch { failed = true }
            }
        }
    }
}
#endif
