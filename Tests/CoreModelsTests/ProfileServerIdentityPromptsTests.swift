import CoreModels
import Foundation
import Testing

@Suite("Server identity prompts")
struct ProfileServerIdentityPromptsTests {
    private func makeProfile() -> Profile {
        Profile(name: "Kid")
    }

    @Test("Enabling a Plex server with no binding asks who you are")
    func asksForPlex() {
        #expect(
            ProfileServerIdentityPolicy.shouldAsk(provider: .plex, hasExistingBinding: false)
        )
    }

    @Test("Non-Plex servers have no identity to choose, so nothing is asked")
    func skipsNonPlex() {
        for provider in [ProviderKind.jellyfin, .emby, .mediaShare] {
            #expect(
                ProfileServerIdentityPolicy.shouldAsk(
                    provider: provider,
                    hasExistingBinding: false
                ) == false
            )
        }
    }

    @Test("A profile that already picked a user isn't asked again")
    func skipsWhenAlreadyBound() {
        #expect(
            ProfileServerIdentityPolicy.shouldAsk(provider: .plex, hasExistingBinding: true)
                == false
        )
    }

    @Test("A fresh profile owes nothing")
    func nothingPendingByDefault() {
        let profile = makeProfile()
        #expect(profile.pendingIdentityAccountIDs.isEmpty)
        #expect(profile.pendingIdentityAccountIDs.isEmpty)
    }

    @Test("An unanswered question defers the watchlist import")
    func pendingQuestionGatesImport() {
        var profile = makeProfile()
        let noted = profile.noteAccountAwaitingIdentity("a1")
        #expect(noted)
        #expect(profile.pendingIdentityAccountIDs == ["a1"])
    }

    @Test("Noting the same account twice changes nothing")
    func noteIsIdempotent() {
        var profile = makeProfile()
        let first = profile.noteAccountAwaitingIdentity("a1")
        let second = profile.noteAccountAwaitingIdentity("a1")
        #expect(first)
        #expect(second == false)
        #expect(profile.pendingIdentityAccountIDs == ["a1"])
    }

    @Test("Questions are asked in a stable order across launches")
    func stableOrder() {
        var profile = makeProfile()
        profile.noteAccountAwaitingIdentity("b")
        profile.noteAccountAwaitingIdentity("a")
        #expect(profile.pendingIdentityAccountIDs == ["a", "b"])
    }

    @Test("Answering clears the question and moves to the next server")
    func resolvesInOrder() {
        var profile = makeProfile()
        profile.noteAccountAwaitingIdentity("b")
        profile.noteAccountAwaitingIdentity("a")
        let resolvedA = profile.resolveAccountAwaitingIdentity("a")
        #expect(resolvedA)
        #expect(profile.pendingIdentityAccountIDs == ["b"])
        let resolvedB = profile.resolveAccountAwaitingIdentity("b")
        #expect(resolvedB)
        #expect(profile.pendingIdentityAccountIDs.isEmpty)
    }

    @Test("The last answer clears to absence, not an empty array")
    func clearsToAbsence() {
        var profile = makeProfile()
        profile.noteAccountAwaitingIdentity("a1")
        profile.resolveAccountAwaitingIdentity("a1")
        #expect(profile.accountsAwaitingIdentity == nil)
    }

    @Test("Resolving something that was never asked changes nothing")
    func resolveUnknownIsNoOp() {
        var profile = makeProfile()
        let resolved = profile.resolveAccountAwaitingIdentity("nope")
        #expect(resolved == false)
        #expect(profile.accountsAwaitingIdentity == nil)
    }

    @Test("The question survives an encode/decode round trip")
    func survivesPersistence() throws {
        var profile = makeProfile()
        profile.noteAccountAwaitingIdentity("a1")
        let data = try JSONEncoder().encode(profile)
        let decoded = try JSONDecoder().decode(Profile.self, from: data)
        #expect(decoded.pendingIdentityAccountIDs == ["a1"])
    }
}

@MainActor
@Suite("Actionable identity questions")
struct ActionableIdentityQuestionsTests {
    private func makeModel() -> ProfilesModel {
        let defaults = UserDefaults(
            suiteName: "ActionableIdentityTests.\(UUID().uuidString)"
        )!
        return ProfilesModel(store: ProfileStore(defaults: defaults))
    }

