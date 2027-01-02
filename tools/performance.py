#!/usr/bin/env python3
"""Plozz performance lab. Only the explicit iptv command can run on hardware."""
from __future__ import annotations

import argparse
import contextlib
import fcntl
import hashlib
import importlib.util
import json
import math
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import statistics
import subprocess
import sys
import time
import uuid
from urllib.parse import urlparse
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
SCHEMA = 1
SAMPLES = 5
FLAGS = [
    "SWIFT_OPTIMIZATION_LEVEL=-O", "GCC_OPTIMIZATION_LEVEL=s",
    "COMPILER_INDEX_STORE_ENABLE=NO", "DEBUG_INFORMATION_FORMAT=dwarf",
    "ONLY_ACTIVE_ARCH=YES", "CODE_SIGNING_ALLOWED=NO",
]
METRICS = ("wallMilliseconds", "cpuMilliseconds", "residentBytes", "residentDeltaBytes")


def _is_ci(env):
    return env.get("CI") == "true" or env.get("GITHUB_ACTIONS") == "true"


def shared_build_cache_args(env=None):
    """Return Xcode 27 shared CAS + module cache build settings (matches local-build.sh)."""
    source = os.environ if env is None else env
    enabled = source.get("PLOZZ_SHARED_CACHE", "")
    if not enabled:
        enabled = "0" if _is_ci(source) else "1"
    if enabled == "0":
        return []
    default_dd = Path.home() / "Library/Developer/Xcode/DerivedData"
    cas_path = Path(source.get("PLOZZ_COMPILATION_CACHE_PATH") or str(default_dd / "CompilationCache.noindex"))
    module_cache = Path(source.get("PLOZZ_MODULE_CACHE_PATH") or str(default_dd / "ModuleCache.noindex"))
    limit_mb = source.get("PLOZZ_COMPILATION_CACHE_LIMIT_MB") or "20480"
    if not limit_mb.isdigit() or int(limit_mb) <= 0:
        raise Failure(f"Invalid PLOZZ_COMPILATION_CACHE_LIMIT_MB: {limit_mb}")
    if cas_path.is_symlink() or module_cache.is_symlink():
        raise Failure("Refusing redirected shared build caches.")
    return [
        "COMPILATION_CACHE_ENABLE_CACHING=YES",
        f"COMPILATION_CACHE_CAS_PATH={cas_path}",
        f"COMPILATION_CACHE_LIMIT_SIZE={limit_mb}",
        f"MODULE_CACHE_DIR={module_cache}",
    ]


