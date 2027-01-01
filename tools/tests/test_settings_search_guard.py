"""Source coverage must reject omissions, not merely compare two hand-written lists."""
import copy
import importlib.util
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("settings_search_guard", ROOT / "tools/settings-search-guard.py")
GUARD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(GUARD)


def component(name="SettingsRoot", file="Sources/FeatureSettings/SettingsRoot.swift"):
    return {
        "name": name, "file": file, "calls": [], "controls": [],
        "anchors": [], "anchorResolutions": {}, "registrations": [],
    }


def control(label='"Show hero"', anchors=None):
    return {"context": "body", "kind": "Toggle", "line": 3, "label": label, "anchors": anchors or []}


class CoverageTests(unittest.TestCase):
    def setUp(self):
        self.root = component()
        self.root["controls"] = [control(anchors=['"hero-enabled"'])]
        self.root["anchors"] = ['"hero-enabled"']
        self.catalog = component("SettingsSearchCatalog", "Sources/CoreModels/SettingsSearch.swift")
        self.catalog["registrations"] = [{"id": '"hero-enabled"', "anchor": '"hero-enabled"', "page": ".hero"}]
        self.inventory = [self.root, self.catalog]
        self.policy = {
            "roots": ["SettingsRoot"], "directories": ["Sources/FeatureSettings/"],
            "traversable_directories": ["Sources/"], "input_types": [],
            "boundaries": {}, "exclusions": {},
        }

    def test_registered_control_passes(self):
        self.assertEqual(GUARD.check(self.inventory, self.policy), [])

    def test_new_unregistered_control_fails(self):
        self.root["controls"].append(control('"New preference"'))
        self.assertTrue(any("unregistered" in error for error in GUARD.check(self.inventory, self.policy)))

    def test_an_arbitrary_anchor_cannot_hide_an_omission(self):
        self.root["controls"].append(control('"New preference"', ['"uncatalogued"']))
        self.assertTrue(any("uncatalogued anchors" in error for error in GUARD.check(self.inventory, self.policy)))

    def test_new_settings_file_is_discovered_outside_the_original_roots(self):
        new_page = component("NewPage", "Sources/NewFeature/AdvancedSettings.swift")
        new_page["controls"] = [control()]
        self.inventory.append(new_page)
        self.assertTrue(any("NewPage" in error for error in GUARD.check(self.inventory, self.policy)))

    def test_stale_and_widened_exclusions_fail(self):
        missing = control('"Preview sample"')
        key = GUARD.control_key(self.root, missing)
        self.policy["exclusions"][key] = {"reason": "Transient preview.", "count": 1}
        self.assertTrue(any("Stale or widened" in error for error in GUARD.check(self.inventory, self.policy)))
        self.root["controls"].extend([missing, copy.deepcopy(missing)])
        self.assertTrue(any("Stale or widened" in error for error in GUARD.check(self.inventory, self.policy)))

    def test_grouped_choices_require_the_visible_input_and_exact_counts(self):
        row = self.root["controls"][0]
        choice = control('"Hero option"')
        self.root["controls"].append(choice)
        key = GUARD.control_key(self.root, row)
        self.policy["reviewed_groups"] = [{
            "reason": "Choice inside the indexed hero menu.",
            "requires_inputs": [key], "covered_by": ["hero-enabled"],
            "controls": {GUARD.control_key(self.root, choice): 1},
        }]
        self.assertEqual(GUARD.check(self.inventory, self.policy), [])
        self.root["controls"].append(copy.deepcopy(choice))
        self.assertTrue(any("Stale or widened" in error for error in GUARD.check(self.inventory, self.policy)))
        self.root["controls"] = [choice]
        self.assertIn(f"Expected one independently checked input: {key}", GUARD.check(self.inventory, self.policy))
        row["anchors"] = []
        self.root["controls"].append(row)
        self.assertTrue(any("unregistered" in error for error in GUARD.check(self.inventory, self.policy)))
        self.policy["exclusions"][key] = {"reason": "Cannot exempt the menu too.", "count": 1}
        self.assertIn(f"Expected one independently checked input: {key}", GUARD.check(self.inventory, self.policy))

    def test_renderer_boundary_changes_fail(self):
        renderer = component("SettingsInput")
        renderer["controls"] = [control()]
        self.inventory.append(renderer)
        self.policy["boundaries"]["SettingsInput"] = {
            "reason": "Configured inputs are checked at call sites.",
            "controls": {GUARD.control_key(renderer, renderer["controls"][0]): 1},
        }
        self.assertEqual(GUARD.check(self.inventory, self.policy), [])
        renderer["controls"].append(control('"New renderer preference"'))
        self.assertTrue(any("boundary changed" in error for error in GUARD.check(self.inventory, self.policy)))

    def test_removed_root_and_renderer_boundary_fail(self):
        self.policy["roots"].append("RemovedSettings")
        self.policy["boundaries"]["RemovedInput"] = {
            "reason": "Previously reviewed input.", "controls": {},
        }
        errors = GUARD.check(self.inventory, self.policy)
        self.assertIn("Settings root no longer exists: RemovedSettings", errors)
        self.assertIn("Stale or undocumented component boundary: RemovedInput", errors)

    def test_moving_or_relabeling_an_excluded_control_requires_review(self):
        action = control('"Add Server"')
        action["kind"] = "Button"
        self.root["controls"].append(action)
        key = GUARD.control_key(self.root, action)
        self.policy["exclusions"][key] = {"reason": "Explicit connection setup.", "count": 1}
        self.assertEqual(GUARD.check(self.inventory, self.policy), [])
        for field, value in (
            ("context", "connectionContent"),
            ("label", 'Label { Text(SettingsCopy.addSource) } icon: { Image(systemName: "plus") }'),
        ):
            with self.subTest(field=field):
                original = action[field]
                action[field] = value
                errors = GUARD.check(self.inventory, self.policy)
                self.assertTrue(any("unregistered" in error for error in errors))
                self.assertTrue(any("Stale or widened" in error for error in errors))
                action[field] = original

    def test_extracted_onboarding_file_remains_checked_through_its_call_site(self):
        child = component("ServerProviderChoices", "Sources/AppShelliOS/ServerOnboardingViews.swift")
        child["controls"] = [control('"Provider"')]
        self.root["calls"] = [child["name"]]
        self.inventory.append(child)
        self.policy["traversable_directories"] = ["Sources/FeatureSettings/"]
        self.policy["files"] = [child["file"]]
        errors = GUARD.check(self.inventory, self.policy)
        self.assertTrue(any("unregistered ServerProviderChoices" in error for error in errors))

    def test_removed_anchor_fails(self):
        self.root["anchors"] = []
        self.assertTrue(any("no source anchor" in error for error in GUARD.check(self.inventory, self.policy)))

    def test_unresolved_catalog_family_fails(self):
        self.catalog["registrations"][0]["anchor"] = "unreviewedMapping"
        self.assertTrue(any("Unresolved catalog anchor" in error for error in GUARD.check(self.inventory, self.policy)))

    def test_generic_interpolated_anchor_is_not_universal_coverage(self):
        self.root["anchors"] = ['"\\(anything)"']
        self.assertTrue(any("no source anchor" in error for error in GUARD.check(self.inventory, self.policy)))

    def test_choice_coverage_cannot_reference_a_removed_setting(self):
        choice = control('"Choice"')
        self.root["controls"].append(choice)
        self.policy["exclusions"][GUARD.control_key(self.root, choice)] = {
            "reason": "Choice inside an indexed editor.", "count": 1, "covered_by": ["removed-setting"],
        }
        self.assertTrue(any("missing setting" in error for error in GUARD.check(self.inventory, self.policy)))


