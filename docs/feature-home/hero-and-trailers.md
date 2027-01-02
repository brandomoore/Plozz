# Hero sources, trailers, and theme music

[Home task map](../../Sources/FeatureHome/README.md#where-to-look-first)

## Home composition and hero behavior

Reserve a configured hero until its own sources settle. An unanswered feed
is not empty. Only completed curation for the current viewer and settings
can remove an empty slot. Keep a loaded slide and its actions usable while
artwork changes. Reserve space for late actions so Play does not move.

On Apple TV and mobile, a cold carousel can open with one live Continue
Watching, Recently Added or Watchlist slide. Skip a higher-priority feed
only after it answers empty. A cached row is not an answer. A verified
Continue Watching preview qualifies. On Apple TV, finishing Recently Added
must not restart that preview. Appending older cards must not remove
the opener. Recheck eligibility during full curation. Never save the
provisional slide as a lineup.

On Apple TV, Discovery can open a mixed carousel when it comes first.
With Hide Watched on and Continue Watching pending, start only unseeded
public feeds early. Skip the preload if a retained or cached slide exists.
Preloading does not look up library copies or publish slides.

Wait for the required live history before choosing the opener. Begin
verification once a feed supplies landscape art; slower feeds can finish
for the full carousel. Check the first eligible title's direct artwork
and metadata in parallel. If the artwork fails or changes, use only the
winning candidate's metadata. Unrelated row completions must not restart
this work.

## Discovery ownership

Kids restrictions apply to live, delayed and cached Discovery results,
including Showcase. Apply the current profile's policy without rewriting
saved settings. Recheck it after asynchronous work.

A catalog match, index hit or Seerr status cannot authorize Play. Verify
the actual copy in an enabled library for the current viewer. Recheck on
identity index changes even with Hide Watched off. Keep the slide in place
while its playback target resolves. Never carry a request status into
another profile or Seerr connection.

## Collections hero source

Sample members of each selected collection, not the collection cards.
Keep alternate copies until watch and artwork checks finish. A watched
copy can exclude the group; a different copy can supply usable artwork.
Route to the selected copy. Do not infer a member's library from the
collection. A failed or cancelled selection is not a confirmed empty one.

## Trailer source policy

Apply the effective profile policy to lookups, cached links, late results
and playback. Server only excludes YouTube links even when supplied by a
server. Off must not record a lookup miss, erase surface preferences or
disable theme music. A cached link is not proof of playability.

For external trailers, change only the scheme of the full YouTube watch
URL. An abbreviated link can open the Apple TV app without opening the
video. Mobile can fall back to the browser; Apple TV reports failure.

## Trailer playback and handoff

Open local trailers with Aether through `EngineTransport`, including
indexed share extras. Use catalog runtime only as a hint. Let the engine
measure duration and signal the first picture before hiding artwork.
Do not require a separate AVFoundation probe or a native player layer.

Transfer the playing trailer before pushing matching detail. SwiftUI may
tear down Home before detail appears. Match the exact destination source,
not the title. Only the current owner may stop playback or move the shared
video layer. Never let delayed artwork cover the returning video.

Return to Home only for the same visible hero with trailers enabled and
the rows not covering it. Full-screen controls borrow the existing player
and layer. Restore the ambient mute choice and current position on return;
a stopped session must not be revived by dismissal.

## Theme music

Give each detail instance its own playback token, even on repeated pushes
of the same item. Only the frontmost authorized detail may play. Recheck
ownership and authorization after resolving audio. An interruption or
higher-priority playback takes precedence. A settings preview must not
resume on its own.
