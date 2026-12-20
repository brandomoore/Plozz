#!/usr/bin/env python3
"""Run the portable Mac test host only on disposable Intel Actions runners."""

import json
from pathlib import Path
import os
import platform
import runpy
import subprocess
import sys
import time


# Explicit methods keep live accounts, system permissions and interactive labs out of CI.
CASES = (
    "MacLibraryTests/testStandaloneSetupResumesFurthestStepAndKeepsProfileWhenConnectingLater",
    "MacLibraryTests/testLockedProfileRequiresCurrentPINAfterRestoreAndCancellation",
    "MacLibraryTests/testMixedHouseholdRestoresOnlyExplicitAuthorizedAccounts",
    "MacLibraryTests/testLeavingKidsRequiresFreshParentalThenProfilePIN",
    "MacLibraryTests/testPlexServerSelectionRestoresAllChosenServersAndRejectsStaleMembership",
    "MacLibraryTests/testPlexHomeRestoresViewerAndKeepsMusicLibrary",
    "MacLibraryTests/testManagedHomeSearchResumeAndPlaybackGrant",
    "MacLibraryTests/testImportedPlaylistOnlyListsChannelsWithoutTuning",
    "MacSetupPresentationTests/testEmbyApprovalServerSelectionAndRestore",
    "MacSetupPresentationTests/testSiloApprovalAndLockedProfileRecovery",
    "MacSetupPresentationTests/testLibraryCardsOpenGridAndDetailAlongsideLoadedWatchlist",
    "MacHomeBrowseTests/testMatchedHomeLoadsServerOrderAndRestoresItAfterCustomAndCombinedRows",
    "MacHomeBrowseTests/testWatchlistSortsAndFiltersBeyondPreviewAndRetiresOnProfileChange",
    "MacDiscoveryTests/testSearchMergesVerifiedCopiesAndRevokesDiscoveryHistoryAndPendingSearch",
    "MacContinueWatchingActionTests/testEpisodeWatchlistResolvesAndChangesOnlyTheOwningSeries",
    "MacNavigationSettingsTests/testMountedSidebarKeepsSelectionThroughReorderAndRecoversWhenHidden",
    "MacSettingsPolishTests/testSearchTracksViewerAndVisibleControls",
    "MacAppearancePreferencesTests/testCardPickerUpdatesLiveCardInsetAndPersistsSelection",
    "MacWidgetPresentationTests/testMacWidgetGroupsKeepReleasePreviewAndIPadViewersSeparate",
    "MacMediaLinkPlaybackTests/testResumeAndStartOverKeepTheExactFileAndDoNotReplayStaleChoices",
    "MacMediaLinkPlaybackTests/testPINAdmissionAndChangesOfViewerOrVisibleLibrariesInvalidateResume",
    "MacSeriesTests/testHostedSeriesOpensResumeSeasonSwitchesAndPlaysFromSelectedAccount",
    "MacPlaybackTests/testPlayerWindowKeyboardAndMutedPlayback",
    "MacPlaybackTests/testLocalFormatChangesAndWindowResizing",
    "MacPlaybackTests/testRemoteMatroskaResumeBoundsTheOpeningReadAndPlaysFromTheSavedPosition",
    "MacPlaybackTests/testInterruptedDownloadRestartOfflinePlaybackAndRemoval",
    "MacPlaybackTests/testWebDAVPersonalVideoPlaybackAndProfileResumeIsolation",
    "MacPlaybackTests/testAdvancingHebrewCaptionsChangeDirectionallyAndClear",
    "MacPlaybackTests/testAdvancingPrimaryPGSChangesPositionAndClears",
    "MacSetupPresentationTests/testPlayerShowsBothSubtitleFilesAndReordersThemWhilePaused",
    "MacSetupPresentationTests/testBottomAudioMenuChangesThePlayingMix",
    "MacSetupPresentationTests/testLiveGuideTunesSecondaryServerAndImportedPlaylistWithoutChangingAccounts",
    "MacMusicParityTests/testQueueDragAndCompletionKeepOccurrenceAndRejectRetiredEvents",
    "MacSetupPresentationTests/testMutedMiniPlayerKeepsTimelineAcrossQueueChanges",
    "MacSetupPresentationTests/testMutedNowPlayingSharesQueueAndSeeksFromLyrics",
    "PlaybackComparisonTests/testMutedHDPlaybackAndBidirectionalSeeks",
    "PlaybackComparisonTests/testMutedSoftwarePlaybackAndBidirectionalSeeks",
)