@unittest.skipUnless(os.environ.get("PLOZZ_SETTINGS_SEARCH_INVENTORY"), "Run tools/check-settings-search.sh for parser integration")
class InventoryTests(unittest.TestCase):
    def parse(self, source, inputs=(), file="Settings.swift"):
        with tempfile.TemporaryDirectory(prefix="plozz-search-inventory-", dir=ROOT / ".build") as directory:
            root = Path(directory)
            path = root / "Sources" / file
            path.parent.mkdir(parents=True)
            path.write_text(source)
            policy = root / "policy.json"
            policy.write_text(json.dumps({"input_types": list(inputs)}))
            result = subprocess.run(
                [os.environ["PLOZZ_SETTINGS_SEARCH_INVENTORY"], str(root), str(policy)],
                capture_output=True, text=True, timeout=30, check=False,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            return json.loads(result.stdout)

    def test_button_coverage_follows_the_title_not_its_decoration(self):
        def inventory(label):
            return self.parse(f'''
                struct Settings: View {{
                    var body: some View {{
                        Button {{ open() }} label: {{ {label} }}
                    }}
                }}
            ''')
        policy = {"roots": ["Settings"], "directories": [], "traversable_directories": [],
                  "exclusions": {'Sources/Settings.swift|Settings|body|Button|account.name':
                                 {"reason": "Open account details", "count": 1}}}
        for label in ('Text(verbatim: account.name)',
                      'SettingsRowLabel(title: account.name, secondary: { Text("Online") })',
                      'HStack { Text(account.name).bold(); if connected { Image(systemName: "checkmark") } }'):
            self.assertEqual(GUARD.check(inventory(label), policy), [])
        for label in ('Text("Delete account")', 'Text(account.name); Toggle("Sync", isOn: $sync)'):
            self.assertTrue(any("unregistered" in e for e in GUARD.check(inventory(label), policy)))

    def test_same_title_cannot_move_from_confirmation_to_direct_action(self):
        def buttons(content):
            item, = self.parse('struct Settings: View { var body: some View { ' + content + ' } }')
            return [GUARD.control_key(item, c) for c in item["controls"]]
        trigger = 'Button("Remove") { confirm = true }'
        action = 'Button("Remove") { remove() }'
        keys = buttons(trigger + '.confirmationDialog("Remove?", isPresented: $confirm) { ' + action + ' }')
        self.assertEqual(len(set(keys)), 2)
        self.assertNotEqual(keys, buttons(trigger + '; ' + action))

    def test_nested_menu_preferences_are_not_skipped(self):
        inventory = self.parse('''
            struct Settings: View {
                var body: some View {
                    Menu("Options") { Toggle("New preference", isOn: $flag) }
                        .settingsSearchAnchor("options")
                }
            }
        ''')
        controls = inventory[0]["controls"]
        self.assertEqual([item["kind"] for item in controls], ["Menu", "Toggle"])
        self.assertEqual(controls[1]["anchors"], [])

    def test_only_a_single_visible_group_child_inherits_the_anchor(self):
        inventory = self.parse('''
            struct Settings: View {
                var body: some View {
                    Group {
                        #if os(tvOS)
                        Menu("Format") { Toggle("Inner", isOn: $other) }
                        #else
                        SettingsControlMenu("Format") { choices }
                        #endif
                    }.settingsSearchAnchor("format")
                    Group {
                        Toggle("First", isOn: $first)
                        Toggle("Second", isOn: $second)
                    }.settingsSearchAnchor("section")
                    Toggle("Preview", isOn: $preview)
                        #if os(tvOS)
                        .settingsSearchAnchor("preview-tv")
                        #else
                        .settingsSearchAnchor("preview")
                        #endif
                }
            }
        ''', inputs=["SettingsControlMenu"])
        self.assertEqual([row["anchors"] for row in inventory[0]["controls"]], [
            ['"format"'], [], ['"format"'], [], [], ['"preview-tv"', '"preview"'],
        ])

    def test_native_mac_controls_need_a_route_and_cannot_cover_shared_destinations(self):
        inventory = self.parse('''
            struct MacSettingsCatalog {
                func build() {
                    add(.general, ["mac-choice", "shared"])
                    nativeEntries.append(.init("mac-choice", page: .general, title: "Choice"))
                }
            }
            struct MacSettings: View {
                var body: some View {
                    Toggle("Choice", isOn: $choice).macSetting("mac-choice")
                    Toggle("Shared", isOn: $shared).macSetting("shared")
                }
            }
        ''', file="AppShellMac/MacSettings.swift")
        catalog = component("SettingsSearchCatalog", "Sources/CoreModels/SettingsSearch.swift")
        catalog["registrations"] = [{"id": '"shared"', "anchor": '"shared"', "page": ".general"}]
        catalog["anchors"] = ['"shared"']
        inventory.append(catalog)
        policy = {"roots": ["MacSettings"], "directories": [], "traversable_directories": []}
        self.assertEqual(GUARD.check(inventory, policy), [])
        catalog["anchors"] = []
        self.assertIn('Catalog destination has no source anchor: "shared"', GUARD.check(inventory, policy))
        catalog["anchors"] = ['"shared"']
        native = next(item for item in inventory if item["name"] == "MacSettingsCatalog")
        native["macRoutes"] = []
        errors = GUARD.check(inventory, policy)
        for label in ("Choice", "Shared"):
            self.assertTrue(any(f'unregistered MacSettings.body Toggle "{label}"' in e for e in errors))

    def test_native_mac_anchor_belongs_to_its_own_row(self):
        inventory = self.parse('''
            struct Settings: View {
                var body: some View {
                    Toggle("Replace logos with plain text titles", isOn: $plain).macSetting("plain-text-titles")
                    Toggle("Other", isOn: $other)
                }
            }
        ''', file="AppShellMac/Settings.swift")
        self.assertEqual(inventory[0]["anchors"], ['"plain-text-titles"'])
        self.assertEqual([row["anchors"] for row in inventory[0]["controls"]], [['"plain-text-titles"'], []])

    def test_reusable_inputs_are_discovered_at_call_sites(self):
        inventory = self.parse('''
            struct Settings: View {
                var body: some View { CustomInput(selection: $value) }
            }
        ''', inputs=["CustomInput"])
        self.assertEqual(inventory[0]["controls"][0]["kind"], "CustomInput")

    def test_finite_prefix_definitions_resolve_without_universal_wildcards(self):
        inventory = self.parse('''
            struct Settings: View {
                var prefix: String { flag ? "hero" : "detail" }
                var body: some View {
                    Toggle("Size", isOn: $flag).settingsSearchAnchor("\\(prefix)-size")
                }
            }
        ''')
        self.assertIn('"hero-size"', inventory[0]["anchors"])
        self.assertIn('"detail-size"', inventory[0]["anchors"])

    def test_inline_renderer_anchor_is_discovered(self):
        inventory = self.parse('''
            struct Settings: View {
                var body: some View {
                    CustomInput(searchAnchorID: "hero-enabled")
                }
            }
        ''', inputs=["CustomInput"])
        self.assertEqual(inventory[0]["controls"][0]["anchors"], ['"hero-enabled"'])

    def test_top_level_view_factories_cannot_hide_controls(self):
        inventory = self.parse('''
            func makeSettings() -> some View {
                Toggle("Missing preference", isOn: $flag)
            }
        ''')
        self.assertEqual(inventory[0]["name"], "makeSettings")
        self.assertEqual(inventory[0]["controls"][0]["kind"], "Toggle")


@unittest.skipUnless(os.environ.get("PLOZZ_SETTINGS_SEARCH_INVENTORY"), "Run tools/check-settings-search.sh for repository coverage")
class RepositoryCoverageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        policy_path = ROOT / "tools/settings-search-coverage.json"
        cls.policy = json.loads(policy_path.read_text())
        result = subprocess.run(
            [os.environ["PLOZZ_SETTINGS_SEARCH_INVENTORY"], str(ROOT), str(policy_path)],
            capture_output=True, text=True, timeout=120, check=True,
        )
        cls.inventory = json.loads(result.stdout)

    def test_current_settings_controls_have_reviewed_coverage(self):
        errors = GUARD.check(self.inventory, self.policy)
        if errors:
            self.fail("\n".join(errors))
        print(f"Settings search coverage: {len(GUARD.discover(self.inventory, self.policy))} source components checked")

    def test_tracker_preferences_require_account_row_anchors(self):
        account = next(item for item in self.inventory if item["name"] == "TrackerActivationRow")
        # A match on the connection prerequisite alone cannot cover the controls
        # available directly on a connected account.
        catalog = component("SettingsSearchCatalog", "Sources/CoreModels/SettingsSearch.swift")
        catalog["registrations"] = [
            registration for item in self.inventory for registration in item["registrations"]
            if registration["id"].startswith('"tracker-enabled-')
        ]
        prefix = f'{account["file"]}|{account["name"]}|'
        policy = {
            "roots": [account["name"]], "directories": [], "traversable_directories": [],
            "exclusions": {k: v for k, v in self.policy["exclusions"].items() if k.startswith(prefix)},
        }
        self.assertEqual(GUARD.check([account, catalog], policy), [])
        self.assertEqual({r["id"] for r in catalog["registrations"]}, {
            f'"tracker-enabled-{provider}"' for provider in
            ("trakt", "simkl", "wetrakr", "anilist", "myanimelist", "lastfm", "publicmetadb", "mdblist")
        })
        changed = copy.deepcopy(account)
        row, = [c for c in changed["controls"] if c["kind"] == "Toggle"]
        row["anchors"] = []
        self.assertTrue(any(f"unregistered TrackerActivationRow.{row['context']} Toggle" in error
                            for error in GUARD.check([changed, catalog], policy)))

    def guide_update_coverage_fixture(self):
        guide = copy.deepcopy(next(
            item for item in self.inventory
            if item["name"] == "LiveTVGuideRefreshRows"
            and item["file"] == "Sources/FeatureSettings/LiveTVSettingsView.swift"
        ))
        guide["calls"] = []
        guide["controls"] = [
            item for item in guide["controls"] if item["label"] == '"Refresh while open"'
        ]
        picker, = [item for item in guide["controls"] if item["kind"] == "Picker"]
        self.assertEqual(picker["anchors"], [])
        key = GUARD.control_key(guide, picker)
        self.assertEqual(key, 'Sources/FeatureSettings/LiveTVSettingsView.swift|LiveTVGuideRefreshRows|body|Picker|"Refresh while open"')
        catalog = component("SettingsSearchCatalog", "Sources/CoreModels/SettingsSearch.swift")
        catalog["registrations"] = [
            registration for item in self.inventory for registration in item["registrations"]
            if registration["anchor"] == '"live-guide-update"'
        ]
        self.assertEqual(len(catalog["registrations"]), 1)
        policy = {
            "roots": [guide["name"]], "directories": ["Sources/FeatureSettings/"],
            "traversable_directories": ["Sources/"], "boundaries": {},
            "exclusions": {key: copy.deepcopy(self.policy["exclusions"][key])},
        }
        return [guide, catalog], policy, key

    def test_live_guide_update_contextual_picker_has_exact_reviewed_coverage(self):
        inventory, policy, key = self.guide_update_coverage_fixture()
        self.assertEqual(policy["exclusions"][key]["count"], 1)
        self.assertEqual(policy["exclusions"][key]["covered_by"], ["live-guide-update"])
        self.assertTrue(policy["exclusions"][key]["reason"].strip())
        self.assertEqual(GUARD.check(inventory, policy), [])
        del policy["exclusions"][key]
        errors = GUARD.check(inventory, policy)
        self.assertEqual(len(errors), 1)
        self.assertIn('unregistered LiveTVGuideRefreshRows.body Picker "Refresh while open"', errors[0])

    def test_live_guide_update_registration_rejects_stale_or_inexact_counts(self):
        for mutation in ("removed", "duplicated", "widened-count"):
            with self.subTest(mutation=mutation):
                inventory, policy, key = self.guide_update_coverage_fixture()
                guide = inventory[0]
                picker, = [item for item in guide["controls"] if item["kind"] == "Picker"]
                if mutation == "removed":
                    guide["controls"].remove(picker)
                elif mutation == "duplicated":
                    guide["controls"].append(copy.deepcopy(picker))
                else:
                    policy["exclusions"][key]["count"] = 2
                self.assertTrue(any(
                    "Stale or widened coverage exclusion" in error and key in error
                    for error in GUARD.check(inventory, policy)
                ))

    def test_live_guide_update_registration_requires_catalog_and_row_anchor(self):
        inventory, policy, key = self.guide_update_coverage_fixture()
        inventory[1]["registrations"] = []
        self.assertIn(
            f"Coverage exclusion points to a missing setting: {key} -> live-guide-update",
            GUARD.check(inventory, policy),
        )
        inventory, policy, _ = self.guide_update_coverage_fixture()
        inventory[0]["anchors"].remove('"live-guide-update"')
        self.assertIn(
            'Catalog destination has no source anchor: "live-guide-update"',
            GUARD.check(inventory, policy),
        )

    def test_refactored_editors_still_reject_new_unregistered_preferences(self):
        names = {
            "PlozziOSAppearanceSettingsView", "TrailersAndMusicSettingsView",
            "PlozziOSMyLibrariesContent", "MyLibrariesContentView",
            "HomeEditorAutosavingNameInput", "HomeEditorSaveAction", "HomeRowNameField",
            "HomeRowFieldsEditor", "HomeRowLayoutFields", "UpcomingRowFilters",
            "MacAudioPreferences", "MacHomeHeroSettings", "MacPlaybackSection",
            "TrackerActivationRow", "TrackerTwoWaySyncRows", "SubtitleLanguagePicker",
            "HomeRowRemoveAction", "NavigationNameEditor", "ServerProviderChoices",
            "CollectionSectionSettingsView", "CardCaptionCustomizationContent",
            "ProfileSourcesView", "ProfileSourceDetail", "SMBProfileLibrarySection",
        }
        discovered = {item["name"] for item in GUARD.discover(self.inventory, self.policy)}
        self.assertEqual(names - discovered, set())
        changed = copy.deepcopy(self.inventory)
        for item in changed:
            if item["name"] in names:
                item["controls"].append(control('"Unreviewed preference"'))
        errors = GUARD.check(changed, self.policy)
        for name in sorted(names):
            with self.subTest(component=name):
                self.assertTrue(any(
                    f'unregistered {name}.body Toggle "Unreviewed preference"' in error
                    for error in errors
                ))

    def test_source_preferences_require_anchors_on_the_actual_controls(self):
        cases = [
            ("ProfileSourceDetail", "body", "SettingsPageLink", "watcher-plex-user"),
            ("ProfileSourceDetail", "body", "Button", "watcher-server-user"),
            ("ProfileSourceDetail", "formatPicker", "Menu", "source-live-stream-format"),
            ("ProfileSourceDetail", "formatPicker", "SettingsControlMenu", "source-live-stream-format"),
            ("ProfileSourceDetail", "librarySection", "Button", "profile-library-inclusion"),
            ("SMBProfileLibrarySection", "body", "SettingsCheckableRow", "profile-library-inclusion"),
        ]
        for name, context, kind, target in cases:
            with self.subTest(component=name, kind=kind, target=target):
                owner = copy.deepcopy(next(item for item in self.inventory if item["name"] == name))
                owner["calls"] = []
                owner["controls"] = [
                    item for item in owner["controls"]
                    if item["context"] == context and item["kind"] == kind
                    and not GUARD.control_key(owner, item) in self.policy["exclusions"]
                ]
                row, = owner["controls"]
                catalog = component("SettingsSearchCatalog", "Sources/CoreModels/SettingsSearchAdditionalEntries.swift")
                catalog["registrations"] = [
                    entry for item in self.inventory for entry in item["registrations"]
                    if entry["id"] == f'"{target}"'
                ]
                self.assertEqual(len(catalog["registrations"]), 1)
                self.assertEqual(catalog["registrations"][0]["page"], ".accountLibraries")
                policy = {
                    "roots": [name], "directories": [], "traversable_directories": [],
                    "exclusions": {},
                }
                self.assertEqual(GUARD.check([owner, catalog], policy), [])
                # Other anchors on the source/editor cannot excuse this control.
                row["anchors"] = []
                self.assertTrue(any(
                    f"unregistered {name}.{context} {kind}" in error
                    for error in GUARD.check([owner, catalog], policy)
                ))

    def test_live_stream_format_choices_require_the_catalog_and_visible_menu(self):
        owner = copy.deepcopy(next(item for item in self.inventory if item["name"] == "ProfileSourceDetail"))
        owner["calls"] = []
        owner["controls"] = [
            item for item in owner["controls"] if item["context"].startswith("formatPicker")
        ]
        picker, = [item for item in owner["controls"] if item["kind"] == "Picker"]
        key = GUARD.control_key(owner, picker)
        catalog = component("SettingsSearchCatalog", "Sources/CoreModels/SettingsSearchAdditionalEntries.swift")
        catalog["registrations"] = [
            entry for item in self.inventory for entry in item["registrations"]
            if entry["id"] == '"source-live-stream-format"'
        ]
        policy = {
            "roots": [owner["name"]], "directories": [], "traversable_directories": [],
            "exclusions": {key: copy.deepcopy(self.policy["exclusions"][key])},
        }
        self.assertEqual(policy["exclusions"][key]["covered_by"], ["source-live-stream-format"])
        self.assertEqual(GUARD.check([owner, catalog], policy), [])
        for mutation in ("missing-catalog", "missing-menu-anchors", "duplicated-picker", "unreviewed-choice"):
            with self.subTest(mutation=mutation):
                changed_owner, changed_catalog = copy.deepcopy([owner, catalog])
                if mutation == "missing-catalog":
                    changed_catalog["registrations"] = []
                elif mutation == "missing-menu-anchors":
                    changed_owner["anchors"] = []
                elif mutation == "duplicated-picker":
                    changed_owner["controls"].append(copy.deepcopy(picker))
                else:
                    changed_owner["controls"].append(control('"Unreviewed stream preference"'))
                self.assertTrue(GUARD.check([changed_owner, changed_catalog], policy))

    def test_reviewed_inner_controls_cannot_outlive_their_row_anchors(self):
        anchors = {
            "disc-playback", "subtitle-language", "external-template",
            "trailer-sources", "detail-background", "seerr-profile-user",
        }
        def matches_reviewed_anchor(expression):
            pattern = GUARD.string_pattern(expression)
            return pattern is not None and any(
                GUARD.patterns_overlap(pattern, anchor) for anchor in anchors
            )

        changed = copy.deepcopy(self.inventory)
        for item in changed:
            item["anchors"] = [
                anchor for anchor in item.get("anchors", [])
                if not matches_reviewed_anchor(anchor)
            ]
        errors = GUARD.check(changed, self.policy)
        for anchor in sorted(anchors):
            with self.subTest(anchor=anchor):
                self.assertIn(f'Catalog destination has no source anchor: "{anchor}"', errors)


if __name__ == "__main__":
    unittest.main()
