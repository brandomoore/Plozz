# Localization

Swift packages extract strings per target, but the app looks them up in
`Bundle.main`. All three apps share `App/Resources/Localizable.xcstrings`.
Don't add module catalogs or import module XLIFF. Top Shelf has its own
bundle and process. Keep widget keys statically extractable so
`tools/compile-localizations.py` can package just their tables.

Keep `defaultLocalization: "en"` in `Package.swift`. SwiftPM extraction needs
`SWIFT_EMIT_LOC_STRINGS=YES` on the build command line. Leave that to
`tools/l10n-sync.py`, not ordinary builds. For design approval, extraction,
review and catalog changes, follow [translations](translations.md).

## Writing strings

- Use `Text("Continue Watching")` or pass a `LocalizedStringResource`.
  A runtime `String` renders verbatim, even as a fallback in `Text(name ?? …)`.
  Reuse exact keys across platforms. Prefer device-neutral copy. Use “song”
  for music and “track” for audio and subtitles.
- Use a semantic key for distinct meanings, changing wording or a stable
  external identifier. Supply an explicit `defaultValue` and a single literal
  `comment` explaining the context. Explain ambiguous placeholders too.
- Keep identity and hashing independent of translated text or a language
  change can drop focus. Persist the stable identifier, not the resource.
- Keep titles, filenames, usernames, URLs, server names, formats and brands
  verbatim. Trace every caller and display site before marking a `String`
  with `// l10n:content` and a reason. For mixed inputs accept `Text` in UI
  or separate copy and server text in an enum outside UI.
- Use one literal for the whole sentence. If it shows a count, interpolate
  the number and provide plural variations. With other arguments, vary only
  the counted fragment. Without a visible count use separate top-level keys.

Add migrated paths to `auditedPaths` in `tools/l10n-guard.json` for the
`String` checks. `tools/l10n-guard.sh` can't prove a particular call site
localizes just because another site extracted the same key.

## Language changes

`AppLanguageScope` sets the profile's SwiftUI locale and layout direction,
not `Locale.current`. Preserve the device region. Pass the locale to non-view
code. At a UIKit boundary, resolve the resource when presenting:

```swift
String(localized: LocalizedStringResource("Request as", locale: locale))
```

The `locale:` argument on `String(localized:locale:)` controls formatting,
not lookup. Don't change metadata, audio or subtitle preferences with the
[interface language](features/settings.md#language). System controls and
permission prompts still follow system settings.

Before shipping a language, check for untranslated copy, clipping and
incorrect mirroring. On an authorized Apple TV run
`tools/deploy-tv.sh --branded --pseudo`, then repeat with `--pseudo-rtl`.
Verify the actual launch. On mobile, launch the installed app twice,
substituting `ar-XB` for `en-XA` on the second run:

```sh
xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID" \
  -- -AppleLanguages "(en-XA)" -AppleLocale en-XA
```