    private func profileAwaiting(_ accountIDs: [String], in model: ProfilesModel) -> String {
        var profile = model.add(name: "Kid")
        for id in accountIDs { profile.noteAccountAwaitingIdentity(id) }
        model.update(profile)
        return profile.id
    }

    @Test("A recorded question about a locally present Plex server is actionable")
    func presentPlexAccountIsActionable() {
        let model = makeModel()
        let id = profileAwaiting(["a1"], in: model)
        #expect(
            model.actionableIdentityAccountIDs(forProfile: id, importAccountIDs: ["a1"])
                == ["a1"]
        )
    }

    @Test("A question about a server that isn't signed in here gates nothing")
    func absentAccountIsNotActionable() {
        let model = makeModel()
        let id = profileAwaiting(["a1"], in: model)
        #expect(
            model.actionableIdentityAccountIDs(forProfile: id, importAccountIDs: []).isEmpty
        )
    }

    @Test("An id that turns out not to be Plex gates nothing")
    func nonPlexIsNotActionable() {
        let model = makeModel()
        let id = profileAwaiting(["a1"], in: model)
        #expect(
            model.actionableIdentityAccountIDs(forProfile: id, importAccountIDs: ["b2"])
                .isEmpty
        )
    }

    @Test("A server the import won't read from gates nothing")
    func inactiveAccountIsNotActionable() {
        let model = makeModel()
        let id = profileAwaiting(["a1", "a2"], in: model)
        #expect(
            model.actionableIdentityAccountIDs(forProfile: id, importAccountIDs: ["a2"])
                == ["a2"]
        )
    }

    @Test("Whatever the import will read from is what gets gated")
    func gateFollowsTheImport() {
        let model = makeModel()
        let id = profileAwaiting(["a1"], in: model)
        model.setActiveAccountIDs([], for: id)
        #expect(
            model.actionableIdentityAccountIDs(forProfile: id, importAccountIDs: ["a1"])
                == ["a1"]
        )
    }

    @Test("The gate and the prompt agree on which question comes first")
    func gateAndPromptAgree() {
        let model = makeModel()
        let id = profileAwaiting(["absent", "present"], in: model)
        let actionable = model.actionableIdentityAccountIDs(
            forProfile: id,
            importAccountIDs: ["present"]
        )
        #expect(actionable == ["present"])
        #expect(actionable.first == "present")
    }

    @Test("Backing out of the question declines it rather than consenting")
    func decliningIsNotConsent() {
        var profile = Profile(name: "Kid")
        profile.noteAccountAwaitingIdentity("a1")

        let declined = profile.declineAccountWatchlist("a1")
        #expect(declined)

        #expect(profile.pendingIdentityAccountIDs.isEmpty)
        #expect(profile.declinedWatchlistAccountIDs == ["a1"])
    }

    @Test("Answering the question doesn't decline it")
    func answeringLeavesNoDecline() {
        var profile = Profile(name: "Kid")
        profile.noteAccountAwaitingIdentity("a1")

        let resolved = profile.resolveAccountAwaitingIdentity("a1")
        #expect(resolved)

        #expect(profile.pendingIdentityAccountIDs.isEmpty)
        #expect(profile.declinedWatchlistAccountIDs.isEmpty)
    }

    @Test("Switching a declined server off and on asks again")
    func reEnablingClearsTheDecline() {
        let model = makeModel()
        var profile = model.add(name: "Kid")
        profile.declineAccountWatchlist("a1")
        model.update(profile)

        model.noteIdentityQuestions(
            for: ["a1"],
            forProfile: profile.id,
            knownNonPlexAccountIDs: []
        )

        #expect(model.declinedWatchlistAccountIDs(forProfile: profile.id).isEmpty)
        #expect(
            model.actionableIdentityAccountIDs(
                forProfile: profile.id,
                importAccountIDs: ["a1"]
            ) == ["a1"]
        )
    }

    @Test("A decline clears to absence, not an empty array")
    func declineClearsToAbsence() {
        var profile = Profile(name: "Kid")
        profile.declineAccountWatchlist("a1")
        #expect(profile.watchlistDeclinedAccountIDs != nil)

        let cleared = profile.clearWatchlistDecline("a1")
        #expect(cleared)

        #expect(profile.watchlistDeclinedAccountIDs == nil)
    }
}