@contextlib.contextmanager
def host_build_slot(env=None, deadline=None):
    """Acquire one of the shared host Xcode build slots and yield `-jobs` args."""
    source = os.environ if env is None else env
    raw_jobs = source.get("PLOZZ_XCODE_JOBS", "")
    auto_jobs = False
    if not raw_jobs:
        if _is_ci(source):
            jobs = 0
        else:
            jobs = 10
            auto_jobs = True
    elif raw_jobs.isdigit():
        jobs = int(raw_jobs)
    else:
        raise Failure(f"Invalid PLOZZ_XCODE_JOBS: {raw_jobs}")

    raw_slots = source.get("PLOZZ_MAX_CONCURRENT_BUILDS", "")
    if not raw_slots:
        max_slots = 0 if _is_ci(source) else 2
    elif raw_slots.isdigit():
        max_slots = int(raw_slots)
    else:
        raise Failure(f"Invalid PLOZZ_MAX_CONCURRENT_BUILDS: {raw_slots}")

    if max_slots == 0:
        yield (["-jobs", str(jobs)] if jobs > 0 else [])
        return

    slots_dir = Path(source.get("PLOZZ_HOST_BUILD_SLOTS_DIR") or str(Path.home() / ".local/state/plozz-build-slots"))
    if slots_dir.is_symlink():
        raise Failure("Refusing redirected host build slots.")
    slots_dir.mkdir(parents=True, exist_ok=True)
    slot_paths = [slots_dir / f"slot-{i}.lock" for i in range(max_slots)]
    for path in slot_paths:
        if path.is_symlink():
            raise Failure(f"Refusing redirected host build slot lock: {path}")

    wait_deadline = time.monotonic() + 3600 if deadline is None else deadline
    announced = False
    lock_fh = None
    acquired_path = None
    while lock_fh is None:
        for path in slot_paths:
            if path.is_symlink():
                raise Failure(f"Refusing redirected host build slot lock: {path}")
            fh = path.open("a")
            try:
                fcntl.flock(fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                lock_fh = fh
                acquired_path = path
                break
            except BlockingIOError:
                fh.close()
        if lock_fh is None:
            if not announced:
                print(f"Waiting for one of {max_slots} host Xcode build slots...", file=sys.stderr, flush=True)
                announced = True
            if time.monotonic() >= wait_deadline:
                raise Failure("Timed out waiting for a host Xcode build slot.")
            time.sleep(0.25)

    try:
        effective_jobs = jobs
        if auto_jobs and max_slots >= 2 and effective_jobs == 10:
            for path in slot_paths:
                if path == acquired_path or path.is_symlink():
                    continue
                try:
                    probe_fh = path.open("a")
                except OSError:
                    continue
                try:
                    fcntl.flock(probe_fh.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    effective_jobs = 6
                    break
                finally:
                    probe_fh.close()
        yield (["-jobs", str(effective_jobs)] if effective_jobs > 0 else [])
    finally:
        lock_fh.close()
MEMORY_METRICS = (
    "residentBytes", "physicalFootprintBytes", "internalBytes", "externalBytes",
    "compressedBytes", "reusableBytes", "mallocInUseBytes", "mallocAllocatedBytes",
    "mallocBlocksInUse",
)
HOME_HOST_FITTING_COUNTERS = [
    "motionSizeThatFitsCalls", "rowHostFitCalls", "columnHostFitCalls", "maskSizeThatFitsCalls",
    "rowHostFittingNanoseconds", "columnHostFittingNanoseconds",
    "hostFittingMaxNanoseconds", "hostFittingReentrantCalls",
]


def live_row_filter_counters(provider):
    rows = [f"source{i}" for i in range(6)] + ["movie-recentlyAdded", "series-recentlyAdded"]
    if provider != "plex":
        rows.append("series-nextUp")
    return (
        ["rows", "queries", "warmRequests"]
        + [row + suffix for row in rows + ["globalRecent"] for suffix in ("ColdUs", "Requests", "Items", "Dated")]
        + [row + suffix for row in rows for suffix in ("DefaultUs", "DefaultRequests")]
        + [f"{media}-{watch}MaxUs" for media in ("all", "movies", "shows") for watch in ("all", "unwatched", "inProgress")]
    )


SCENARIOS = {
    **{
        f"related-{state}-scroll": {
            "suite": "ui",
            "test": f"RelatedTitlesPerformanceTests/testPerformance{state.title()}RecommendationsWhileScrolling",
            "file": "Tests/PerformancePresentationSupport/RelatedTitlesPerformanceTests.swift",
            "description": "Load the production Related row from 24 recommendations and a Plex/Jellyfin index while traversing its mounted native row; synthetic latency, server metadata preserved.",
            "counters": ["items", "searchRequests", "detailRequests", "recommendationRequests", "publications",
                         "batchRequests", "accountCount", "primaryDetailRequests", "maxNativeInFlight",
                         "firstRowMicroseconds", "fullRowMicroseconds", "finishedMicroseconds", "scrollTargets",
                         "maxMainActorGapMicroseconds", "scrollCPUTimeMicroseconds"],
        }
        for state in ("cached", "cold")
    },
    **{
        f"related-{name}-scroll": {
            "suite": "ui",
            "test": f"RelatedTitlesPerformanceTests/testPerformance{test}WhileScrolling",
            "file": "Tests/PerformancePresentationSupport/RelatedTitlesPerformanceTests.swift",
            "description": description,
            "counters": ["items", "searchRequests", "detailRequests", "recommendationRequests", "publications",
                         "batchRequests", "accountCount", "primaryDetailRequests", "maxNativeInFlight",
                         "firstRowMicroseconds", "fullRowMicroseconds", "finishedMicroseconds", "scrollTargets",
                         "maxMainActorGapMicroseconds", "scrollCPUTimeMicroseconds"],
        }
        for name, test, description in (
            ("mixed-servers", "MixedServers",
             "Related across two Plex accounts, Jellyfin, Emby, Silo and a share, including overlapping native IDs and non-batch providers."),
            ("detail-open", "DetailOpening",
             "Production detail model opens a seeded movie with 250-ms initial metadata and 350-ms cold recommendations while the native Related row scrolls."),
        )
    },
    **{
        f"subtitle-ass-{kind}": {
            "suite": "ui",
            "test": f"NativeSubtitlePresentationTests/testPerformanceASS{kind.title()}",
            "file": "Tests/SubtitlePresentationSupport/NativeSubtitlePresentationTests.swift",
            "description": f"Render 180 pictures with 256 {kind} ASS drawings into timed 4K subtitle samples, then clear. Excludes video decode and display.",
            "counters": ["pictures", "drawings", "changes", "rasterPixels", "rasterP95Nanoseconds"],
        }
        for kind in ("static", "moving")
    },
    "subtitle-ass-long-text": {
        "suite": "ui", "explicitOnly": True,
        "test": "NativeSubtitlePresentationTests/testPerformanceASSLongText",
        "file": "Tests/SubtitlePresentationSupport/NativeSubtitlePresentationTests.swift",
        "description": "JASSUB long-text.ass, complete 5-second 1080p60 scroll and clear, including cold layout and timed samples.",
        "counters": ["changes", "rasterPixels", "firstMicroseconds", "rasterP95Microseconds"],
    },
    "disc-java-flush": {
        "suite": "ui",
        "test": "DiscGraphicsHostedTests/testPerformanceJavaRepeatedFlushes",
        "file": "Tests/SubtitlePresentationSupport/DiscGraphicsHostedTests.m",
        "description": "Compose 200 original 960x540 Java menu updates, with 20 changing frames; measure synchronous producer work, not presentation FPS.",
        "counters": ["frames", "changedFrames", "pixelsPerFrame"],
    },
    "identity-unchanged-servers": {
        "suite": "core", "target": "AppRuntimeTests",
        "test": "IdentityIndexRefreshTests/testPerformanceRevalidatingTwentyUnchangedServers",
        "file": "Tests/AppRuntimeTests/IdentityIndexRefreshTests.swift",
        "description": "Restore and revalidate 4,000 unchanged titles across twenty Plex/Jellyfin accounts; require complete membership and every catalog request.",
        "counters": ["accounts", "items", "providerRequests", "publications"],
    },
    "guide-first-visible-mobile": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "LiveTVGuideFirstVisibleTests/testPerformanceFirstVisibleLargeAccountGuide",
        "file": "Tests/iOSPresentationTests/LiveTVGuideFirstVisibleTests.swift",
        "description": "Hosted production guide with 28,000 channels across two real IPTV providers and XMLTV indexes; cold open, source switch and warm component reopen while native gap HTTP remains held. Not full app navigation or first-pixel timing.",
        "counters": ["channels", "sources", "xmltvProgrammes",
                     *[phase + stage + "Us" for phase in ("cold", "switch", "warm")
                       for stage in ("Provider", "Index", "Preview", "Published", "Model", "Visible")]],
    },
    "mobile-home-startup-diagnostics": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "HomeMultiServerLoadingTests/testPerformanceScrollingWhileTwentyServersLoadWithDiagnostics",
        "file": "Tests/iOSPresentationTests/HomeMultiServerLoadingTests.swift",
        "description": "The twenty-server startup scrolling workload with consent-gated Home observation enabled; require retained scrolling, loading and publication evidence.",
        "counters": ["servers", "loadedRows", "items", "providerRequests", "scrollTargets",
                     "maxMainActorGapMicroseconds", "loadingScrollTargets", "finishedRowsWhileScrolling",
                     "scrollCPUTimeMicroseconds", "scrollWallMicroseconds", "homeUISamples",
                     "diagnosticScrollingSamples", "diagnosticLoadingSamples"],
    },
    **{
        f"silo-identity-{cards}": {
            "suite": "network", "target": "ProviderSiloTests",
            "test": f"SiloProviderTests/testPerformance{cards.title()}CatalogIdentity",
            "file": "Tests/ProviderSiloTests/SiloIdentityEnrichmentTests.swift",
            "description": f"Index 200 {cards} Silo catalog cards while loading native Home, with 75-ms synthetic HTTP latency; require all cross-namespace matches and Home items.",
            "counters": ["items", "matchedItems", "homeItems", "catalogRequests",
                         "detailRequests", "homeRequests", "maxInFlight"],
        }
        for cards in ("modern", "legacy", "mixed")
    },
    **{
        f"song-card-{state}": {
            "suite": "ui",
            "test": f"PlayerSongLayoutPreviewTests/testPerformanceSongCard{state.title()}",
            "file": "Tests/PlaybackPresentationSupport/PlayerSongLayoutPreviewTests.swift",
            "description": "Complete player controls over advancing native video, with seeded repeated song reports and decoded local artwork; no fingerprint matching.",
            "counters": ["playbackMilliseconds", "acceptedReports", "songVisible"],
        }
        for state in ("hidden", "visible")
    },
    **{
        f"song-recognition-{state}": {
            "suite": "ui",
            "explicitOnly": state.startswith("soak-"),
            "isolatedProcess": state.startswith("soak-"),
            "test": f"SongRecognitionPerformanceTests/testPerformanceRecognition{state.title().replace('-', '')}",
            "file": "Tests/PerformancePresentationSupport/SongRecognitionPerformanceTests.swift",
            "description": (
                "Repeat six 25-second playback/pause/resume cycles with real local recognition; verify paused feed stops and stopped Shazam sessions are released."
                if state == "lifecycle" else
                "Ten-minute off/tap/full lifecycle control in a fresh host process, with post-stop memory and weak ownership checks."
                if state.startswith("soak-") else
                "Play the same 1080p30 synthetic video with recognition off, unpaced/paced tap controls, or source-paced local Shazam matching; verify continuous feed and displayable matches."
            ),
            "counters": ["audioFrames", "matches", "confirmedSongs", "maxSourceGapMilliseconds",
                         "maxFeedLeadMilliseconds", "liveSessions", "displayCallbacks",
                         "maxDisplayGapMilliseconds", "hasDropTelemetry", "droppedFrames",
                         "windowMilliseconds", "playbackMilliseconds"],
        }
        for state in ("enabled", "disabled", "tap-only", "tap-paced", "lifecycle",
                      "soak-enabled", "soak-disabled", "soak-tap-only")
    },
    **{
        f"music-{provider}-live": {
            "suite": "ui", "explicitOnly": True,
            "test": f"MusicPlaybackPerformanceTests/testPerformance{provider.title()}Music",
            "file": "Tests/PerformancePresentationSupport/MusicPlaybackPerformanceTests.swift",
            "description": "Authorized internal music: real provider resolution and AVQueuePlayer cold, next, previous, arbitrary, new-queue and rapid switches; require sustained playback.",
            "counters": ["completedTransitions", "maxResolveMilliseconds"] + [
                f"{action}{metric}Milliseconds"
                for action in ("cold", "next", "previous", "jump", "newQueue", "rapid")
                for metric in ("Playback", "Ready", "OldStop", "Reset")
            ],
        }
        for provider in ("plex", "jellyfin", "subsonic")
    },
    "showcase-series-live-jellyfin": {
        "suite": "network", "target": "AppRuntimeTests", "platforms": ["tvOS"], "explicitOnly": True,
        "test": "LiveHomeContentTests/testPerformanceJellyfinShowcaseSeries",
        "file": "Tests/AppRuntimeTests/LiveHomeContentTests.swift",
        "description": "Authorized live Jellyfin: compare prior and fixed Showcase enrichment of the same series, alternating order.",
        "counters": ["priorCalls", "fixedCalls", "priorBytes", "fixedBytes", "priorMicroseconds", "fixedMicroseconds"],
    },
    "seerr-title-details-live": {
        "suite": "network", "target": "SeerServiceTests", "explicitOnly": True,
        "test": "SeerLiveTitlePerformanceTests/testPerformanceLiveTitleDetails",
        "file": "Tests/SeerServiceTests/SeerLiveTitlePerformanceTests.swift",
        "description": "Authorized read-only Seerr: compare rolling and fixed batches on first-touch and repeated real title details.",
        "counters": ["personalItems", "personalMicroseconds", "firstTouchTitles", "repeatTitles"] + [
            f"{mode}{limit}{metric}" for mode in ("full", "conditional") for limit in (4, 6)
            for metric in ("Microseconds", "Bytes", "NotModified")
        ] + [
            f"{schedule}{phase}Microseconds"
            for schedule in ("serial", "rolling2", "rolling4", "batch4", "rolling6", "rolling8")
            for phase in ("First", "Repeat")
        ],
    },
    "home-jellyfin-live": {
        "suite": "network", "target": "FeatureHomeCoreTests", "explicitOnly": True,
        "test": "JellyfinHomePerformanceTests/testPerformanceLiveHome",
        "file": "Tests/FeatureHomeCoreTests/JellyfinHomePerformanceTests.swift",
        "description": "Explicitly authorized live Jellyfin: cold layout discovery and warm Home refresh; count real requests and content-ready time, not rendered frames.",
        "counters": ["coldRequests", "warmRequests", "coldBytes", "warmBytes",
                     "coldViewsRequests", "warmViewsRequests", "coldDuplicateRequests", "warmDuplicateRequests",
                     "coldFirstRowMicroseconds", "warmFirstRowMicroseconds",
                     "coldAllRowsMicroseconds", "warmAllRowsMicroseconds", "libraries", "rows", "items"],
    },
    **{
        f"active-picture-{players}-{state}": {
            "suite": "ui",
            "test": f"VideoZoomPresentationTests/testPerformance{'FourPictures' if players == 4 else 'Picture'}{state.title()}",
            "file": "Tests/SubtitlePresentationSupport/VideoZoomPresentationTests.swift",
            "description": f"Play {players} visible 1080p30 streams with active-picture analysis {state}; require advancing playback, bounded fresh samples and released output taps.",
            "counters": ["players", "samples", "windowMilliseconds"],
        }
        for players in (1, 4) for state in ("enabled", "disabled")
    },
    "seek-plex-bif": {
        "suite": "network", "target": "FeaturePlaybackTests",
        "test": "ScrubPreviewLoaderTests/testPerformancePlexBIFScan",
        "file": "Tests/FeaturePlaybackTests/ScrubPreviewLoaderTests.swift",
        "description": "Cold then warm Plex BIF scanning at all eight speeds in both directions; verify JPEG pixel identity and one real loopback download with 100-ms latency.",
        "counters": ["inputSamples", "stages", "motionFrames", "httpRequests", "bifBytes", "firstFrameMicroseconds"],
    },
    **{
        f"seek-generated-{delay}ms": {
            "suite": "core", "target": "FeaturePlaybackTests",
            "test": f"ScrubPreviewPerformanceTests/{method}",
            "file": "Tests/FeaturePlaybackTests/ScrubPreviewPerformanceTests.swift",
            "description": f"All eight scan speeds in both directions, 384 paced inputs, {delay}-ms synthetic still extraction; require the correct settled frames and measure motion starvation.",
            "counters": ["stages", "inputSamples", "motionFrames", "starvedStages", "settledStages",
                         "decodeStarts", "decodeCompletions", "decodeCancellations", "maxInFlight",
                         "blankPublications", "maxPublicationGapMicroseconds", "maxSettleMicroseconds"],
        }
        for delay, method in [(80, "testPerformanceGeneratedScan"), (180, "testPerformanceSlowGeneratedScan")]
    },
    "server-ratings-critical-path": {
        "suite": "network", "target": "ProviderJellyfinTests",
        "test": "ServerRatingsLatencyTests/testPerformanceRequiredItemAndPlayback",
        "file": "Tests/ProviderJellyfinTests/ServerRatingsLatencyTests.swift",
        "description": "Load four item details and playback inventories with a 150-ms optional server-rating cache endpoint.",
        "counters": ["items", "playbackItems", "nativeRequests", "playbackRequests", "cacheRequests"],
    },
    "mobile-video-glow-hd": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "LiveTVPreviewPresentationTests/testPerformanceHDVideoGlow",
        "file": "Tests/iOSPresentationTests/LiveTVPreviewPresentationTests.swift",
        "description": "Play 1080p30 synthetic video with light preview color sampling; require advancing playback and bounded completed samples.",
        "counters": ["players", "visiblePreviews", "windowMilliseconds"],
    },
    "mobile-video-glow-hd-disabled": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "LiveTVPreviewPresentationTests/testPerformanceHDVideoWithoutGlow",
        "file": "Tests/iOSPresentationTests/LiveTVPreviewPresentationTests.swift",
        "description": "Play the same 1080p30 fixture without glow as the sampling-cost control.",
        "counters": ["players", "visiblePreviews", "windowMilliseconds"],
    },
    "mobile-video-glow": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "LiveTVPreviewPresentationTests/testPerformanceLightVideoPreview",
        "file": "Tests/iOSPresentationTests/LiveTVPreviewPresentationTests.swift",
        "description": "Play the native synthetic video in a visible light-mode preview with surrounding glow over 2.3-second windows; require advancing playback and one retained surface.",
        "counters": ["players", "visiblePreviews", "windowMilliseconds"],
    },
    "live-tv-schedule-capture": {
        "suite": "core", "target": "AppRuntimeTests",
        "test": "LiveTVPortableCapturePerformanceTests/testPerformanceDefinitionOnlyCaptures",
        "file": "Tests/AppRuntimeTests/LiveTVPortableCapturePerformanceTests.swift",
        "description": "Capture 12,000 immutable schedule inputs, advance the published guide five times, then capture changed inputs.",
        "counters": ["captures", "fullSnapshotEncodes", "initialItems", "changedItems", "initialEncodedBytes"],
    },
    "guide-warm-saved-lineup": {
        "suite": "network", "target": "AppRuntimeTests",
        "test": "IPTVLineupProbeTests/testPerformanceWarmSavedLineup",
        "file": "Tests/AppRuntimeTests/IPTVLineupProbeTests.swift",
        "description": "Real account provider and encrypted XMLTV indexes: eight overlapping 256-channel windows from 6,000 committed channels and two feeds; fresh reader per sample, no HTTP in the measured windows.",
        "counters": ["rows", "httpRequests", "fullClientMaps", "providerIDMaps", "adapterMaps",
                     "projectionBuilds", "nonemptySourceQueries", "guideDownloads", "guideImports",
                     "firstWindowNanoseconds", "warmWindowsNanoseconds"],
    },
    "guide-first-viewport": {
        "suite": "network", "target": "ProviderIPTVTests",
        "test": "IPTVPerformanceProbeTests/testPerformanceFirstGuideViewport",
        "file": "Tests/ProviderIPTVTests/IPTVPerformanceProbeTests.swift",
        "description": "Time to real listings for the first 12 stations and the next 12, using a pinned Xtream-style lineup and a 48,000-programme guide.",
        "counters": ["guideBytes", "httpRequests", "downloadedBytes", "parseInvocations",
                     "retainedRows", "requestedChannels", "coldBatchNanoseconds", "warmBatchNanoseconds",
                     "indexedChannels"],
    },
    "guide-large-batches": {
        "suite": "network", "target": "ProviderIPTVTests",
        "test": "IPTVPerformanceProbeTests/testPerformanceLargeGuideBatches",
        "file": "Tests/ProviderIPTVTests/IPTVPerformanceProbeTests.swift",
        "description": "Cold indexed import and warm query: two 2,000-channel batches from one 6,000-channel, 48,000-programme XMLTV document.",
        "counters": ["guideBytes", "httpRequests", "downloadedBytes", "parseInvocations",
                     "retainedRows", "requestedChannels", "coldBatchNanoseconds", "warmBatchNanoseconds",
                     "indexedChannels"],
    },
    **{
        f"channels-live-{provider}": {
            "suite": "network", "target": "AppRuntimeTests", "explicitOnly": True,
            "test": f"LiveHomeContentTests/testPerformance{provider.title()}Channels",
            "file": "Tests/AppRuntimeTests/LiveLibraryChannelTests.swift",
            "description": "Authorized full library scan, automatic lineup, schedules and fresh SQLite snapshot publication.",
            "counters": ["requests", "responseBytes", "scanned", "eligible", "skipped", "channels",
                         "scanUs", "groupUs", "scheduleUs", "saveUs"],
        }
        for provider in ("jellyfin", "emby", "plex", "mixed")
    },
    "channels-live-silo": {
        "suite": "network", "target": "AppRuntimeTests", "explicitOnly": True,
        "test": "LiveHomeContentTests/testPerformanceSiloChannels",
        "file": "Tests/AppRuntimeTests/LiveLibraryChannelTests.swift",
        "description": "One authorized Silo generation logged separately, then measured reload and six-hour guide projection.",
        "counters": ["channels"],
    },
    "live-tv-channel-scan": {
        "suite": "core", "platforms": ["iOS"], "target": "FeatureLiveTVCoreTests",
        "test": "LiveTVChannelScanCoordinatorTests/testPerformanceChannelScanSaves",
        "file": "Tests/FeatureLiveTVCoreTests/LiveTVChannelScanCoordinatorTests.swift",
        "description": "Scan 10,000 channels with immediate synthetic results and the real saved-result store; measure the longest main-queue delay.",
        "counters": ["channels", "hidden", "longestMainDelayMicroseconds"],
    },
    "live-tv-large-lineup": {
        "suite": "core", "target": "FeatureLiveTVCoreTests",
        "test": "LiveTVLargeLineupPerformanceTests/testPerformanceLargeLineup",
        "file": "Tests/FeatureLiveTVCoreTests/LiveTVLargeLineupPerformanceTests.swift",
        "description": "Open a saved server lineup, type a search, fill guide batches and hide a channel with 30 and 41,000 channels; in-process provider, no HTTP or rendering.",
        "counters": [
            f"{name}{count}" for count in (30, 41_000) for name in (
                "openMicroseconds", "openStallMicroseconds", "searchMicroseconds",
                "searchSlowestKeyMicroseconds", "searchMatches", "programmeScopeMicroseconds",
                "guideBatchMicroseconds", "guideRepeatMicroseconds", "programmes", "hideChannelMicroseconds",
            )
        ],
    },
    "live-tv-schedule-sync": {
        "suite": "core", "target": "FeatureLiveTVCoreTests",
        "test": "LibraryChannelSyncSizeTests/testPerformanceLibrarySyncPayload",
        "file": "Tests/FeatureLiveTVCoreTests/LibraryChannelSyncSizeTests.swift",
        "description": "Plan five distinct channels from 4,000 films, refresh metadata spelling, and serialize preserved broadcast revisions.",
        "counters": ["channels", "snapshots", "snapshotItemReferences", "encodedSnapshotBytes"],
    },
    "poster-preview-admission": {
        "suite": "core", "target": "CoreUITests",
        "test": "PosterPreviewAdmissionTests/testPerformanceOverlappingPosterWindows",
        "file": "Tests/CoreUITests/PosterPreviewAdmissionTests.swift",
        "description": "Traverse 181 posters forward/backward with repeated overlapping windows across Jellyfin, Emby, Plex, and TMDB URLs.",
        "counters": ["candidateVisits", "distinctURLChecks", "queuedPreviews"],
    },
    "home-recommendation-navigation": {
        "suite": "network", "target": "ProviderJellyfinTests",
        "test": "JellyfinRecommendationPerformanceTests/testPerformanceHomeRecommendationNavigation",
        "file": "Tests/ProviderJellyfinTests/JellyfinRecommendationPerformanceTests.swift",
        "description": "Production recommendation decoding/mapping across Home, picker, preview and two-shelf browsing; 5-ms synthetic transport, exact ordered contents.",
        "counters": ["requests", "bytes", "items"],
    },
    **{
        f"tracker-history-{name}": {
            "suite": "network", "target": "CoreModelsTests",
            "test": f"TrackerHistoryPerformanceTests/test{method}",
            "file": "Tests/CoreModelsTests/TrackerHistoryPerformanceTests.swift",
            "description": f"Two concurrent indexed tracker-only catalogues, 10,020 titles each, with shelf replay. {detail}",
            "counters": ["requests", "titleBatches", "rosters", "matches", "replayRequests", "rateLimits", "timeouts"],
        }
        for name, method, detail in (
            ("large", "LargeLibraries", "Both servers healthy."),
            ("slow", "SlowServer", "One server delays every read by 5 ms."),
            ("throttled", "ThrottledServer", "One server rate limits the first title batch."),
            ("recovery", "PartialRecovery", "A delayed roster timeout and a late rate limit preserve verified matches."),
        )
    },
    "trakt-history-unchanged": {
        "suite": "network", "target": "TraktServiceTests",
        "test": "TraktHistorySnapshotTests/testPerformanceUnchangedCompleteHistory",
        "file": "Tests/TraktServiceTests/TraktHistorySnapshotTests.swift",
        "description": "Revalidate 100,000 complete Trakt watches in memory with one activity GET and no simulated network delay.",
        "counters": ["observations", "requests", "refreshMicros"],
    },
    "trakt-history-recovery": {
        "suite": "network", "target": "TraktServiceTests",
        "test": "TraktHistorySnapshotTests/testPerformanceLargeHistoryRecovery",
        "file": "Tests/TraktServiceTests/TraktHistorySnapshotTests.swift",
        "description": "Trakt totals change across 10,070 watches. Recover a pause, then refresh unchanged history with 12 ms per request.",
        "counters": ["coldRequests", "repeatRequests", "observations", "coldMicros", "repeatMicros"],
    },
    "tracker-upcoming-refresh": {
        "suite": "network", "target": "AppRuntimeTests",
        "test": "UpcomingFeedTests/testPerformanceTrackerUpcomingRefresh",
        "file": "Tests/AppRuntimeTests/UpcomingFeedTests.swift",
        "description": "Tracker Home and Upcoming, repeat visit and one episode update across 10,000 series and 10,000 plays.",
        "counters": ["catalogPages", "titleBatches", "rosters", "releases"],
    },
    "series-cached-watch-update": {
        "suite": "core", "target": "FeatureHomeCoreTests",
        "test": "SeriesWatchPerformanceTests/testWatchChangesAcrossCachedSeasons",
        "file": "Tests/FeatureHomeCoreTests/SeriesWatchPerformanceTests.swift",
        "description": "Mark a series watched and unwatched with 24 populated season caches; verify every episode after each change.",
        "counters": ["cachedSeasons", "cachedEpisodes"],
    },
    "home-single-collection-row": {
        "suite": "core", "target": "FeatureHomeCoreTests",
        "test": "CollectionSectionLoadingTests/testPerformanceSingleCollectionRow",
        "file": "Tests/FeatureHomeCoreTests/CollectionSectionLoadingTests.swift",
        "description": "Load a production authored Home row from a collection returning two items per page; verify twenty ordered items and bounded lookahead.",
        "counters": ["rows", "items", "requests"],
    },
    "home-multi-source-row": {
        "suite": "core", "target": "FeatureHomeCoreTests",
        "test": "HomeContentPagerTests/testPerformanceMultipleSources",
        "file": "Tests/FeatureHomeCoreTests/HomeContentPagerTests.swift",
        "description": "Load 21 unique cards from 2, 8 and 32 sources of 100,000 titles, with bounded parallel requests.",
        "counters": ["items", "requests", "fetched", "maximumConcurrent"],
    },
    **{
        f"home-network-{name}": {
            "suite": "network", "target": "AppRuntimeTests",
            "test": f"MultiServerNetworkPerformanceTests/testPerformance{method}",
            "file": "Tests/AppRuntimeTests/MultiServerNetworkPerformanceTests.swift",
            "description": "Production Home aggregation, navigation discovery and overlapping detail reads against independent loopback Jellyfin/Emby origins; all owned listeners stop after each sample.",
            "counters": [
                "servers", "libraries", "items", "failedAccounts", "wireRequests", "responseBytes",
                "peakServerRequests", "detailTransfers", "firstContentMicroseconds", "allContentMicroseconds",
                "detailMicroseconds", "maximumMainActorGapMicroseconds", "sampledPeakFootprintBytes",
            ],
        }
        for name, method in [
            ("one", "OneServer"), ("three", "ThreeServers"), ("ten", "TenServers"),
            ("twenty", "TwentyServers"), ("large", "LargeResponses"), ("adverse", "AdverseServers"),
        ]
    },
    "home-overlapping-source-browse": {
        "suite": "core", "target": "FeatureHomeCoreTests",
        "test": "HomeContentPagerTests/testPerformanceOverlappingSourcesBrowse",
        "file": "Tests/FeatureHomeCoreTests/HomeContentPagerTests.swift",
        "description": "Complete an eight-source browse of 1,600 overlapping records into 200 playable titles.",
        "counters": ["items", "requests", "fetched", "maximumConcurrent"],
    },
    "home-rapid-row-queries": {
        "suite": "network", "target": "FeatureHomeCoreTests",
        "test": "HomeContentPagerTests/testPerformanceRapidSavedRowQueries",
        "file": "Tests/FeatureHomeCoreTests/HomeContentPagerTests.swift",
        "description": "Cancel and replace four 20,000-title queries, filter mixed watch states, and measure main-actor scheduling.",
        "counters": ["items", "heartbeatTicks", "maximumMainActorGapNanoseconds"],
    },
    **{
        f"home-live-{provider}-queries": {
            "suite": "network", "target": "AppRuntimeTests", "explicitOnly": True,
            "test": f"LiveHomeContentTests/testPerformance{provider.title()}SavedQueries",
            "file": "Tests/AppRuntimeTests/LiveHomeContentTests.swift",
            "description": "Authorized real-server row inventory, eight sorts, watch/media filters and cancelled query replacement.",
            "counters": ["items", "sources", "pages", "datedItems", "releaseYearItems", "runtimeItems", "coldNanoseconds",
                         "warmEightQueriesNanoseconds", "maximumMainActorGapNanoseconds"],
        }
        for provider in ("jellyfin", "emby", "plex", "silo", "combined")
    },
    **{
        f"home-live-{provider}-row-filters": {
            "suite": "network", "target": "AppRuntimeTests", "explicitOnly": True,
            "test": f"LiveHomeContentTests/testPerformance{provider.title()}RowFilters",
            "file": "Tests/AppRuntimeTests/LiveHomeContentTests.swift",
            "description": "Check nine media/watch filter pairs and nine orderings on individual live sources, including native recent and Next Up shelves.",
            "counters": live_row_filter_counters(provider),
        }
        for provider in ("jellyfin", "emby", "plex")
    },
    **{
        f"home-live-{provider}-{strategy}-inventory": {
            "suite": "network", "target": "AppRuntimeTests", "explicitOnly": True,
            "test": f"LiveHomeContentTests/testPerformance{provider.title()}{strategy.title()}Inventory",
            "file": "Tests/AppRuntimeTests/LiveHomeContentTests.swift",
            "description": "Real-server eager/deferred comparison including full card fidelity, scrolling and sort changes.",
            "counters": ["items", "firstDisplayNanoseconds", "next180CardsNanoseconds", "eightSortsNanoseconds",
                         "maximumSortNanoseconds", "cachedReplayNanoseconds", "firstDisplayRequests",
                         "firstDisplayBytes", "totalRequests", "totalBytes"],
        }
        for provider in ("plex", "combined")
        for strategy in ("eager", "deferred")
    },
    "share-home-relaunch": {
        "suite": "network", "target": "ProviderShareTests",
        "test": "ShareProviderWatchTests/testPerformanceShareHomeRelaunch",
        "file": "Tests/ProviderShareTests/ShareHomeRowFilterTests.swift",
        "description": "Reopen a saved 10,000-movie share and load libraries, Continue Watching and Latest.",
        "counters": ["librariesUs", "continueWatchingUs", "latestUs", "cards"],
    },
    "share-home-row-filters": {
        "suite": "network", "target": "ProviderShareTests",
        "test": "ShareProviderWatchTests/testPerformanceShareHomeRowFilters",
        "file": "Tests/ProviderShareTests/ShareHomeRowFilterTests.swift",
        "description": "Check saved-row membership, ordering, cold previews and warm filter changes against indexed and file-backed share fixtures.",
        "counters": ["wrongQueries", "warmReads", "indexedListings"]
        + [row + suffix for row in ("Movies", "MoviesRecent", "TV", "TVRecent", "TVNext", "Anime", "AnimeRecent",
                                    "AnimeNext", "Files", "FilesRecent", "Personal", "PersonalRecent", "Mixed",
                                    "continueWatching", "comingSoon", "upcoming", "watchlist", "recentlyAdded")
           for suffix in ("DefaultUs", "ColdUs", "Wrong")]
        + [row + "Listings" for row in ("Files", "FilesRecent", "Personal", "PersonalRecent")]
        + [f"{media}-{status}{suffix}" for media in ("all", "movies", "shows")
           for status in ("all", "unwatched", "inProgress") for suffix in ("ColdMaxUs", "MaxUs")],
    },
    "home-saved-row-queries": {
        "suite": "network", "target": "FeatureHomeCoreTests",
        "test": "HomeContentPagerTests/testPerformanceSavedRowQueries",
        "file": "Tests/FeatureHomeCoreTests/HomeContentPagerTests.swift",
        "description": "Complete 20,000 custom-row titles, reuse inventory for four sorts, and apply a watch mutation.",
        "counters": ["items", "requests", "fetched", "coldNanoseconds",
                     "warmFourQueriesNanoseconds", "mutationNanoseconds"],
    },
    "collection-discovery": {
        "suite": "network", "target": "ProviderJellyfinTests",
        "test": "CollectionDiscoveryPerformanceTests/testPerformanceCollectionDiscovery",
        "file": "Tests/ProviderJellyfinTests/CollectionDiscoveryPerformanceTests.swift",
        "description": "Native listing of all 356 collections in one request, with 5-ms latency and no membership scans.",
        "counters": ["collections", "requests", "libraryRequests", "memberRequests", "firstItemsNanoseconds"],
    },
    "watchlist-artwork-rehydration": {
        "suite": "core", "target": "AppRuntimeTests",
        "test": "UniversalWatchlistMembershipTests/testPerformanceWatchlistArtworkRehydration",
        "file": "Tests/AppRuntimeTests/UniversalWatchlistMembershipTests.swift",
        "description": "Rehydrate 180 titles and 11,520 cast credits for each of Plex and Jellyfin through the live watchlist runtime.",
        "counters": ["items", "credits", "providers"],
    },
    "sync-unchanged": {
        "suite": "core", "target": "FeatureSyncCloudTests",
        "test": "CloudSyncPersistenceStateTests/testPerformanceUnchangedLedger",
        "file": "Tests/FeatureSyncCloudTests/CloudSyncPersistenceStateTests.swift",
        "description": "1,000 unchanged persistence checks over 10,000 records; then a real edit.",
        "counters": ["checks", "records", "persistenceCalls"],
    },
    "library-unchanged": {
        "suite": "core", "target": "ProviderShareTests",
        "test": "ShareScannerIncrementalTests/testPerformanceUnchangedLibrary",
        "file": "Tests/ProviderShareTests/ShareScannerIncrementalTests.swift",
        "description": "Warm incremental scan of 1,000 films; then verify a newly added file.",
        "counters": ["directoryListings", "assets", "inventoryUpdates"],
    },
    "multi-share-scanning": {
        "suite": "core", "target": "ProviderShareTests",
        "test": "ShareScanLifecycleTests/testPerformanceTwentyShareScans",
        "file": "Tests/ProviderShareTests/ShareScanLifecycleTests.swift",
        "description": "Twenty production share catalogs scan 3,840 files with synthetic 30-ms listings while cached reads and main-actor probes continue.",
        "counters": ["shares", "completedScans", "assets", "directoryListings", "peakListings",
                     "cachedReads", "maximumCachedReadMicroseconds", "mainActorSamples",
                     "mainActorMaxDelayMicroseconds"],
    },
    "catalog-import": {
        "suite": "core", "target": "ProviderIPTVTests",
        "test": "IPTVPerformanceProbeTests/testPerformanceCatalogImport",
        "file": "Tests/ProviderIPTVTests/IPTVPerformanceProbeTests.swift",
        "description": "Fresh local SQLite import of 10,000 generated records per sample.",
        "counters": ["records"],
    },
    "catalog-refresh-reads": {
        "suite": "network", "target": "ProviderIPTVTests",
        "test": "IPTVPerformanceProbeTests/testPerformanceCatalogRefreshReads",
        "file": "Tests/ProviderIPTVTests/IPTVPerformanceProbeTests.swift",
        "description": "50,000-channel import, unchanged refresh and one-percent refresh while channel lookups continue; synthetic in-process HTTP.",
        "counters": ["channels", "reads", "longestReadMicroseconds", "coldImportMicroseconds", "coldCommitMicroseconds",
                     "unchangedRefreshMicroseconds", "unchangedCommitMicroseconds",
                     "changedRefreshMicroseconds", "changedCommitMicroseconds"],
    },
    "catalog-cached-refresh": {
        "suite": "network", "target": "ProviderIPTVTests",
        "test": "IPTVPerformanceProbeTests/testPerformanceCachedPlaylistRefresh",
        "file": "Tests/ProviderIPTVTests/IPTVPerformanceProbeTests.swift",
        "description": "1,000-channel loopback import, then held expired-catalog refresh; cached reads must not await replacement.",
        "counters": ["channels", "cachedReads", "replacementChannels", "httpRequests", "refreshRequests",
                     "coldForegroundNanoseconds", "cachedForegroundNanoseconds"],
    },
    "network-file-read-ahead": {
        "suite": "network", "target": "EnginePlozzigenTests",
        "test": "TransportReadAheadPerformanceTests/testPerformanceRandomAndSequentialReads",
        "file": "Tests/EnginePlozzigenTests/TransportReadAheadPerformanceTests.swift",
        "description": "Four sparse disc-metadata probes then 64 MiB sequential playback through the production reader; 5-ms synthetic request latency.",
        "counters": ["metadataReads", "consumedBytes", "transportReads", "transportBytes", "largestRequest"],
    },
    "disc-probe-cache": {
        "suite": "network", "target": "EnginePlozzigenTests",
        "test": "TransportReadAheadPerformanceTests/testPerformanceRepeatedDiscMetadataProbes",
        "file": "Tests/EnginePlozzigenTests/TransportReadAheadPerformanceTests.swift",
        "description": "Twenty-one scattered, overlapping disc metadata probes through the production reader; 5-ms synthetic request latency.",
        "counters": ["metadataReads", "transportReads", "transportBytes", "largestRequest"],
    },
    "http-response-assembly": {
        "suite": "network", "target": "MediaTransportHTTPTests",
        "test": "TransportResponsePerformanceTests/testPerformanceChunkedResponseAssembly",
        "file": "Tests/MediaTransportHTTPTests/TransportResponsePerformanceTests.swift",
        "description": "Assemble and verify a 32 MiB HTTP body delivered in 16 KiB callbacks through the production session delegate.",
        "counters": ["responseBytes", "callbacks"],
    },
    "webdav-playback-window": {
        "suite": "network", "target": "MediaTransportWebDAVTests",
        "test": "WebDAVMediaTransportTests/testPerformancePlaybackWindow",
        "file": "Tests/MediaTransportWebDAVTests/WebDAVMediaTransportTests.swift",
        "description": "Read and verify a 32 MiB production WebDAV window with synthetic per-connection delivery delay.",
        "counters": ["consumedBytes", "transportReads"],
    },
    "webdav-paced-playback": {
        "suite": "network", "target": "EnginePlozzigenTests",
        "test": "TransportReadAheadPerformanceTests/testPerformancePacedWebDAVPlayback",
        "file": "Tests/EnginePlozzigenTests/TransportReadAheadPerformanceTests.swift",
        "description": "Consume 128 MiB through the production WebDAV reader at 32 MiB/s with synthetic 100-ms request latency and bounded transfer delay.",
        "counters": ["consumedBytes", "requestedRangeBytes", "cachedProbes", "transportReads", "readerWaitNanoseconds"],
    },
    "webdav-cached-seeks": {
        "suite": "network", "target": "EnginePlozzigenTests",
        "test": "TransportReadAheadPerformanceTests/testPerformanceCachedWebDAVSeeks",
        "file": "Tests/EnginePlozzigenTests/TransportReadAheadPerformanceTests.swift",
        "description": "Paced 128 MiB WebDAV consumption with 31 cached back-and-forth probes; count cancelled/repeated range requests.",
        "counters": ["consumedBytes", "requestedRangeBytes", "cachedProbes", "transportReads", "readerWaitNanoseconds"],
    },
    "diagnostics-disabled": {
        "suite": "diagnostics", "target": "CoreModelsTests",
        "test": "PerformanceDiagnosticsProbeTests/testPerformanceDisabledOperations",
        "file": "Tests/CoreModelsTests/PerformanceDiagnosticsProbeTests.swift",
        "description": "10,000 begin/finish attempts with diagnostic consent disabled.",
        "counters": ["attempts", "accepted", "retained", "dropped"],
    },
    "diagnostics-enabled": {
        "suite": "diagnostics", "target": "CoreModelsTests",
        "test": "PerformanceDiagnosticsProbeTests/testPerformanceEnabledOperations",
        "file": "Tests/CoreModelsTests/PerformanceDiagnosticsProbeTests.swift",
        "description": "10,000 recorded operations with fixed in-memory retention; no Sentry upload.",
        "counters": ["attempts", "accepted", "retained", "dropped"],
    },
    "diagnostics-snapshot": {
        "suite": "diagnostics", "target": "CoreModelsTests",
        "test": "PerformanceDiagnosticsProbeTests/testPerformanceSnapshotSerialization",
        "file": "Tests/CoreModelsTests/PerformanceDiagnosticsProbeTests.swift",
        "description": "100 full bounded snapshots including serialization at event-capture boundaries.",
        "counters": ["snapshots", "records", "serializedBytes"],
    },
    "playback-journal-disabled": {
        "suite": "diagnostics", "target": "CoreModelsTests",
        "test": "PerformanceDiagnosticsProbeTests/testPerformancePlaybackJournalDisabled",
        "file": "Tests/CoreModelsTests/PerformanceDiagnosticsProbeTests.swift",
        "description": "10,000 lifecycle notifications without recording; control for journal overhead.",
        "counters": ["notifications", "retained", "discarded", "persistedBytes", "enqueueMicroseconds"],
    },
    "playback-journal-enabled": {
        "suite": "diagnostics", "target": "CoreModelsTests",
        "test": "PerformanceDiagnosticsProbeTests/testPerformancePlaybackJournalEnabled",
        "file": "Tests/CoreModelsTests/PerformanceDiagnosticsProbeTests.swift",
        "description": "The same notifications with bounded recording and completed encoding/persistence.",
        "counters": ["notifications", "retained", "discarded", "persistedBytes", "enqueueMicroseconds"],
    },
    "player-card-first-visits": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "PlayerEpisodeArtworkHostedTests/testPerformancePlayerCardFirstVisits",
        "file": "Tests/FocusIntegrationTests/PlayerEpisodeArtworkHostedTests.swift",
        "description": "Fresh controls hierarchy per sample; first Info/Chapters/Cast visits with native focus and populated card checks, no video decoding.",
        "counters": ["freshHierarchies", "firstVisits", "infoMaxMainActorGapMicroseconds",
                     "chaptersFocusUpdateMicroseconds", "chaptersMaxMainActorGapMicroseconds",
                     "castFocusUpdateMicroseconds", "castMaxMainActorGapMicroseconds"],
        "timing": ["cpuMilliseconds"],
    },
    **{
        f"player-continue-watching-{mode}": {
            "suite": "ui", "platforms": ["tvOS"],
            "test": f"PlayerEpisodeArtworkHostedTests/testPerformanceContinueWatching{method}",
            "file": "Tests/FocusIntegrationTests/PlayerEpisodeArtworkHostedTests.swift",
            "description": "Fresh production controls, 180 Home items across twelve accounts, transport reveal and native tab round trips; no decoding or remote artwork.",
            "counters": ["items", "tabVisits", "providerRequests", "snapshotReads", "revealSnapshotReads",
                         "revealMicroseconds", "revealMaxMainActorGapMicroseconds",
                         "focusUpdateMicroseconds", "navigationMaxMainActorGapMicroseconds"],
            "timing": ["cpuMilliseconds"],
        }
        for mode, method in (("controls", "Controls"), ("disabled", "Disabled"))
    },
    "player-controls-cold-reveal": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "PlayerControlsRevealPerformanceTests/testPerformanceColdControlsReveal",
        "file": "Tests/FocusIntegrationTests/PlayerControlsRevealPerformanceTests.swift",
        "description": "Fresh production controls hierarchy per sample, with three reveals and first/last main-actor gaps; warm process, no decoding.",
        "counters": ["freshHierarchies", "reveals", "firstRevealMaxMainActorGapMicroseconds",
                     "lastRevealMaxMainActorGapMicroseconds", "cardOpens", "cardOpenMaxMainActorGapMicroseconds"],
        "timing": ["cpuMilliseconds"],
    },
    "player-controls-first-card": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "PlayerControlsRevealPerformanceTests/testPerformanceFirstInfoCard",
        "file": "Tests/FocusIntegrationTests/PlayerControlsRevealPerformanceTests.swift",
        "description": "Fresh controls hierarchy, three reveals and first Info card opening; checks deferred-work cost and focus readiness.",
        "counters": ["freshHierarchies", "reveals", "firstRevealMaxMainActorGapMicroseconds",
                     "lastRevealMaxMainActorGapMicroseconds", "cardOpens", "cardOpenMaxMainActorGapMicroseconds"],
        "timing": ["cpuMilliseconds"],
    },
    "player-controls-reveal": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "PlayerControlsRevealPerformanceTests/testPerformanceControlsReveal",
        "file": "Tests/FocusIntegrationTests/PlayerControlsRevealPerformanceTests.swift",
        "description": "Four reveals of production transport controls with immediate preference reads; no video decoding.",
        "counters": ["reveals", "preferenceReads", "mainThreadReads", "maxMainActorGapMicroseconds"],
        "timing": ["cpuMilliseconds"],
    },
    "player-controls-reveal-contended": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "PlayerControlsRevealPerformanceTests/testPerformanceControlsRevealWithContendedPreferences",
        "file": "Tests/FocusIntegrationTests/PlayerControlsRevealPerformanceTests.swift",
        "description": "The same controls with a controlled 180-ms synchronous preference read; heartbeat gaps are not rendered FPS or remux decoding.",
        "counters": ["reveals", "preferenceReads", "mainThreadReads", "maxMainActorGapMicroseconds"],
        "timing": ["cpuMilliseconds"],
    },
    "player-controls-hidden-clock": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "PlayerControlsClockPerformanceTests/testPerformanceHiddenClock",
        "file": "Tests/FocusIntegrationTests/PlayerControlsClockPerformanceTests.swift",
        "description": "Mounted, hidden TV transport with 32 playback-clock updates at the production 250-ms cadence; no decoding.",
        "counters": ["ticks", "clockUpdates", "controlsVisible", "observationMilliseconds"],
        "timing": ["cpuMilliseconds"],
    },
    "player-controls-hidden-static": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "PlayerControlsClockPerformanceTests/testPerformanceHiddenStatic",
        "file": "Tests/FocusIntegrationTests/PlayerControlsClockPerformanceTests.swift",
        "description": "The same mounted, hidden transport and eight-second observation without clock mutations; an idle control.",
        "counters": ["ticks", "clockUpdates", "controlsVisible", "observationMilliseconds"],
        "timing": ["cpuMilliseconds"],
    },
    "player-controls-visible-clock": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "PlayerControlsClockPerformanceTests/testPerformanceVisibleClock",
        "file": "Tests/FocusIntegrationTests/PlayerControlsClockPerformanceTests.swift",
        "description": "The same 32 clock updates with visible TV transport; measures app-process CPU, not GPU cost or rendered FPS.",
        "counters": ["ticks", "clockUpdates", "controlsVisible", "observationMilliseconds"],
        "timing": ["cpuMilliseconds"],
    },
    "skeletons-idle": {
        "suite": "ui", "test": "ShimmerPerformanceTests/testPerformanceLoadingCards",
        "file": "Tests/PerformancePresentationSupport/ShimmerPerformanceTests.swift",
        "description": "Observe 24 production loading cards over complete 2.3-second shimmer cycles; verify visible motion outside the measurement.",
        "counters": ["placeholders", "observationMilliseconds"], "timing": ["cpuMilliseconds"],
    },
    "skeletons-static": {
        "suite": "ui", "test": "ShimmerPerformanceTests/testPerformanceStaticCards",
        "file": "Tests/PerformancePresentationSupport/ShimmerPerformanceTests.swift",
        "description": "The same 24 loading cards with implicit animations disabled; verify stable pixels before measuring idle CPU.",
        "counters": ["placeholders", "observationMilliseconds"], "timing": ["cpuMilliseconds"],
    },
    "artwork-first-paint": {
        "suite": "ui", "explicitOnly": True,
        "test": "ArtworkStabilityHostedTests/testPerformanceFirstPaintAndLateMetadata",
        "file": "Tests/PerformancePresentationSupport/ArtworkStabilityHostedTests.swift",
        "description": "Mount production artwork with a 150-ms preferred-source lookup and twelve late candidate updates; local generated images, not live provider latency.",
        "counters": ["mountedImages", "metadataUpdates", "sourceLookups", "distinctSelections", "firstPaintMicroseconds"],
        "timing": ["wallMilliseconds", "cpuMilliseconds"],
    },
    "cards-idle": {
        "suite": "ui", "test": "CardPerformanceTests/testPerformanceIdle",
        "file": "Tests/PerformancePresentationSupport/CardPerformanceTests.swift",
        "description": "Settled production media rows, 500 ms idle windows; not whole-app idle.",
        "counters": ["cardInputBuilds"], "timing": ["cpuMilliseconds"],
    },
    "cards-scroll": {
        "suite": "ui", "test": "CardPerformanceTests/testPerformanceScroll",
        "file": "Tests/PerformancePresentationSupport/CardPerformanceTests.swift",
        "description": "Programmatic traversal of mounted production media rows; not hardware frame pacing.",
        "counters": ["scrolls"],
    },
    "see-all-grid-scroll": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "HomeRowArrangementHostedTests/testPerformanceSeeAllGridTraversal",
        "file": "Tests/HomePresentationSupport/HomeRowArrangementHostedTests.swift",
        "description": "Traverse a 24-row production See All grid down and back; verify both end cards are visible and focusable.",
        "counters": ["scrolls", "titles"],
    },
    "library-poster-composition": {
        "suite": "core", "platforms": ["tvOS"], "explicitOnly": True, "target": "CoreUITests",
        "test": "NativeLibraryPosterBitmapTests/testPerformanceUncachedLibraryPosters",
        "file": "Tests/CoreUITests/NativeLibraryPosterBitmapTests.swift",
        "description": "Compose 60 uncached library posters: a third each unmarked, watched and in progress.",
        "counters": ["posters", "mainIndicatorRenders", "mainThreadMicroseconds"],
    },
    "cards-lifecycle": {
        "suite": "ui", "test": "CardPerformanceTests/testPerformanceLifecycle",
        "file": "Tests/PerformancePresentationSupport/CardPerformanceTests.swift",
        "description": "Repeated mount/unmount; weak host and view checks must release.",
        "counters": ["cycles", "survivingHosts"],
    },
    "cards-lifecycle-soak": {
        "suite": "ui", "explicitOnly": True, "isolatedProcess": True,
        "test": "CardPerformanceTests/testPerformanceLifecycleSoak",
        "file": "Tests/PerformancePresentationSupport/CardPerformanceTests.swift",
        "description": "180 production-row mount/unmount cycles in a fresh test process, including 30 discarded warmup cycles; weak hosts and views must release.",
        "counters": ["cycles", "survivingHosts"],
    },
    "home-focus-discovery": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "HomeLayoutInvalidationPerformanceTests/testPerformanceShowcaseFocusDiscovery",
        "file": "Tests/FocusIntegrationTests/HomeLayoutInvalidationPerformanceTests.swift",
        "description": "24 actual native focus changes across production Showcase rows; count gutter discovery scans and container queries.",
        "counters": ["focusMoves", "rowScans", "containerQueries"],
    },
    "home-artwork-layout": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "HomeLayoutInvalidationPerformanceTests/testPerformanceArtworkPublicationLayout",
        "file": "Tests/FocusIntegrationTests/HomeLayoutInvalidationPerformanceTests.swift",
        "description": "Production Showcase artwork changes across eight populated rows; observe nested sizing and placement.",
        "counters": ["artworkPublications", "backgroundSamples", "paletteUpdates",
                     "rowContentSizeQueries", "rowContentPlacements", "cardInputBuilds",
                     "outerHostLayoutPasses"] + HOME_HOST_FITTING_COUNTERS,
    },
    "home-artwork-layout-duplicate": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "HomeLayoutInvalidationPerformanceTests/testPerformanceDuplicateArtworkPublicationLayout",
        "file": "Tests/FocusIntegrationTests/HomeLayoutInvalidationPerformanceTests.swift",
        "description": "Repeat the same Showcase artwork report; verify duplicate suppression and downstream layout work.",
        "counters": ["artworkPublications", "backgroundSamples", "paletteUpdates",
                     "rowContentSizeQueries", "rowContentPlacements", "cardInputBuilds",
                     "outerHostLayoutPasses"] + HOME_HOST_FITTING_COUNTERS,
    },
    "home-artwork-layout-cold": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "HomeLayoutInvalidationPerformanceTests/testPerformanceColdHomeArtworkLayout",
        "file": "Tests/FocusIntegrationTests/HomeLayoutInvalidationPerformanceTests.swift",
        "description": "New Home view graph with warm artwork; observe actual nested host fitting and automatic artwork publication.",
        "counters": ["realizedArtworkHosts", "rowContentSizeQueries", "rowContentPlacements",
                     "cardInputBuilds", "outerHostLayoutPasses"] + HOME_HOST_FITTING_COUNTERS,
    },
    **{
        f"showcase-enrichment-{provider}": {
            "suite": "ui", "platforms": ["tvOS"],
            "test": f"ShowcaseEnrichmentPerformanceTests/test{provider.title()}",
            "file": "Tests/FocusIntegrationTests/ShowcaseEnrichmentPerformanceTests.swift",
            "description": "Showcase row enrichment with production providers and in-memory HTTP; refocus, Play, carousel and non-series controls.",
            "counters": ["showcaseItemDetails", "showcaseSeriesChildren", "showcaseSeasonChildren",
                         "warmRefocusRequests", "selectedSeriesPlayRequests", "carouselRequests", "movieAndEpisodeRequests"],
        } for provider in ("jellyfin", "emby", "plex")
    },
    "home-series-artwork-identity": {
        "suite": "ui",
        "test": "HomeMetadataPerformanceTests/testPerformanceSeriesArtworkIdentity",
        "file": "Tests/PerformancePresentationSupport/HomeMetadataPerformanceTests.swift",
        "description": "Four complete identity passes over 408 metadata-bearing movie/episode artwork sources; no network or rendering.",
        "counters": ["items", "identities", "identityBytes"],
    },
    "home-continue-watching-refresh": {
        "suite": "ui", "test": "HomeMetadataPerformanceTests/testPerformanceContinueWatchingRefresh",
        "file": "Tests/PerformancePresentationSupport/HomeMetadataPerformanceTests.swift",
        "description": "Revalidate eight Continue Watching titles while Recently Added takes 400 ms; measure model publication and complete all requests.",
        "counters": ["providerRequests", "continueWatchingItems", "continueWatchingMicroseconds",
                     "allContentMicroseconds"],
    },
    "home-metadata-publication": {
        "suite": "ui", "test": "HomeMetadataPerformanceTests/testPerformanceHomeMetadataPublication",
        "file": "Tests/PerformancePresentationSupport/HomeMetadataPerformanceTests.swift",
        "description": "Silent Home reloads with independently decoded equal media metadata; observe publication and persistence.",
        "counters": ["refreshes", "providerRequests", "snapshotSaves", "contentPublications",
                     "stateNotifications", "continueWatchingItems", "metadataPeople",
                     "mainActorSchedulingSamples", "mainActorMaxSchedulingDelayMicroseconds"],
    },
    "home-observed-metadata-publication": {
        "suite": "ui", "test": "HomeMetadataPerformanceTests/testPerformanceObservedHomeMetadataPublication",
        "file": "Tests/PerformancePresentationSupport/HomeMetadataPerformanceTests.swift",
        "description": "Changed Home metadata published to an observing production media row; verify completed visible updates.",
        "counters": ["refreshes", "providerRequests", "snapshotSaves", "contentPublications",
                     "stateNotifications", "continueWatchingItems", "metadataPeople",
                     "mainActorSchedulingSamples", "mainActorMaxSchedulingDelayMicroseconds",
                     "observedRowUpdates", "parentBodies", "cardInputBuilds"],
    },
    "home-observed-metadata-diagnostics": {
        "suite": "ui", "test": "HomeMetadataPerformanceTests/testPerformanceObservedHomeMetadataWithDiagnostics",
        "file": "Tests/PerformancePresentationSupport/HomeMetadataPerformanceTests.swift",
        "description": "The same observed Home publication workload with bounded diagnostics enabled; no Sentry upload.",
        "counters": ["refreshes", "providerRequests", "snapshotSaves", "contentPublications",
                     "stateNotifications", "continueWatchingItems", "metadataPeople",
                     "mainActorSchedulingSamples", "mainActorMaxSchedulingDelayMicroseconds",
                     "observedRowUpdates", "parentBodies", "cardInputBuilds"],
    },
    "home-multi-source-presentation": {
        "suite": "ui", "test": "HomeMetadataPerformanceTests/testPerformanceMultiSourceRowPresentation",
        "file": "Tests/PerformancePresentationSupport/HomeMetadataPerformanceTests.swift",
        "description": "Update the mounted production row with 20 titles merged from eight sources and 640 metadata credits.",
        "counters": ["rootUpdates", "parentBodies", "cardInputBuilds", "rowItems", "metadataPeople"],
    },
    "home-row-metadata-updates": {
        "suite": "ui", "test": "HomeMetadataPerformanceTests/testPerformanceProductionRowMetadataUpdates",
        "file": "Tests/PerformancePresentationSupport/HomeMetadataPerformanceTests.swift",
        "description": "Production media-row updates alternating independently decoded equal snapshots.",
        "counters": ["rootUpdates", "parentBodies", "cardInputBuilds", "rowItems", "metadataPeople"],
    },
    "home-row-metadata-reuse": {
        "suite": "ui", "test": "HomeMetadataPerformanceTests/testPerformanceProductionRowMetadataReuse",
        "file": "Tests/PerformancePresentationSupport/HomeMetadataPerformanceTests.swift",
        "description": "Production media-row updates reusing existing media values with complete metadata.",
        "counters": ["rootUpdates", "parentBodies", "cardInputBuilds", "rowItems", "metadataPeople"],
    },
    "mobile-home-card-routing": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "HomeCardRoutingTests/testPerformanceHomeCardUpdates",
        "file": "Tests/iOSPresentationTests/HomeCardRoutingTests.swift",
        "description": "Update 24 production mobile Home cards against a four-source identity index without activating a card.",
        "counters": ["rootUpdates", "cards", "sourceResolutions", "observedRevision"],
    },
    "mobile-home-rail-prefetch": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "HomeRailPrefetchPerformanceTests/testPerformanceRepeatedRailUpdates",
        "file": "Tests/iOSPresentationTests/HomeRailPrefetchPerformanceTests.swift",
        "description": "Update a production mobile Continue Watching rail 24 times with 180 episodes across twelve synthetic source identities and cached artwork.",
        "counters": ["rootUpdates", "items", "accounts", "seriesSourceBuilds"],
    },
    "mobile-home-multi-server-loading": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "HomeMultiServerLoadingTests/testPerformanceHomeLoadingAcrossTwentyServers",
        "file": "Tests/iOSPresentationTests/HomeMultiServerLoadingTests.swift",
        "description": "Load forty production Home rows from twenty synthetic providers while scrolling; require all 800 items and completed navigation.",
        "counters": ["servers", "loadedRows", "items", "providerRequests", "scrollTargets",
                     "maxMainActorGapMicroseconds"],
    },
    **{f"mobile-home-{count}-server-startup-scroll": {
        "suite": "ui", "platforms": ["iOS"],
        "test": f"HomeMultiServerLoadingTests/testPerformanceScrollingWhile{method}",
        "file": "Tests/iOSPresentationTests/HomeMultiServerLoadingTests.swift",
        "description": f"Traverse Home while {count} staggered providers fill their rows; verify every request, item and completed navigation.",
        "counters": ["servers", "loadedRows", "items", "providerRequests", "scrollTargets",
                     "loadingScrollTargets", "finishedRowsWhileScrolling", "maxMainActorGapMicroseconds",
                     "scrollCPUTimeMicroseconds", "scrollWallMicroseconds",
                     "firstRowMicroseconds", "allRowsMicroseconds", "scrollableDistancePoints"],
    } for count, method in [
        ("one", "OneServerLoads"), ("three", "ThreeServersLoad"), ("ten", "TenServersLoad")
    ]},
    "mobile-home-multi-server-startup-scroll": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "HomeMultiServerLoadingTests/testPerformanceScrollingWhileTwentyServersLoad",
        "file": "Tests/iOSPresentationTests/HomeMultiServerLoadingTests.swift",
        "description": "Traverse the whole Home page while twenty staggered providers progressively fill forty rows; require completed content after scrolling.",
        "counters": ["servers", "loadedRows", "items", "providerRequests", "scrollTargets",
                     "loadingScrollTargets", "finishedRowsWhileScrolling", "maxMainActorGapMicroseconds",
                     "scrollCPUTimeMicroseconds", "scrollWallMicroseconds",
                     "firstRowMicroseconds", "allRowsMicroseconds", "scrollableDistancePoints"],
    },
    "mobile-home-library-row-comparison": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "HomeLoadingLayoutTests/testPerformanceLibraryRowComparison",
        "file": "Tests/iOSPresentationTests/HomeLoadingLayoutTests.swift",
        "description": "Compare production library-row inputs with independently decoded complete metadata; preserve deep changes and owner scope.",
        "counters": ["comparisons", "items", "metadataPeople"],
    },
    "mobile-home-multi-server-scroll": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "HomeMultiServerLoadingTests/testPerformanceScrollingAcrossTwentyServers",
        "file": "Tests/iOSPresentationTests/HomeMultiServerLoadingTests.swift",
        "description": "Load forty Home rows with cached artwork then traverse the complete page in both directions.",
        "counters": ["servers", "loadedRows", "items", "providerRequests", "scrollTargets",
                     "scrollCPUTimeMicroseconds", "scrollWallMicroseconds", "maxMainActorGapMicroseconds"],
    },
    "mobile-home-loading-scroll": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "HomeLoadingLayoutTests/testPerformanceLoadingWhileScrolling",
        "file": "Tests/iOSPresentationTests/HomeLoadingLayoutTests.swift",
        "description": "Replace eight production Home skeleton rails during animated vertical scrolling; verify completed loading, scroll targets, and stable page height.",
        "counters": ["loadedRows", "scrollTargets", "itemsPerRow", "maximumPageHeightChangePoints"],
    },
    "mobile-preference-sync": {
        "suite": "ui",
        "platforms": ["iOS"],
        "test": "CloudConfigurationRefreshTests/testPerformancePreferenceSync",
        "file": "Tests/iOSPresentationTests/CloudConfigurationRefreshTests.swift",
        "description": "Apply 24 active/inactive preference batches through the mobile app model; count synchronous account, index and download invalidations.",
        "counters": ["batches", "appliedPreferences", "accountInvalidations", "indexResets", "downloadTransitions"],
    },
    "mobile-home-lifecycle": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "HomeModelLifetimeTests/testPerformanceRetiredHomeModels",
        "file": "Tests/iOSPresentationTests/HomeModelLifetimeTests.swift",
        "description": "Perform twenty profile switches per window; require retired Home, settings, and download models to release, then allow one second for queued work. Empty fixture accounts, not populated Home navigation.",
        "counters": ["replacements", "survivingModels"],
    },
    "mobile-profile-selection": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "ProfileSelectionPerformanceTests/testPerformanceProfileSelection",
        "file": "Tests/iOSPresentationTests/ProfileSelectionPerformanceTests.swift",
        "description": "Activate sixteen profiles through the mobile app model and verify current Plex PIN gating; measure synchronous selection separately from 5-ms fixture metadata.",
        "counters": ["selections", "selectionMicroseconds", "maxSelectionMicroseconds"],
    },
    "mobile-profile-library-selection": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "ProfileSelectionPerformanceTests/testPerformanceManyServerLibrarySelection",
        "file": "Tests/iOSPresentationTests/ProfileSelectionPerformanceTests.swift",
        "description": "Mounted profile Libraries page with twenty synthetic servers and 120 libraries; disable the first server and restore it by ID twice, then make twelve library-selection mutations.",
        "counters": ["servers", "libraries", "serverToggles", "libraryToggles",
                     "providerConstructions", "libraryRequests", "maxMainActorGapMicroseconds"],
    },
    "mobile-profile-library-shell": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "ProfileSelectionPerformanceTests/testPerformanceLibrarySelectionWithAppShell",
        "file": "Tests/iOSPresentationTests/ProfileSelectionPerformanceTests.swift",
        "description": "Full mobile root and profile setup Libraries cover with twenty synthetic servers; count covered Home feed requests during native server switches and library edits.",
        "counters": ["servers", "libraries", "serverToggles", "libraryToggles",
                     "homeRequests", "libraryRequests", "maxMainActorGapMicroseconds"],
    },
    "mobile-profile-picker-entrance": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "ProfilePickerPresentationTests/testPerformanceProfilePickerEntrance",
        "file": "Tests/iOSPresentationTests/ProfilePickerPresentationTests.swift",
        "description": "Mount the production sixteen-profile iPad picker and verify heading-first staging, a visible stagger, and settling within 1.5 seconds; measure fresh presentation, not process launch or hardware frame pacing.",
        "counters": ["profiles", "completedEntrances"],
    },
    "mobile-profile-pin-handoff": {
        "suite": "ui", "platforms": ["iOS"],
        "test": "ProfileSelectionPerformanceTests/testPerformanceLocalPINHandoff",
        "file": "Tests/iOSPresentationTests/ProfileSelectionPerformanceTests.swift",
        "description": "Unlock a local profile in a sixteen-profile household using the production verifier cost; measure verification duration and main-actor heartbeat gaps.",
        "counters": ["profiles", "verifierIterations", "verificationMicroseconds", "maxMainActorGapMicroseconds"],
    },
    "source-menu-version-presentation": {
        "suite": "ui",
        "test": "PlaybackSourceMenuPerformanceTests/testPerformanceVersionPresentation",
        "file": "Tests/PerformancePresentationSupport/PlaybackSourceMenuPerformanceTests.swift",
        "description": "Build actual source-menu version presentations, preserving every displayed title and supplemental fact.",
        "counters": ["versions", "menuUpdates", "presentedRows"],
    },
    "detail-selection-legacy": {
        "suite": "ui",
        "test": "PlaybackSourceMenuPerformanceTests/testPerformanceLegacyDetailSelectionComposition",
        "file": "Tests/PerformancePresentationSupport/PlaybackSourceMenuPerformanceTests.swift",
        "description": "Compose existing detail selection primitives as a same-binary control; verify exact picker and playback identities.",
        "counters": ["selections", "presentedVersions", "playTargets"],
    },
    "detail-selection-resolved": {
        "suite": "ui",
        "test": "PlaybackSourceMenuPerformanceTests/testPerformanceResolvedDetailSelectionComposition",
        "file": "Tests/PerformancePresentationSupport/PlaybackSourceMenuPerformanceTests.swift",
        "description": "Resolve identical detail picker and playback inputs through the shared composition; not a whole-detail startup measurement.",
        "counters": ["selections", "presentedVersions", "playTargets"],
    },
    "native-poster-composition": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "NativePosterCompositionTests/testPerformanceNativePosterComposition",
        "file": "Tests/FocusIntegrationTests/NativePosterCompositionTests.swift",
        "description": "Complete twelve native Home poster conversions, separating request latency from finished bitmap work.",
        "counters": ["completedPosters", "compositions", "mainThreadCompositions", "requestMicroseconds"],
    },
    "native-poster-indicators": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "NativePosterCompositionTests/testPerformanceNativePosterIndicatorReuse",
        "file": "Tests/FocusIntegrationTests/NativePosterCompositionTests.swift",
        "description": "Render 72 native poster foregrounds with three visible badges and changing playback progress.",
        "counters": ["completedOverlays", "distinctBitmaps"],
    },
    "portrait-reflection-cold": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "NativePosterCompositionTests/testPerformancePortraitReflectionPreparation",
        "file": "Tests/FocusIntegrationTests/NativePosterCompositionTests.swift",
        "description": "Prepare twelve Detailed portrait reflections through the native coordinator with cold geometry.",
        "counters": ["completedPosters", "maxPreparationMicroseconds"],
    },
    "portrait-reflection-warm": {
        "suite": "ui", "platforms": ["tvOS"],
        "test": "NativePosterCompositionTests/testPerformancePortraitReflectionReuse",
        "file": "Tests/FocusIntegrationTests/NativePosterCompositionTests.swift",
        "description": "Recreate 288 native portrait coordinators and require reuse of their twelve prepared reflection bitmaps.",
        "counters": ["requests", "reusedBitmaps"],
    },
    "runtime-matrix": {
        "suite": "matrix", "target": "AppRuntimeTests",
        "test": "LiveTVAutomaticChannelsRuntimeTests/testPerformanceConfigurationMatrix",
        "file": "Tests/AppRuntimeTests/LiveTVAutomaticChannelsRuntimeTests.swift",
        "description": "16 combinations: 1/4 providers x Plozz Channels x Live TV data x local cloud-sync processing.",
        "counters": ["providers", "automaticChannels", "liveTV", "cloudSync", "refreshes",
                     "providerRequests", "portableRecords", "persistenceCalls"],
        "reports": [f"runtime-p{p}-c{c}-l{l}-s{s}"
                    for p in (1, 4) for c in (0, 1) for l in (0, 1) for s in (0, 1)],
    },
}