def verify(summary, tree):
    devices = tree["devices"]
    if len(devices) != 1 or devices[0]["architecture"] != "x86_64" or devices[0]["platform"] != "macOS":
        raise ValueError("Expected a native x86_64 macOS test result")
    pending = list(tree["testNodes"])
    passed = []
    while pending:
        node = pending.pop()
        pending.extend(node.get("children", []))
        if node["nodeType"] == "Test Case":
            name = node["nodeIdentifier"].removesuffix("()")
            repetitions = [child for child in node.get("children", []) if child["nodeType"] == "Repetition"]
            if len(repetitions) > 1:
                raise ValueError(f"Repeated test in merged result: {name}")
            print(f"{node['result']}: {name}")
            if node["result"] == "Passed":
                passed.append(name)
    missing = set(CASES) - set(passed)
    if (sorted(passed) != sorted(CASES) or summary["result"] != "Passed"
            or summary["totalTestCount"] != len(CASES) or summary["passedTests"] != len(CASES)
            or summary["failedTests"] or summary["skippedTests"] or summary["expectedFailures"]
            or summary["testFailures"]):
        raise ValueError(f"Expected each selected test to pass exactly once; missing or failed: {sorted(missing)}")


def test_groups(stalled_space):
    if not stalled_space:
        return (CASES,)
    # These cases leave a Space in transition on the affected VM. Give each its
    # own process so subsequent controls have a working key window and menu bar.
    fullscreen = (
        "MacPlaybackTests/testPlayerWindowKeyboardAndMutedPlayback",
        "MacSetupPresentationTests/testMutedNowPlayingSharesQueueAndSeeksFromLyrics",
    )
    return (tuple(name for name in CASES if name not in fullscreen), *((name,) for name in fullscreen))


def main():
    if os.environ.get("GITHUB_ACTIONS") != "true" or platform.machine() != "x86_64" or sys.platform != "darwin":
        raise SystemExit("Requires an isolated Intel macOS runner")
    if subprocess.check_output(["sysctl", "-in", "sysctl.proc_translated"], text=True).strip() == "1":
        raise SystemExit("Rosetta is not native Intel coverage")
    suite = Path(sys.argv[1]).resolve()
    if (suite / "revision").read_text().strip() != os.environ["GITHUB_SHA"]:
        raise SystemExit("Stale test products")
    result = suite / "Functional.xcresult"
    command = [
        "xcodebuild", "test-without-building", "-xctestrun", str(suite / "PlozzMac.xctestrun"),
        "-destination", "platform=macOS,arch=x86_64", "-parallel-testing-enabled", "NO",
        "-test-timeouts-enabled", "YES", "-default-test-execution-time-allowance", "180",
        "-collect-test-diagnostics", "never",
    ]
    groups = test_groups(os.environ.get("TEST_RUNNER_PLOZZ_STALLED_SPACE") == "1")
    bundles = []
    statuses = []
    deadline = time.monotonic() + 1200
    for index, group in enumerate(groups):
        bundle = result if len(groups) == 1 else suite / f"Group{index}.xcresult"
        bundles.append(bundle)
        selectors = [f"-only-testing:PlozzMacTests/{name}" for name in group]
        statuses.append(subprocess.run([*command, "-resultBundlePath", bundle, *selectors],
                                       timeout=deadline - time.monotonic()))
    if len(bundles) > 1:
        subprocess.run(["xcrun", "xcresulttool", "merge", "--output-path", result, *bundles],
                       check=True, timeout=60)
    for kind in ("summary", "tests"):
        with (suite / f"{kind}.json").open("wb") as output:
            subprocess.run(["xcrun", "xcresulttool", "get", "test-results", kind, "--path", result],
                           stdout=output, check=True, timeout=60)
    reader = runpy.run_path(str(Path(__file__).resolve().parents[1] / "xcresult-summary.py"))
    verify(reader["read_summary"](suite / "summary.json"), json.loads((suite / "tests.json").read_text()))
    for status in statuses:
        status.check_returncode()


if __name__ == "__main__":
    main()
