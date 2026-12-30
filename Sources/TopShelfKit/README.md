# TopShelfKit

The app publishes Home cards and local artwork to the App Group. The tvOS
extension serves them without a running app or provider session.

## Apple TV profile switching

The Top Shelf callback does not identify the Control Center profile.
An Apple Account and a managed profile can share the same Keychain context
on hardware. In that case the shelf follows the selection in Plozz.
Neither a new extension process nor a refresh notification proves a switch.

Only the app may create the device-local Keychain ID that selects a shelf
directory. The extension must not guess from the Unix user ID or fall back
to the last writer. Recheck the display grant after building native content:
the selection can change while the extension reads the snapshot.

Display and publication are separate. Locking Plozz can stop new exports
without hiding published cards. Disabling Top Shelf revokes the grant and
clears saved shelves for that context. An unresolved roster is not proof
that a viewer was deleted.

Home can show partial results while credentials resolve. Export only when
all selected accounts resolve for the authorized viewer. Recheck the viewer
and authorization after artwork or metadata work.

## Extension diagnostics

In Debug, compare `Extension response` in `com.plozz.app` / `top-shelf`
with `topshelf-last-response-<uid>` in the selected directory. The selection
tag is the first eight bytes of SHA-256 of the authorization UUID's uppercase
string, in hex. A receipt proves the extension answered, not that tvOS
redrew the Home Screen.