class Failure(RuntimeError):
    pass


def load_module(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True, allow_nan=False) + "\n")


def select(suite, names, platform=None):
    if names:
        if suite:
            raise Failure("Choose --suite or --scenario, not both.")
        if len(names) != len(set(names)) or not set(names) <= SCENARIOS.keys():
            raise Failure("Unknown or duplicate scenario. Run 'list' for supported names.")
        if len(names) != 1 and any(SCENARIOS[name].get("isolatedProcess") for name in names):
            raise Failure("Isolated-process scenarios require one --scenario per run.")
        unsupported = [name for name in names
                       if platform and platform not in SCENARIOS[name].get("platforms", ("tvOS", "iOS"))]
        if unsupported:
            raise Failure(f"Scenarios not supported on {platform}: {', '.join(sorted(unsupported))}.")
        return sorted(names)
    return [name for name, spec in SCENARIOS.items()
            if (suite == "all" or spec["suite"] == (suite or "core"))
            and not spec.get("explicitOnly", False)
            and (not platform or platform in spec.get("platforms", ("tvOS", "iOS")))]


def expected_reports(names):
    return {report: spec for name in names for spec in [SCENARIOS[name]]
            for report in spec.get("reports", [name])}


def validate_report(report, spec):
    if (type(report.get("schema")) is not int or report["schema"] != SCHEMA
            or type(report.get("warmups")) is not int or report["warmups"] != 1):
        raise Failure("Invalid performance report schema/warmup count.")
    samples = report.get("samples")
    if not isinstance(samples, list) or len(samples) != SAMPLES:
        raise Failure(f"Expected exactly {SAMPLES} measured samples.")
    for index, sample in enumerate(samples):
        if not isinstance(sample, dict) or type(sample.get("iteration")) is not int or sample["iteration"] != index:
            raise Failure("Missing, duplicated or unordered measurement.")
        for key in METRICS:
            value = sample.get(key)
            if type(value) not in (int, float) or not math.isfinite(value):
                raise Failure(f"Missing/non-finite measurement: {key}.")
            if key != "residentDeltaBytes" and value < 0:
                raise Failure(f"Negative measurement: {key}.")
        counters = sample.get("counters")
        if "memory" in sample:
            memory = sample["memory"]
            if not isinstance(memory, dict) or set(memory) != set(MEMORY_METRICS):
                raise Failure("Incomplete process-memory snapshot.")
            if any(type(value) is not int or value < 0 for value in memory.values()):
                raise Failure("Process-memory snapshots must contain non-negative integers.")
        if not isinstance(counters, dict) or set(counters) != set(spec["counters"]):
            raise Failure("Missing or unexpected workload counters.")
        if any(type(value) is not int or value < 0 for value in counters.values()):
            raise Failure("Workload counters must be non-negative integers.")


