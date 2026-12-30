import CoreModels
import Foundation

extension ProfilesModel {
    @discardableResult
    public func addAwaitingSetup(
        _ draft: ProfileDraft,
        isKids: Bool
    ) -> Profile {
        return add(
            name: draft.name.trimmingCharacters(in: .whitespacesAndNewlines),
            avatarSymbol: draft.avatarSymbol,
            colorIndex: draft.colorIndex,
            linkedAccountID: draft.linkedAccountID,
            activeAccountIDs: [],
            plexHomeUserID: draft.plexHomeUserID,
            plexHomeUserName: draft.plexHomeUserName,
            plexHomeUserAccountID: draft.plexHomeUserAccountID,
            plexHomeUserRequiresPIN: draft.plexHomeUserRequiresPIN,
            plexHomeUserAvatarURL: draft.plexHomeUserAvatarURL,
            plexHomeUserBindings: draft.plexHomeUserBindings,
            avatarImageURL: draft.avatarImageURL,
            avatarPhotoSource: draft.avatarPhotoSource,
            avatarEmoji: draft.avatarEmoji,
            avatarEmojiColorIndex: draft.avatarEmojiColorIndex,
            avatarPhotoDeclined: draft.declinesServerPhoto,
            isAwaitingSetup: true,
            isKidsProfile: isKids ? true : nil
        )
    }

    @discardableResult
    public func finishSetup(for id: String) -> Bool {
        guard var profile = profiles.first(where: { $0.id == id }), profile.needsSetup else {
            return false
        }
        profile.needsSetup = false
        update(profile)
        return true
    }
}