def read_attachments(folder, expected):
    reports = {}
    for test in json.loads((folder / "manifest.json").read_text()):
        for attachment in test["attachments"]:
            name = attachment.get("suggestedHumanReadableName", "")
            if not name.startswith("plozz-performance-"):
                continue
            path = (folder / attachment["exportedFileName"]).resolve()
            if path.parent != folder.resolve():
                raise Failure("Attachment path escaped the run directory.")
            report = json.loads(path.read_text())
            scenario = report.get("scenario")
            if scenario not in expected or scenario in reports:
                raise Failure("Unexpected or duplicate scenario attachment.")
            validate_report(report, expected[scenario])
            reports[scenario] = report
    if set(reports) != set(expected):
        raise Failure(f"Incomplete performance evidence: expected {sorted(expected)}, got {sorted(reports)}.")
    return reports


def verify_summary(summary, count):
    fields = ("passedTests", "totalTestCount", "failedTests", "skippedTests", "expectedFailures")
    if not (all(type(summary.get(key)) is int for key in fields)
            and summary.get("result") == "Passed" and summary.get("passedTests") == count
            and summary.get("totalTestCount") == count
            and all(summary.get(key) == 0 for key in ("failedTests", "skippedTests", "expectedFailures"))
            and summary.get("testFailures") == []):
        raise Failure("XCTest did not pass exactly the selected tests, without skips or retries.")


def configure_scheme(tree):
    action = tree.getroot().find("TestAction")
    if action is None:
        raise Failure("Generated scheme has no TestAction.")
    action.set("buildConfiguration", "Debug")
    action.set("shouldUseLaunchSchemeArgsEnv", "NO")
    action.set("selectedDebuggerIdentifier", "")
    action.set("selectedLauncherIdentifier", "Xcode.IDEFoundation.Launcher.PosixSpawn")
    action.set("codeCoverageEnabled", "NO")
    old = action.find("EnvironmentVariables")
    if old is not None:
        action.remove(old)
    variables = ET.SubElement(action, "EnvironmentVariables")
    ET.SubElement(variables, "EnvironmentVariable", key="PLOZZ_PERFORMANCE", value="1", isEnabled="YES")
    for name in ("PLOZZ_JELLYFIN_HOME_BROKER", "PLOZZ_MUSIC_BROKER", "PLOZZ_LIVE_HOME_BROKER", "PLOZZ_SEERR_BROKER"):
        broker = os.environ.get(name)
        if not broker:
            continue
        parsed = urlparse(broker)
        if (parsed.scheme != "http" or parsed.hostname != "127.0.0.1" or not parsed.port
                or parsed.username or parsed.password or parsed.query or parsed.fragment):
            raise Failure("Live Home broker must be an explicit loopback HTTP URL without credentials or a query.")
        ET.SubElement(variables, "EnvironmentVariable", key=name,
                      value=broker, isEnabled="YES")
    return tree


def package_scheme(targets):
    root = ET.Element("Scheme", version="1.7")
    entries = ET.SubElement(ET.SubElement(root, "BuildAction", buildImplicitDependencies="YES"), "BuildActionEntries")
    tests = ET.SubElement(ET.SubElement(root, "TestAction"), "Testables")
    for target in sorted(targets):
        build = ET.SubElement(entries, "BuildActionEntry", buildForTesting="YES", buildForRunning="NO",
                              buildForProfiling="NO", buildForArchiving="NO", buildForAnalyzing="NO")
        test = ET.SubElement(tests, "TestableReference", skipped="NO")
        for parent in (build, test):
            ET.SubElement(parent, "BuildableReference", BuildableIdentifier="primary",
                          BlueprintIdentifier=target, BuildableName=target, BlueprintName=target,
                          ReferencedContainer="container:")
    return configure_scheme(ET.ElementTree(root))


def simulator_info(data, runtime_data, sim_id, platform):
    matches = [(runtime, device) for runtime, devices in data["devices"].items()
               for device in devices if device["udid"] == sim_id]
    if len(matches) != 1:
        raise Failure("The explicit UUID is not a local simulator; physical targets are prohibited.")
    runtime, device = matches[0]
    if not device.get("isAvailable") or not runtime.startswith(f"com.apple.CoreSimulator.SimRuntime.{platform}-"):
        raise Failure("Simulator is unavailable or does not match --platform.")
    runtimes = [row for row in runtime_data["runtimes"] if row["identifier"] == runtime]
    if len(runtimes) != 1 or not runtimes[0].get("buildversion") or not device.get("deviceTypeIdentifier"):
        raise Failure("Simulator runtime build/device type cannot be verified.")
    return {
        "runtime": runtime, "runtimeBuild": runtimes[0]["buildversion"],
        "deviceType": device["deviceTypeIdentifier"],
    }, device["state"]


def stop_owned(process):
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.killpg(process.pid, sig)
        except ProcessLookupError:
            pass
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass


def stack_sample_summary(path, pid):
    text = path.read_text()
    if not re.search(rf"^Process:\s+FocusHost \[{pid}\]$", text, re.MULTILINE):
        raise Failure("Stack sample belongs to a different process.")
    images_available = "\nBinary Images:" in text
    if "Call graph:\n" not in text or not (
        images_available or text.rstrip().endswith("Binary images description not available")
    ):
        raise Failure("Stack sample did not finalize.")
    thread = None
    frames = []
    background = []
    for line in text.split("Call graph:\n", 1)[1].splitlines():
        if line.startswith(("Total number in stack", "Sort by top of stack", "Binary Images:")):
            break
        header = re.match(r"^\s*\d+\s+(Thread_\S+.*)$", line)
        if header:
            thread = header[1]
            continue
        match = re.match(r"^[\s+!:|]*(\d+)\s+(.+)$", line)
        if thread and match:
            row = {"stackSamples": int(match[1]), "frame": match[2]}
            if "Main Thread" in thread or "com.apple.main-thread" in thread:
                frames.append(row)
            elif "(in FocusHost)" in row["frame"]:
                background.append(dict(row, thread=thread))
    if not frames:
        raise Failure("Stack sample has no main-thread frames.")
    return {
        "binaryImagesAvailable": images_available,
        "mainThreadFrames": sorted(frames, key=lambda row: row["stackSamples"], reverse=True)[:40],
        "appFrames": sorted((row for row in frames if "(in FocusHost)" in row["frame"]),
                            key=lambda row: row["stackSamples"], reverse=True)[:40],
        "backgroundAppFrames": sorted(background, key=lambda row: row["stackSamples"], reverse=True)[:40],
        "note": "Top 40 frames per list. Inclusive thread-stack samples include waiting; they are not CPU time or frame-latency measurements.",
    }


class Lane:
    def __init__(self, root, args, fds):
        self.root, self.args, self.fds = root, args, fds
        self.output = root / ".build/performance/runs" / uuid.uuid4().hex
        self.output.mkdir(parents=True, mode=0o700)
        self.deadline = time.monotonic() + args.timeout
        self.env = dict(os.environ, GIT_CONFIG_PARAMETERS="'safe.bareRepository=all'", PYTHONDONTWRITEBYTECODE="1")
        self.booted = False
        self.record = {"schema": SCHEMA, "status": "failed", "evidenceKind": "simulator",
                       "scenarios": args.names, "simulatorID": args.sim_id, "reports": {}}
        self.sequence = 0
        print(f"Performance evidence: {self.output}", flush=True)

    def command(self, label, argv, timeout=120, check=True, cleanup=False):
        budget = timeout if cleanup else min(timeout, self.deadline - time.monotonic())
        if budget <= 0:
            raise Failure("Whole-run deadline reached; no automatic retry or cleanup of build outputs.")
        self.sequence += 1
        stem = f"{self.sequence:02}-{label}"
        print(f"  {label}", flush=True)
        write_json(self.output / f"{stem}.command.json", argv)
        with (self.output / f"{stem}.log").open("xb") as out, (self.output / f"{stem}.err").open("xb") as err:
            process = subprocess.Popen(argv, cwd=self.root, env=self.env, stdout=out, stderr=err,
                                       pass_fds=self.fds, start_new_session=True)
            try:
                status = process.wait(timeout=budget)
            except BaseException:
                stop_owned(process)
                raise
        text = (self.output / f"{stem}.log").read_text()
        if check and status:
            raise Failure(f"{label} failed ({status}); inspect {stem}.log and .err.")
        return status, text

    def fingerprint(self, label):
        _, tracked = self.command(label + "-files", ["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"])
        hashes = {}
        for name in sorted(set(filter(None, tracked.split("\0")))):
            path = self.root / name
            if name.startswith(("Sources/", "Tests/", "tools/", "Config/", "App/", "Vendor/")) or name in ("Package.swift", "Package.resolved", "project.yml"):
                hashes[name] = hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else "deleted"
        return hashes

    def run_group(self, names, package_args, hosted):
        project = self.root / "Plozz.xcodeproj"
        saved = self.output / "Plozz.xcodeproj"
        target = "PlozzFocusTests" if self.args.platform == "tvOS" else "PlozziOSPresentationTests"
        scheme_name = "_PlozzPerformance_" + self.output.name + ("_ui" if hosted else "_core")
        if hosted:
            source = project / "xcshareddata/xcschemes" / f"{target}.xcscheme"
            tree = configure_scheme(ET.parse(source))
            if "subtitle-ass-long-text" in names:
                fixture = self.root / ".build/ass-online/long-text.ass"
                if not fixture.is_file() or hashlib.sha256(fixture.read_bytes()).hexdigest() != (
                    "f571757b034631035f609cf06cb3d19540932447c014df279cd8e7d108931efb"
                ):
                    raise Failure("Missing or changed JASSUB long-text.ass; see docs/performance-lab.md.")
                ET.SubElement(tree.getroot().find("TestAction/EnvironmentVariables"), "EnvironmentVariable",
                              key="PLOZZ_ASS_LONG_TEXT", value=str(fixture), isEnabled="YES")
            scheme = source.with_name(scheme_name + ".xcscheme")
        else:
            targets = {SCENARIOS[name]["target"] for name in names}
            tree = package_scheme(targets)
            scheme = self.root / ".swiftpm/xcode/xcshareddata/xcschemes" / f"{scheme_name}.xcscheme"
        folder = self.output / ("ui" if hosted else "core")
        folder.mkdir()
        try:
            scheme.parent.mkdir(parents=True, exist_ok=True)
            with scheme.open("xb") as stream:
                tree.write(stream, encoding="utf-8", xml_declaration=True)
            if not hosted and project.exists():
                if project.is_symlink():
                    raise Failure("Refusing to move a symlinked project.")
                project.rename(saved)
            selectors = [f"-only-testing:{target if hosted else SCENARIOS[name]['target']}/{SCENARIOS[name]['test']}" for name in names]
            command = [
                "xcodebuild", *(["-project", str(project)] if hosted else []), "-scheme", scheme_name,
                "-configuration", "Debug", "-destination", f"platform={self.args.platform} Simulator,id={self.args.sim_id}",
                "-parallel-testing-enabled", "NO", "-enableCodeCoverage", "NO",
                "-enableAddressSanitizer", "NO", "-enableThreadSanitizer", "NO",
                "-enableUndefinedBehaviorSanitizer", "NO",
                "-derivedDataPath", str(self.root / ".build/performance-derived-data" / self.args.platform / folder.name),
                *package_args, *selectors, *FLAGS,
            ]
            with host_build_slot(self.env, deadline=self.deadline) as slot_jobs_args:
                self.command(folder.name + "-build", [
                    *command, *shared_build_cache_args(self.env), *slot_jobs_args,
                    "build-for-testing", "-resultBundlePath", str(folder / "Build.xcresult"),
                ], self.args.timeout)
            status, _ = self.command(folder.name + "-test", [
                *command, "test-without-building", "-collect-test-diagnostics", "never",
                "-resultBundlePath", str(folder / "Test.xcresult"),
            ], self.args.timeout, check=False)
            _, raw = self.command(folder.name + "-summary", [
                "xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(folder / "Test.xcresult"),
            ])
            summary = json.loads(raw)
            write_json(folder / "summary.json", summary)
            verify_summary(summary, len(names))
            if status:
                raise Failure("A passing summary cannot override xcodebuild's failed exit.")
            self.command(folder.name + "-attachments", [
                "xcrun", "xcresulttool", "export", "attachments", "--path", str(folder / "Test.xcresult"),
                "--output-path", str(folder / "attachments"),
            ])
            return read_attachments(folder / "attachments", expected_reports(names))
        finally:
            signals = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
            handlers = {sig: signal.signal(sig, signal.SIG_IGN) for sig in signals}
            try:
                try:
                    if scheme.exists():
                        scheme.rename(folder / scheme.name)
                finally:
                    if saved.exists():
                        if os.path.lexists(project):
                            raise Failure(f"Project restoration conflict; original retained at {saved}.")
                        saved.rename(project)
            finally:
                for sig, handler in handlers.items():
                    signal.signal(sig, handler)

    def execute(self):
        try:
            self.command("architecture", [sys.executable, "tools/arch-guard.py"], timeout=300)
            self.command("test-hygiene", [sys.executable, "tools/test-hygiene.py"], timeout=300)
            _, devices = self.command("simulators", ["xcrun", "simctl", "list", "devices", "-j"])
            _, runtimes = self.command("runtimes", ["xcrun", "simctl", "list", "runtimes", "-j"])
            simulator, state = simulator_info(json.loads(devices), json.loads(runtimes), self.args.sim_id, self.args.platform)
            if state not in ("Booted", "Shutdown"):
                raise Failure("Simulator must be stably Booted or Shutdown.")
            profiling = getattr(self.args, "operation", "run") == "profile"
            if profiling and state != "Shutdown":
                raise Failure("Navigation profiling requires a shutdown owned simulator, not an existing app session.")
            self.booted = state == "Shutdown"
            self.command("simulator-start", ["xcrun", "simctl", "bootstatus", self.args.sim_id, "-b"], 300)
            self.command("generate-project", ["tools/generate-project.sh"])
            _, options = self.command("package-options", [
                "/bin/bash", "-ec", 'source tools/lib/swift-package-storage.sh; configure_plozz_package_resolution "$1"; '
                'printf "%s\\0" "${PACKAGE_RESOLUTION_ARGS[@]}"', "performance",
                str(self.root / ".build/package-workspaces/performance"),
            ])
            package_args = options.rstrip("\0").split("\0")
            if not package_args or package_args[0] != "-clonedSourcePackagesDirPath":
                raise Failure("Invalid package workspace arguments.")
            _, head = self.command("source-head", ["git", "rev-parse", "HEAD"])
            sources = self.fingerprint("before")
            fixture_paths = {name for name in sources if name.startswith("Tests/")}
            fixtures = {name: sources[name] for name in sorted(fixture_paths)}
            environment = dict(simulator, platform=self.args.platform, architecture=os.uname().machine,
                               flags=FLAGS, runnerHash=sources["tools/performance.py"])
            for key, command in {
                "xcode": ["xcodebuild", "-version"],
                "sdk": ["xcrun", "--sdk", "appletvsimulator" if self.args.platform == "tvOS" else "iphonesimulator", "--show-sdk-version"],
                "macOS": ["sw_vers", "-productVersion"],
                "hardware": ["sysctl", "-n", "hw.model", "hw.memsize", "hw.logicalcpu"],
            }.items():
                _, value = self.command(key, command)
                environment[key] = value.strip()
            self.record.update(environment=environment, source={"head": head.strip(), "files": sources},
                               fixtures=fixtures, startedAt=time.time(), hostLoadStart=list(os.getloadavg()))
            if profiling:
                self.record["evidenceKind"] = "simulator-navigation-profile"
            write_json(self.output / "result.json", self.record)
            if profiling:
                self.record["navigation"] = self.profile_navigation(package_args)
            else:
                for hosted in (False, True):
                    names = [name for name in self.args.names if (SCENARIOS[name]["suite"] == "ui") == hosted]
                    if names:
                        self.record["reports"].update(self.run_group(names, package_args, hosted))
            if sources != self.fingerprint("after"):
                raise Failure("Source changed during measurement; mixed-source evidence is invalid.")
            self.record["status"] = "passed"
        except (Failure, OSError, ValueError, subprocess.TimeoutExpired, ET.ParseError) as error:
            self.record["error"] = str(error)
            raise
        finally:
            try:
                if self.booted:
                    self.command("simulator-shutdown", ["xcrun", "simctl", "shutdown", self.args.sim_id], 60, cleanup=True)
            except (Failure, OSError, subprocess.TimeoutExpired) as error:
                self.record.update(status="failed", error=f"Owned simulator cleanup failed: {error}")
                raise
            finally:
                self.record.update(finishedAt=time.time(), hostLoadEnd=list(os.getloadavg()))
                write_json(self.output / "result.json", self.record)
        if getattr(self.args, "operation", "run") == "profile":
            print("Navigation profile captured; inspect result.json and retained trace.", flush=True)
        else:
            print(f"Measured {len(self.record['reports'])} scenarios. Compare result.json with a separate baseline.", flush=True)

    def profile_navigation(self, package_args):
        folder = self.output / "navigation"
        folder.mkdir()
        project = self.root / "Plozz.xcodeproj"
        source = project / "xcshareddata/xcschemes/PlozzHomeFixtureTests.xcscheme"
        name = "_PlozzNavigation_" + self.output.name
        scheme = source.with_name(name + ".xcscheme")
        tree = configure_scheme(ET.parse(source))
        ET.SubElement(tree.getroot().find("TestAction/EnvironmentVariables"), "EnvironmentVariable",
                      key="PLOZZ_PERFORMANCE_ATTACH", value="1", isEnabled="YES")
        derived = self.root / ".build/performance-derived-data/tvOS/ui"
        bundle_id = "com.thatcube.Plozz.FocusHost"
        workload = getattr(self.args, "workload", "home-navigation")
        if workload == "jellyfin-home":
            if not self.env.get("PLOZZ_JELLYFIN_HOME_BROKER"):
                raise Failure("Live Home UI profiling requires an authorized loopback broker.")
            ET.SubElement(tree.getroot().find("TestAction/EnvironmentVariables"), "EnvironmentVariable",
                          key="PLOZZ_LIVE_HOME_RUN_ID", value=self.output.name, isEnabled="YES")
        test = (
            "LiveJellyfinHomeRemoteTests/testProfileRealHome"
            if workload == "jellyfin-home"
            else "LargeNativeNavigationRemoteTests/testProfileRapidHorizontalNavigation"
            if workload == "horizontal-navigation"
            else "DetailReturnFocusRemoteTests/testProfilePopulatedShowcaseDetailReturns"
            if workload == "detail-return"
            else "ProductionHomeNavigationTests/testNavigateProductionHomeWithNativeCards"
        )
        command = [
            "xcodebuild", "-project", str(project), "-scheme", name, "-configuration", "Debug",
            "-destination", f"platform=tvOS Simulator,id={self.args.sim_id}",
            "-derivedDataPath", str(derived), *package_args, *FLAGS,
            "-parallel-testing-enabled", "NO", "-enableCodeCoverage", "NO",
            "-enableAddressSanitizer", "NO", "-enableThreadSanitizer", "NO",
            "-enableUndefinedBehaviorSanitizer", "NO",
            "-only-testing:PlozzHomeRemoteTests/" + test,
        ]
        owned = []
        handles = []
        launched = False
        def start(label, argv):
            if time.monotonic() >= self.deadline:
                raise Failure("Whole-run deadline reached before starting profiler.")
            write_json(folder / f"{label}.command.json", argv)
            handle = (folder / f"{label}.log").open("xb")
            handles.append(handle)
            process = subprocess.Popen(argv, cwd=self.root, env=self.env, stdout=handle, stderr=subprocess.STDOUT,
                                       pass_fds=self.fds, start_new_session=True)
            owned.append(process)
            return process
        try:
            with scheme.open("xb") as stream:
                tree.write(stream, encoding="utf-8", xml_declaration=True)
            with host_build_slot(self.env, deadline=self.deadline) as slot_jobs_args:
                self.command("navigation-build", [
                    *command, *shared_build_cache_args(self.env), *slot_jobs_args,
                    "build-for-testing", "-resultBundlePath", str(folder / "Build.xcresult"),
                ], self.args.timeout)
            app = derived / "Build/Products/Debug-appletvsimulator/PlozzFocusHost.app"
            info = plistlib.loads((app / "Info.plist").read_bytes())
            if info.get("CFBundleIdentifier") != bundle_id or info.get("CFBundleExecutable") != "FocusHost":
                raise Failure("Unexpected navigation fixture identity; refusing to install.")
            self.command("fixture-install", ["xcrun", "simctl", "install", self.args.sim_id, str(app)], 120)
            arguments = ["--production-home-fixture", "--home-performance-fixture", "--distinct-home-artwork",
                         "--home-artwork-cache-namespace=" + self.output.name]
            if workload == "jellyfin-home":
                arguments = ["--live-jellyfin-home"]
                self.env["SIMCTL_CHILD_PLOZZ_JELLYFIN_HOME_BROKER"] = self.env["PLOZZ_JELLYFIN_HOME_BROKER"]
                self.env["SIMCTL_CHILD_PLOZZ_LIVE_HOME_RUN_ID"] = self.output.name
            elif workload == "detail-return":
                arguments = [
                    "--production-home-fixture", "--top-bar-home", "--return-focus-trace",
                    "--immersive-home", "--progressive-library-rows", "--populated-home-return",
                    "--distinct-home-artwork", "--home-artwork-cache-namespace=" + self.output.name,
                ]
            elif workload == "horizontal-navigation":
                arguments = [
                    "--large-native-navigation-fixture", "--real-library-pages",
                    "--trace-tab-transitions",
                ]
            _, launch = self.command("fixture-launch", ["xcrun", "simctl", "launch", self.args.sim_id, bundle_id, *arguments])
            launched = True
            match = re.fullmatch(re.escape(bundle_id) + r": (\d+)\s*", launch)
            if not match:
                raise Failure("Simulator did not return a unique fixture PID.")
            pid = int(match[1])
            _, container = self.command("fixture-container", ["xcrun", "simctl", "get_app_container",
                                       self.args.sim_id, bundle_id, "app"])
            _, executable = self.command("fixture-process", ["ps", "-p", str(pid), "-o", "comm="])
            if Path(executable.strip()).resolve() != (Path(container.strip()) / "FocusHost").resolve():
                raise Failure("Profiler PID does not belong to the installed fixture.")
            trace = folder / "Navigation.trace"
            sample_path = folder / "thread-stacks.txt"
            if self.args.template == "Process Sample":
                recorder = start("recorder", ["sample", str(pid), "180", "1", "-file", str(sample_path)])
                readiness_deadline = min(self.deadline, time.monotonic() + 20)
                while recorder.poll() is None and "Sampling process" not in (folder / "recorder.log").read_text():
                    if time.monotonic() >= readiness_deadline:
                        raise Failure("Process sampler did not start; navigation input was not sent.")
                    time.sleep(0.1)
                if recorder.poll() is not None:
                    raise Failure("Process sampler exited before navigation.")
            else:
                ready = "com.thatcube.Plozz.Performance." + self.output.name
                listener = start("trace-ready", ["notifyutil", "-1", ready])
                time.sleep(0.2)
                recorder = start("recorder", [
                    "xcrun", "xctrace", "record", "--device", self.args.sim_id,
                    "--template", self.args.template, "--attach", str(pid), "--time-limit", "180s",
                    "--notify-tracing-started", ready, "--output", str(trace),
                ])
                readiness_deadline = min(self.deadline, time.monotonic() + 60)
                while listener.poll() is None and recorder.poll() is None and time.monotonic() < readiness_deadline:
                    time.sleep(0.1)
                if listener.returncode or recorder.poll() is not None or ready not in (folder / "trace-ready.log").read_text():
                    raise Failure("Instruments was not ready; navigation input was not sent.")
            self.command("navigation-test", [*command, "test-without-building", "-collect-test-diagnostics", "never",
                         "-resultBundlePath", str(folder / "Test.xcresult")], 150)
            if recorder.poll() is not None:
                raise Failure("Recording ended before navigation completed.")
            recorder.send_signal(signal.SIGINT)
            recorder.wait(timeout=min(180, max(1, self.deadline - time.monotonic())))
            if recorder.returncode:
                raise Failure("Navigation recording did not finalize successfully.")
            _, summary = self.command("navigation-summary", ["xcrun", "xcresulttool", "get", "test-results", "summary",
                                      "--path", str(folder / "Test.xcresult")])
            verify_summary(json.loads(summary), 1)
            _, current = self.command("fixture-final-process", ["ps", "-p", str(pid), "-o", "comm="])
            if current != executable:
                raise Failure("Navigation did not preserve the profiled app process.")
            _, data_container = self.command("fixture-data-container", [
                "xcrun", "simctl", "get_app_container", self.args.sim_id, bundle_id, "data",
            ])
            live_metrics = {}
            if workload == "jellyfin-home":
                live_metrics = json.loads((Path(data_container.strip()) / "Library/Caches/live-home-ui.json").read_text())
                for key in ("firstDataMicroseconds", "items", "mountedArtworkImages", "decodedServerArtwork", "navigationCallbacks"):
                    if live_metrics.get(key, 0) <= 0:
                        raise Failure("Live Home UI did not complete its real-data/artwork workload: " + key)
                if live_metrics.get("navigationFocusChanges", 0) < 12:
                    raise Failure("Live Home UI did not complete enough native focus transitions.")
                if any(live_metrics.get(key, -1) != 0 for key in ("discoveryFailures", "layoutFailures", "rowFailures")):
                    raise Failure("Live Home UI encountered a provider failure.")
                write_json(folder / "live-home-ui.json", live_metrics)
            journal = Path(data_container.strip()) / "Library/Caches/Plozz/playback-trace.log"
            if workload == "detail-return" and not journal.is_file():
                raise Failure("Detail-return profiling is missing its native focus journal.")
            if journal.is_file():
                shutil.copy2(journal, folder / "handoff-journal.log")
            if self.args.template == "Process Sample":
                return {
                    "pid": pid, "bundleID": bundle_id, "arguments": arguments, "template": self.args.template,
                    "workload": workload,
                    "liveMetrics": live_metrics,
                    "stacks": stack_sample_summary(sample_path, pid), "sample": str(sample_path),
                    "note": "Sampled simulator navigation, not device frame pacing or a full multi-provider app session.",
                }
            toc = folder / "toc.xml"
            self.command("trace-toc", ["xcrun", "xctrace", "export", "--input", str(trace), "--toc", "--output", str(toc)], 120)
            root = ET.parse(toc).getroot()
            schema = next((s for s in ("time-profile", "time-sample") if root.find(f'.//table[@schema="{s}"]') is not None), None)
            if schema is None:
                raise Failure("The trace has no exportable CPU samples.")
            samples = folder / "cpu-samples.xml"
            self.command("trace-samples", ["xcrun", "xctrace", "export", "--input", str(trace), "--xpath",
                         f'/trace-toc/run[@number="1"]/data/table[@schema="{schema}"]', "--output", str(samples)], 180)
            trace_tools = load_module(self.root / "tools/trace-device.py")
            if trace_tools.failed_recording((folder / "recorder.log").read_text()):
                raise Failure("Instruments reported incomplete recording; raw evidence retained.")
            return {
                "pid": pid, "bundleID": bundle_id, "arguments": arguments, "template": self.args.template,
                "workload": workload,
                "liveMetrics": live_metrics,
                "cpu": trace_tools.sample_summary(samples, pid), "trace": str(trace),
                "note": "Instrumented simulator navigation, not device frame pacing or a full multi-provider app session.",
            }
        finally:
            try:
                for process in reversed(owned):
                    if process.poll() is None:
                        stop_owned(process)
            finally:
                for handle in handles:
                    handle.close()
                try:
                    if launched:
                        self.command("fixture-terminate", ["xcrun", "simctl", "terminate", self.args.sim_id, bundle_id],
                                     30, cleanup=True)
                finally:
                    if scheme.exists():
                        scheme.rename(folder / scheme.name)


def read_run(path):
    path = path / "result.json" if path.is_dir() else path
    data = json.loads(path.read_text())
    if data.get("schema") != SCHEMA or data.get("status") != "passed" or data.get("evidenceKind") != "simulator":
        raise Failure("Comparison requires complete passing simulator runs.")
    if not isinstance(data.get("scenarios"), list) or not data["scenarios"]:
        raise Failure("Missing scenario selection.")
    names = select(None, data["scenarios"])
    expected = expected_reports(names)
    if set(data["reports"]) != set(expected):
        raise Failure("Run is missing scenario evidence.")
    for name, report in data["reports"].items():
        if report.get("scenario") != name:
            raise Failure("Mismatched report identity.")
        validate_report(report, expected[name])
    for key in ("environment", "fixtures", "source"):
        if not isinstance(data.get(key), dict) or not data[key]:
            raise Failure(f"Missing run provenance: {key}.")
    for key in ("runtime", "runtimeBuild", "deviceType", "platform", "architecture",
                "runnerHash", "xcode", "sdk", "macOS", "hardware"):
        if not isinstance(data["environment"].get(key), str) or not data["environment"][key]:
            raise Failure(f"Missing environment identity: {key}.")
    if not isinstance(data["environment"].get("flags"), list) or not data["environment"]["flags"]:
        raise Failure("Missing compilation flags.")
    if not re.fullmatch(r"[0-9a-f]{40,64}", data["source"].get("head", "")) or not data["source"].get("files"):
        raise Failure("Missing exact source identity.")
    return data


def summarize(data):
    rows = {}
    for name, report in data["reports"].items():
        samples = report["samples"]
        metrics = {}
        for key in METRICS:
            values = [sample[key] for sample in samples]
            median = statistics.median(values)
            metrics[key] = {"median": median, "mad": statistics.median(abs(v - median) for v in values)}
        rows[name] = {"metrics": metrics, "counters": {
            key: {"min": min(s["counters"][key] for s in samples),
                  "max": max(s["counters"][key] for s in samples)}
            for key in samples[0]["counters"]
        }}
    return {"schema": SCHEMA, "sourceHead": data["source"]["head"], "environment": data["environment"],
            "evidenceKind": "simulator", "scenarios": rows}


def timing_budget(av, bv, tolerance):
    """Milliseconds. Compare medians, retaining noisy samples as inconclusive."""
    am, bm = statistics.median(av), statistics.median(bv)
    mad = max(statistics.median(abs(v - m) for v in values) for values, m in ((av, am), (bv, bm)))
    allowance = max(abs(am) * tolerance / 100, 3 * mad, 1.0)
    noisy = mad > max(abs(am) * 0.20, 1.0)
    verdict = "inconclusive" if noisy else "regression" if bm - am > allowance else "within-budget"
    return am, bm, allowance, verdict


def compare(before, after, tolerance):
    if not math.isfinite(tolerance) or not 0 <= tolerance <= 100:
        raise Failure("Regression tolerance must be between 0 and 100 percent.")
    for key in ("environment", "fixtures", "scenarios"):
        if before[key] != after[key]:
            raise Failure(f"Incompatible {key}; capture a separate baseline, do not compare unlike workloads.")
    rows = []
    for name, spec in expected_reports(before["scenarios"]).items():
        a, b = before["reports"][name]["samples"], after["reports"][name]["samples"]
        for metric in METRICS:
            av, bv = ([s[metric] for s in samples] for samples in (a, b))
            am, bm, allowance, verdict = timing_budget(av, bv, tolerance)
            gated = metric in spec.get("timing", ["wallMilliseconds", "cpuMilliseconds"])
            rows.append({"scenario": name, "metric": metric, "baselineMedian": am, "candidateMedian": bm,
                         "delta": bm - am, "allowance": allowance if gated else None,
                         "verdict": verdict if gated else "informational"})
        for counter in spec["counters"]:
            am, bm = (statistics.median(s["counters"][counter] for s in samples) for samples in (a, b))
            rows.append({"scenario": name, "metric": counter, "baselineMedian": am, "candidateMedian": bm,
                         "delta": bm - am, "verdict": "work-count"})
    verdict = "regression" if any(r["verdict"] == "regression" for r in rows) else (
        "inconclusive" if any(r["verdict"] == "inconclusive" for r in rows) else "within-budget")
    return {"schema": SCHEMA, "verdict": verdict, "tolerancePercent": tolerance, "rows": rows,
            "note": "Within-budget is not proof of improvement. Memory snapshots and simulator timings are not hardware performance."}


def interrupted(signum, _frame):
    raise Failure(f"Interrupted ({signum}); partial evidence retained.")


def main(argv=None):
    arguments = sys.argv[1:] if argv is None else argv
    if arguments[:1] == ["iptv"]:
        return load_module(ROOT / "tools/iptv-lab.py").main(arguments[1:], benchmark_only=True)
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="operation", required=True)
    commands.add_parser("iptv", help="Build and benchmark live playback and guide travel on an explicit Apple TV.")
    commands.add_parser("list", help="Print the machine-readable scenario inventory.")
    report_command = commands.add_parser("report", help="Print compact metric/counter summaries without source-file manifests.")
    report_command.add_argument("run", type=Path)
    run = commands.add_parser("run", help="Run bounded optimized tests on an explicit owned simulator.")
    run.add_argument("--platform", choices=("tvOS", "iOS"), required=True)
    run.add_argument("--sim-id", required=True)
    run.add_argument("--suite", choices=("core", "ui", "matrix", "diagnostics", "network", "all"))
    run.add_argument("--scenario", nargs="+")
    run.add_argument("--timeout", type=int, default=2400)
    profile = commands.add_parser("profile", help="Profile native Home navigation on an owned tvOS simulator.")
    profile.add_argument("--platform", choices=("tvOS",), required=True)
    profile.add_argument("--sim-id", required=True)
    profile.add_argument("--timeout", type=int, default=2400)
    profile.add_argument("--template", choices=("Time Profiler", "SwiftUI", "Process Sample"), default="Process Sample")
    profile.add_argument("--workload", choices=("home-navigation", "detail-return", "horizontal-navigation", "jellyfin-home"), default="home-navigation")
    comparison = commands.add_parser("compare", help="Compare saved runs; never updates a baseline.")
    comparison.add_argument("baseline", type=Path)
    comparison.add_argument("candidate", type=Path)
    comparison.add_argument("--tolerance-percent", type=float, default=15)
    args = parser.parse_args(argv)
    if args.operation == "list":
        print(json.dumps(SCENARIOS, indent=2))
        return 0
    if args.operation == "report":
        path = args.run / "result.json" if args.run.is_dir() else args.run
        data = json.loads(path.read_text())
        if data.get("evidenceKind") == "simulator-navigation-profile":
            navigation = data.get("navigation", {})
            if data.get("status") != "passed" or not (navigation.get("cpu", {}).get("count")
                    or navigation.get("stacks", {}).get("mainThreadFrames")):
                raise Failure("Navigation profile is incomplete.")
            print(json.dumps({key: data[key] for key in ("environment", "navigation")}, indent=2, allow_nan=False))
        else:
            print(json.dumps(summarize(read_run(args.run)), indent=2, allow_nan=False))
        return 0
    if args.operation == "compare":
        result = compare(read_run(args.baseline), read_run(args.candidate), args.tolerance_percent)
        output = ROOT / ".build/performance/comparisons" / (uuid.uuid4().hex + ".json")
        output.parent.mkdir(parents=True, exist_ok=True)
        write_json(output, dict(result, baseline=str(args.baseline.resolve()), candidate=str(args.candidate.resolve())))
        print(f"Comparison: {result['verdict']}; evidence: {output}")
        for row in result["rows"]:
            print(f"{row['scenario']} {row['metric']}: {row['baselineMedian']:.3f} -> {row['candidateMedian']:.3f} [{row['verdict']}]")
        return {"within-budget": 0, "regression": 1, "inconclusive": 2}[result["verdict"]]
    args.names = [] if args.operation == "profile" else select(args.suite, args.scenario, args.platform)
    if not re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", args.sim_id):
        raise Failure("--sim-id must be an explicit owned simulator UUID.")
    if not 60 <= args.timeout <= 7200:
        raise Failure("--timeout must be between 60 and 7200 seconds.")
    if Path.cwd().resolve() != ROOT:
        raise Failure("Run from the active Plozz checkout root.")
    if not any(key.startswith("APPLE_BUILD_LEASE_") for key in os.environ):
        os.execv("/bin/bash", ["/bin/bash", str(ROOT / "tools/with-apple-build-lease.sh"),
                 "plozz/performance", "--", sys.executable, str(Path(__file__).resolve()),
                 *(sys.argv[1:] if argv is None else argv)])
    fds = load_module(ROOT / "tools/run-bounded.py").inherited_lease_fds()
    if not fds or os.environ.get("APPLE_BUILD_LEASE_MODE") != "shared":
        raise Failure("An authenticated shared build lease is required.")
    folder = ROOT / ".build/performance"
    folder.mkdir(parents=True, exist_ok=True)
    with (folder / "lane.lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        signals = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
        handlers = {sig: signal.signal(sig, interrupted) for sig in signals}
        try:
            Lane(ROOT, args, fds).execute()
        finally:
            for sig, handler in handlers.items():
                signal.signal(sig, handler)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (Failure, OSError, ValueError, KeyError, subprocess.TimeoutExpired, ET.ParseError) as error:
        print(f"performance: {error}", file=sys.stderr)
        sys.exit(1)
