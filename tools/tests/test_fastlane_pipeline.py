#!/usr/bin/env python3
"""Offline release orchestration tests. Never archive or contact Apple."""

from __future__ import annotations

import fcntl
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import tempfile
import time
import unittest


ROOT = Path(__file__).resolve().parents[2]
HELPER = ROOT / "fastlane/testflight_pipeline.rb"
RUBY = shutil.which("ruby")
SECRET = "test-only-key-never-log-this"

FASTFILE_HARNESS = r"""
require "json"
require "fileutils"
require "tmpdir"
module UI
  def self.method_missing(name, *args)
    raise args.first if name == :user_error!
  end
end
class LaneHarness
  attr_reader :lanes, :events, :build_options
  def initialize
    @lanes = {}; @events = []; @build_options = []
  end
  def desc(*); end
  def lane(name, &body); @lanes[name] = body; end
  def method_missing(name, *args)
    return @lanes.fetch(name).call(*args) if @lanes.key?(name)
    super
  end
  def respond_to_missing?(name, include_private = false)
    @lanes.key?(name) || super
  end
  def sh(*); ""; end
end
harness = LaneHarness.new
harness.instance_eval(File.read("fastlane/Fastfile"), File.expand_path("fastlane/Fastfile"))
module AppleBuildLease
  def self.with_shared(*); yield; end
end
# Archive discovery must never inspect or modify real release outputs.
harness.singleton_class.send(:remove_const, :REPO_ROOT)
harness.singleton_class.const_set(:REPO_ROOT, Dir.mktmpdir("lane-fixture-", ENV.fetch("SCRATCH")))
def harness.sh(command)
  if command.include?("tools/validate-disc-runtime.py --app")
    app = Shellwords.split(command).last
    @events << "validate disc #{File.basename(app, '.app')}"
    raise "disc validation failed" if ENV["SCENARIO"] == "disc_validation_failure"
  end
  ""
end
def harness.asc_api_key; { key: "fixture" }; end
module Spaceship
  module ConnectAPI
    class App
      def self.find(*); new; end
      def get_app_store_versions(includes:)
        record = Struct.new(:platform, :version_string, :app_version_state, :app_store_state)
        rows = JSON.parse(ENV.fetch("STORE_VERSIONS", '[["IOS","2026.9.17","WAITING_FOR_REVIEW"],["TV_OS","2026.9.9","READY_FOR_DISTRIBUTION"]]'))
        rows.map { |row| record.new(*row) }
      end
    end
  end
end
def harness.select_release_xcode; end
def harness.require_crash_reporting_dsn; end
def harness.require_sentry_symbols
  @events << "symbol preflight"
  raise "symbol preflight failed" if ENV["SCENARIO"] == "symbol_preflight_failure"
end
def harness.upload_sentry_symbols(targets = nil)
  @events << (targets&.map { |target| target[:name] } == ["macOS"] ? "symbols Mac" : "symbols both")
  raise "symbols failed" if ENV["SCENARIO"] == "symbol_failure"
  ENV["STORE_VERSIONS"] = ENV["LATE_STORE_VERSIONS"] if ENV["LATE_STORE_VERSIONS"]
end
def harness.next_build_number; @events << "number"; 39; end
def harness.marketing_version; "2026.9.17"; end
def harness.release_notes_entry
  return JSON.parse(ENV["ENTRY"]) if ENV["ENTRY"]
  { "id" => "release/039", "version" => "2026.9.29",
    "marketingVersion" => "2026.9.17", "build" => 39, "sections" => [
    { "category" => "Updated", "items" => ["Shared", { "text" => "TV only", "platforms" => ["tvOS"] }] },
    { "category" => "Fixed", "items" => [{ "text" => "iOS only", "platforms" => ["iOS"] }] }
  ] }
end
def harness.validate_release_notes_build(entry, number)
  @events << "gate"
  raise "gate failed" if ENV["SCENARIO"] == "gate_failure"
end
def harness.build_app(**options)
  @events << options.fetch(:scheme)
  @build_options << options
  raise "archive failed" if ENV["SCENARIO"] == "archive_failure" && options[:scheme] == "PlozziOS"
  return if ENV["SCENARIO"] == "missing_archive"
  applications = File.join(singleton_class.const_get(:REPO_ROOT), options.fetch(:archive_path), "Products", "Applications")
  FileUtils.mkdir_p(File.join(applications, "#{options.fetch(:scheme)}.app"))
  FileUtils.mkdir_p(File.join(applications, "Unexpected.app")) if ENV["SCENARIO"] == "ambiguous_archive"
  if options[:scheme] == "PlozzMac" && ENV["SCENARIO"] != "missing_export"
    File.join(singleton_class.const_get(:REPO_ROOT), options[:output_directory], "#{options[:output_name]}.pkg")
  end
end
def harness.tag_github_release(*arguments); @events << "tag"; @tag_arguments = arguments; end
PlozzTestflightPipeline.define_singleton_method(:validate_jobs!) do |jobs|
  harness.events << (jobs.first[:options][:pkg] ? "validate PKG" : "validate IPAs")
end
PlozzTestflightPipeline.define_singleton_method(:upload_all) do |**arguments|
  harness.events << (arguments[:jobs].size == 1 ? "upload Mac" : "upload both")
  harness.instance_variable_set(:@jobs, arguments[:jobs])
  raise PlozzTestflightPipeline::Failure.new([]) if ENV["SCENARIO"] == "upload_failure"
  []
end
begin
  harness.beta
rescue => e
  error = e.message
end
puts JSON.generate(events: harness.events, options: harness.build_options,
                   jobs: harness.instance_variable_get(:@jobs), error: error,
                   tag_arguments: harness.instance_variable_get(:@tag_arguments),
                   git_parameters: ENV["GIT_CONFIG_PARAMETERS"])
"""

SUPERVISOR = r"""
require ENV.fetch("PIPELINE_HELPER")
proof = File.open(File.join(ENV.fetch("SCRATCH"), "proof"), "w+")
lock = File.open(File.join(ENV.fetch("SCRATCH"), "lock"), "w+")
ENV["APPLE_BUILD_LEASE_PROTOCOL"] = "1"
ENV["APPLE_BUILD_LEASE_MODE"] = "shared"
ENV["APPLE_BUILD_LEASE_PROOF_FD"] = proof.fileno.to_s
ENV["APPLE_BUILD_LEASE_LOCK_FD"] = lock.fileno.to_s
jobs = JSON.parse(ENV.fetch("JOBS"), symbolize_names: true)
begin
  results = PlozzTestflightPipeline.upload_all(
    jobs: jobs, api_key: { key: ENV.fetch("SENTINEL") },
    output_root: File.join(ENV.fetch("SCRATCH"), "runs"),
    command: [RbConfig.ruby, ENV.fetch("WORKER")], grace: 0.2, poll: 0.01
  )
  puts JSON.generate(success: true, results: results)
rescue PlozzTestflightPipeline::Failure => e
  puts JSON.generate(success: false, results: e.outcomes, message: e.message)
end
"""

FAKE_WORKER = r"""
require ENV.fetch("PIPELINE_HELPER")
payload = JSON.parse($stdin.read, symbolize_names: true)
raise "missing key" unless payload.fetch(:api_key).fetch(:key) == ENV.fetch("SENTINEL")
PlozzTestflightPipeline.lease_descriptors.each_value(&:stat)
result = ARGV.last
options = payload.fetch(:options)
state = {
  "phase" => "uploading", "pid" => Process.pid,
  "started" => Process.clock_gettime(Process::CLOCK_MONOTONIC),
  "version" => options.fetch(:app_version), "build" => options.fetch(:build_number),
  "notes" => options.fetch(:changelog), "platform" => options.fetch(:app_platform)
}
scenario = payload.fetch(:scenario, "success")
if scenario == "hang"
  Signal.trap("TERM", "IGNORE")
  state["descendant"] = Process.spawn(
    RbConfig.ruby, "-e", "Signal.trap('TERM', 'IGNORE'); loop { sleep 1 }",
    in: File::NULL, out: File::NULL, err: File::NULL
  )
end
PlozzTestflightPipeline.write_state(result, state)
case scenario
when "hang"
  loop { sleep 1 }
when "failure"
  sleep 0.02
  state["phase"] = "uploaded"
  PlozzTestflightPipeline.write_state(result, state)
  exit 9
when "missing_result"
  File.unlink(result)
  exit 0
when "malformed_result"
  File.write(result, JSON.generate(payload.fetch(:result_value)))
  exit 0
else
  sleep 0.25
  state["phase"] = "complete"
  state["finished"] = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  PlozzTestflightPipeline.write_state(result, state)
end
"""

MOCK_PILOT_WORKER = r"""
require ENV.fetch("PIPELINE_HELPER")
$LOADED_FEATURES.concat(["fastlane.rb", "pilot.rb", "pilot/options.rb",
  File.expand_path("tools/lib/apple_build_lease.rb")])
module AppleBuildLease
  def self.with_shared(*)
    raise "missing inherited lease" unless ENV["APPLE_BUILD_LEASE_MODE"] == "shared"
    yield
  end
end
module FastlaneCore
  module Configuration
    def self.create(_, options)
      raise "missing key" unless options[:api_key][:key] == ENV.fetch("SENTINEL")
      options
    end
  end
end
module Pilot
  module Options
    def self.available_options; []; end
  end
  class BuildManager
    Group = Struct.new(:name, :is_internal_group)
    App = Struct.new(:get_beta_groups)
    Build = Struct.new(:id, :app_version, :version, :processing_state, :build_beta_detail, :platform)
    Detail = Struct.new(:internal_build_state, :external_build_state)
    def start(options); @options = options; end
    def app
      groups = ENV["WORKER_SCENARIO"] == "missing_group" ? [] : [Group.new("Plozz External", false)]
      App.new(groups)
    end
    def upload(options)
      raise "sentinel upload failure #{ENV.fetch('SENTINEL')}" if ENV["WORKER_SCENARIO"] == "upload_failure"
      build = wait_for_build_processing_to_be_complete(false)
      distribute(options, build: build)
    end
    def wait_for_build_processing_to_be_complete(*)
      raise "sentinel processing failure" if ENV["WORKER_SCENARIO"] == "processing_failure"
      version = ENV["WORKER_SCENARIO"] == "wrong_build" ? "wrong" : @options[:app_version]
      Build.new("build-id", version, @options[:build_number], "VALID", nil, ENV.fetch("PROCESSED_PLATFORM", "TV_OS"))
    end
    def distribute(options, build: nil)
      raise "sentinel distribution failure" if ENV["WORKER_SCENARIO"] == "distribution_failure"
      raise "wrong notes" unless options[:changelog] == "TV only"
    end
  end
end
module Spaceship
  module ConnectAPI
    module Build
      def self.get(build_id:)
        detail = Pilot::BuildManager::Detail.new("IN_BETA_TESTING", "WAITING_FOR_BETA_REVIEW")
        Pilot::BuildManager::Build.new(build_id, "2026.9.17", "39", "VALID", detail)
      end
    end
  end
end
exit(PlozzTestflightPipeline.run_worker(ARGV.last))
"""

REAL_LEASE_COORDINATOR = r"""
require ENV.fetch("PIPELINE_HELPER")
require File.join(ENV.fetch("REPO_ROOT"), "tools/lib/apple_build_lease")
directory = ENV.fetch("SCRATCH")
report = { "coordinator_pid" => Process.pid }
begin
  AppleBuildLease.with_shared("test/fastlane-coordinator") do
    report.merge!(
      "lease_id" => ENV.fetch("APPLE_BUILD_LEASE_ID"),
      "proof_fd" => ENV.fetch("APPLE_BUILD_LEASE_PROOF_FD").to_i,
      "lock_fd" => ENV.fetch("APPLE_BUILD_LEASE_LOCK_FD").to_i
    )
    PlozzTestflightPipeline.write_state(File.join(directory, "coordinator.json"), report)
    failure = nil
    begin
      outcomes = PlozzTestflightPipeline.upload_all(
        jobs: JSON.parse(ENV.fetch("JOBS"), symbolize_names: true), api_key: {},
        output_root: File.join(directory, "runs"),
        command: [RbConfig.ruby, ENV.fetch("WORKER")], grace: 0.3, poll: 0.02
      )
    rescue PlozzTestflightPipeline::Failure => error
      failure = error
      outcomes = error.outcomes
    end
    report["results"] = outcomes
    report["children_reaped"] = outcomes.all? do |child|
      begin
        Process.waitpid(child.fetch("pid"), Process::WNOHANG)
        false
      rescue Errno::ECHILD
        true
      end
    end
    report["record_before_release"] = JSON.parse(File.read(
      File.join(ENV.fetch("APPLE_BUILD_INTERLOCK_TEST_ROOT"), "leases", "#{report.fetch('lease_id')}.json")
    ))
    PlozzTestflightPipeline.write_state(File.join(directory, "before-release.json"), report)
    sleep 0.02 until File.exist?(File.join(directory, "allow-coordinator-exit"))
    raise failure if failure
  end
  puts JSON.generate(success: true)
rescue PlozzTestflightPipeline::Failure
  puts JSON.generate(success: false)
  exit 1
end
"""

REAL_LEASE_WORKER = r"""
require ENV.fetch("PIPELINE_HELPER")
require File.join(ENV.fetch("REPO_ROOT"), "tools/lib/apple_build_lease")
payload = JSON.parse($stdin.read, symbolize_names: true)
platform = payload.fetch(:options).fetch(:app_platform)
state = { "phase" => "starting", "pid" => Process.pid }
Signal.trap("TERM") { raise Interrupt }
begin
  AppleBuildLease.with_shared("test/fastlane-dummy-worker") do
    descriptors = PlozzTestflightPipeline.lease_descriptors
    state.merge!(
      "phase" => "uploading", "lease_id" => ENV.fetch("APPLE_BUILD_LEASE_ID"),
      "proof_fd" => ENV.fetch("APPLE_BUILD_LEASE_PROOF_FD").to_i,
      "lock_fd" => ENV.fetch("APPLE_BUILD_LEASE_LOCK_FD").to_i,
      "descriptors" => descriptors.transform_values { |io| { "device" => io.stat.dev, "inode" => io.stat.ino } }
    )
    PlozzTestflightPipeline.write_state(ARGV.last, state)
    sleep 0.02 until File.exist?(File.join(ENV.fetch("SCRATCH"), "finish-#{platform}"))
    raise "fixture failure" if payload[:scenario] == "failure"
    state["phase"] = "complete"
    PlozzTestflightPipeline.write_state(ARGV.last, state)
  end
rescue Interrupt
  state["phase"] = "cancelled"
  PlozzTestflightPipeline.write_state(ARGV.last, state)
  exit 130
rescue StandardError
  state["phase"] = "failed"
  PlozzTestflightPipeline.write_state(ARGV.last, state)
  exit 9
end
"""


@unittest.skipUnless(RUBY, "Ruby is required for Fastlane pipeline tests")
class FastlanePipelineTests(unittest.TestCase):
    def setUp(self) -> None:
        (ROOT / ".build").mkdir(exist_ok=True)
        self.scratch = tempfile.TemporaryDirectory(prefix="pipeline-tests-", dir=ROOT / ".build")
        self.addCleanup(self.scratch.cleanup)
        self.directory = Path(self.scratch.name)
        self.env = dict(
            os.environ,
            GIT_CONFIG_PARAMETERS="'safe.bareRepository=explicit' 'test.preserve=value'",
            PIPELINE_HELPER=str(HELPER),
            SCRATCH=str(self.directory),
            SENTINEL=SECRET,
        )
        for key in ("ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_KEY_PATH"):
            self.env.pop(key, None)

    def ruby(self, source: str, **env: str) -> dict:
        result = subprocess.run(
            [RUBY, "-e", source], cwd=ROOT, env=dict(self.env, **env),
            capture_output=True, text=True, timeout=30, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout.splitlines()[-1])

    def jobs(self, scenarios: tuple[str, str] = ("success", "success")) -> list[dict]:
        return [
            {
                "name": name,
                "scenario": scenario,
                "options": {
                    "app_version": "2026.9.17", "build_number": "39",
                    "app_platform": platform, "changelog": notes,
                },
            }
            for name, platform, notes, scenario in zip(
                ["tvOS", "iOS/iPadOS"], ["appletvos", "ios"],
                ["TV only", "iOS only"], scenarios,
            )
        ]

    def run_supervisor(self, scenarios=("success", "success"), worker=FAKE_WORKER) -> dict:
        path = self.directory / "worker.rb"
        path.write_text(worker)
        return self.ruby(SUPERVISOR, WORKER=str(path), JOBS=json.dumps(self.jobs(scenarios)))

    def test_lanes_keep_archive_gate_and_platform_notes(self) -> None:
        result = self.ruby(FASTFILE_HARNESS)
        self.assertIsNone(result["error"], result)
        self.assertEqual(
            result["events"], ["symbol preflight", "number", "gate", "Plozz", "validate disc Plozz",
                               "PlozziOS", "validate disc PlozziOS",
                               "validate IPAs", "symbols both", "upload both", "tag"]
        )
        tv, ios = [job["options"] for job in result["jobs"]]
        self.assertEqual(tv["changelog"], "Plozz 2026.9.29 (39)\n\nUpdated\n• Shared\n• TV only")
        self.assertEqual(ios["changelog"], "Plozz 2026.9.29 (39)\n\nUpdated\n• Shared\n\nFixed\n• iOS only")
        for job in result["jobs"]:
            self.assertEqual(job["release_version"], "2026.9.29")
            self.assertEqual(job["release_id"], "release/039")
            self.assertNotIn("release_version", job["options"])
            self.assertNotIn("release_id", job["options"])
        self.assertEqual(result["tag_arguments"][3], "2026.9.29")
        for options in (tv, ios):
            self.assertEqual(options["app_version"], "2026.9.17")
            self.assertEqual(options["build_number"], "39")
            self.assertEqual(options["groups"], ["Plozz External"])
            for key in (
                "distribute_external", "notify_external_testers",
                "submit_beta_review", "wait_for_uploaded_build",
            ):
                self.assertTrue(options[key])
            for key in (
                "expire_previous_builds", "reject_build_waiting_for_review",
                "skip_waiting_for_build_processing", "skip_submission", "distribute_only",
            ):
                self.assertFalse(options[key])
        self.assertTrue(result["git_parameters"].endswith("'safe.bareRepository=all'"))
        self.assertIn("'test.preserve=value'", result["git_parameters"])
        self.assertTrue(all(options["clean"] is False for options in result["options"]))

    def test_mac_beta_builds_and_distributes_only_the_selected_pkg(self) -> None:
        source = FASTFILE_HARNESS.replace("  harness.beta\n", '  harness.beta(platform: "macos")\n')
        entry = {"id": "release/039", "version": "2026.9.29", "marketingVersion": "2026.9.17", "build": 39,
                 "sections": [{"category": "New", "items": [{"text": "Desktop", "platforms": ["macOS"]}]}]}
        versions = json.dumps([["MAC_OS", "2026.9.17", "PREPARE_FOR_SUBMISSION"]])
        args = dict(ENTRY=json.dumps(entry), STORE_VERSIONS=versions)
        result = self.ruby(source, **args)
        self.assertIsNone(result["error"], result)
        self.assertEqual(result["events"], ["symbol preflight", "number", "gate", "PlozzMac", "validate disc PlozzMac",
                                            "validate PKG", "symbols Mac", "upload Mac", "tag"])
        options, = result["options"]
        self.assertEqual(options["destination"], "generic/platform=macOS")
        self.assertIn("ARCHS=arm64", options["xcargs"])
        self.assertFalse(options["export_options"]["manageAppVersionAndBuildNumber"])
        job, = result["jobs"]
        upload = job["options"]
        self.assertNotIn("ipa", upload)
        self.assertEqual(upload["app_platform"], "osx")
        self.assertEqual(upload["app_identifier"], "com.thatcube.Plozz")
        self.assertTrue(upload["pkg"].endswith("/build/Plozz-macOS.pkg"))
        self.assertEqual(upload["changelog"], "Plozz 2026.9.29 (39)\n\nNew\n• Desktop")
        self.assertEqual(result["tag_arguments"][1], upload["changelog"])
        self.assertTrue(result["tag_arguments"][4]["mac"])
        self.assertEqual(upload["groups"], ["Plozz External"])
        self.assertTrue(upload["submit_beta_review"])
        self.assertTrue(upload["distribute_external"])
        closed = json.dumps([["MAC_OS", "2026.9.17", "READY_FOR_DISTRIBUTION"]])
        for lane, env in [
            (source, {}), (FASTFILE_HARNESS, args), (source, {**args, "STORE_VERSIONS": "[]"}),
            (source, {**args, "LATE_STORE_VERSIONS": closed}), (source, {**args, "SCENARIO": "missing_export"}),
            (source.replace('platform: "macos"', 'platform: "typo"'), args),
        ]:
            with self.subTest(env=env):
                failed = self.ruby(lane, **env)
                self.assertTrue(failed["error"], failed)
                self.assertIsNone(failed["jobs"])
                self.assertNotIn("tag", failed["events"])

    def test_beta_stops_before_archiving_if_either_store_version_is_closed(self) -> None:
        for platform, version, current, legacy in (
            ("TV_OS", "2026.9.17", "READY_FOR_DISTRIBUTION", "READY_FOR_SALE"),
            ("IOS", "2026.10.1", None, "READY_FOR_SALE"),
            ("TV_OS", "2026.9.17", "PENDING_DEVELOPER_RELEASE", None),
        ):
            with self.subTest(platform=platform, version=version):
                rows = [["IOS", "2026.9.17", "WAITING_FOR_REVIEW"], ["TV_OS", "2026.9.9", "READY_FOR_DISTRIBUTION"],
                        [platform, version, current, legacy]]
                result = self.ruby(FASTFILE_HARNESS, STORE_VERSIONS=json.dumps(rows))
                self.assertEqual(result["events"], ["symbol preflight"])
                self.assertIn(f"App Store version {version}", result["error"])
                self.assertIn(current or legacy, result["error"])

    def test_beta_rechecks_store_approval_before_either_worker_starts(self) -> None:
        rows = [["TV_OS", "2026.9.9", "READY_FOR_DISTRIBUTION"], ["IOS", "2026.9.17", "READY_FOR_DISTRIBUTION"]]
        result = self.ruby(FASTFILE_HARNESS, LATE_STORE_VERSIONS=json.dumps(rows))
        self.assertIn("iOS/iPadOS", result["error"])
        self.assertEqual(result["events"][-1], "symbols both")
        self.assertNotIn("upload both", result["events"])

    def test_real_apple_version_resolver_uses_catalog_and_pins_the_invocation(self) -> None:
        source = FASTFILE_HARNESS.split("module AppleBuildLease")[0] + r"""
require "open3"
def harness.sh(command)
  @identity_calls = (@identity_calls || 0) + 1
  output, status = Open3.capture2e(*Shellwords.split(command))
  raise output unless status.success?
  output
end
first = harness.marketing_version
ENV["PLOZZ_MARKETING_VERSION"] = "2099.1.1"
second = harness.marketing_version
puts JSON.generate(first: first, second: second,
                   calls: harness.instance_variable_get(:@identity_calls))
"""
        result = self.ruby(source, PLOZZ_RELEASE_ID="", PLOZZ_MARKETING_VERSION="")
        latest = json.loads((ROOT / "App/Resources/ReleaseNotes.json").read_text())["releases"][0]
        self.assertEqual(result["first"], latest.get("marketingVersion", latest["version"]))
        self.assertEqual(result["second"], result["first"])
        self.assertEqual(result["calls"], 1)

    def test_real_build_selection_preserves_dotted_values_and_checks_all_pages(self) -> None:
        source = FASTFILE_HARNESS.split("module AppleBuildLease")[0] + r"""
module Spaceship
  module ConnectAPI
    class App
      def self.find(*); Struct.new(:id).new("fixture-app"); end
    end
    def self.get_builds(**options)
      raise "wrong Apple version filter" unless options[:filter]["preReleaseVersion.version"] == "2026.9.25"
      build_type = Struct.new(:platform, :version)
      page_type = Struct.new(:to_models)
      pages = JSON.parse(ENV.fetch("BUILD_PAGES")).map do |rows|
        page_type.new(rows.map { |row| build_type.new(*row) })
      end
      Struct.new(:all_pages).new(pages)
    end
  end
end
def harness.asc_api_key; {}; end
def harness.marketing_version; "2026.9.25"; end
def harness.release_notes_entry; { "build" => ENV.fetch("SELECTED_BUILD") }; end
begin
  selected = harness.next_build_number
rescue => e
  error = e.message
end
puts JSON.generate(selected: selected, error: error)
"""
        for pages, selected, expected in (
            ([[["TV_OS", "51"], ["IOS", "51"]]], "51.1", "51.1"),
            ([[["TV_OS", "51.9"]], [["IOS", "51.10"]]], "51.11", "51.11"),
            ([[["TV_OS", "51.9"]], [["IOS", "51.10"]]], "51.2", None),
            ([[["TV_OS", "51"], ["IOS", "51.1"]]], "51.1", None),
            ([[["TV_OS", "51.1.0"]]], "51.1", None),
            ([[["TV_OS", "51.1"]]], "51.1.1", "51.1.1"),
            ([[["IOS", "51"]], [["MAC_OS", "52"]]], "52", None),
            ([[["TV_OS", "51.1"]]], "51.100", None),
        ):
            with self.subTest(pages=pages, selected=selected):
                result = self.ruby(source, BUILD_PAGES=json.dumps(pages),
                                   PLOZZ_RELEASE_ID="release/selected", SELECTED_BUILD=selected)
                self.assertEqual(result["selected"], expected)
                self.assertEqual(result["error"] is None, expected is not None)
        result = self.ruby(source, BUILD_PAGES=json.dumps([[["IOS", "51.10"]]]),
                           PLOZZ_RELEASE_ID="", SELECTED_BUILD="")
        self.assertEqual(result["selected"], "52")

    def test_dotted_release_tags_do_not_overwrite_the_parent_release(self) -> None:
        source = FASTFILE_HARNESS.split("module AppleBuildLease")[0] + r"""
def harness.sh(command)
  (@commands ||= []) << command
  return "release/050\nrelease/051\nrelease/051.1\nrelease/051.10\n" if command.include?("git tag --list")
  if command.include?("gh release create")
    args = Shellwords.split(command)
    @body = File.read(args[args.index("--notes-file") + 1])
  end
  ""
end
def harness.marketing_version; "2026.9.25"; end
harness.tag_github_release(ENV.fetch("BUILD"), "Approved notes", true, "2026.10.7")
puts JSON.generate(commands: harness.instance_variable_get(:@commands), body: harness.instance_variable_get(:@body))
"""
        for build, previous in (("51.1", "release/051"), ("51.2", "release/051.1"),
                                ("52", "release/051.10")):
            with self.subTest(build=build):
                result = self.ruby(source, BUILD=build)
                commands = result["commands"]
                tag = "release/" + build.zfill(3) if "." not in build else "release/0" + build
                if build == "51.1":  # Already exists in the mocked tag list.
                    self.assertTrue(any(f"refs/tags/{tag}^{{commit}}" in c for c in commands))
                    self.assertFalse(any(f"tag -a {tag} " in c for c in commands))
                else:
                    self.assertTrue(any(f"tag -a {tag} " in c for c in commands))
                self.assertIn(f"{previous}...{tag}", result["body"])
                self.assertFalse(any("git log" in c or "build-mac-direct" in c for c in commands))
                self.assertTrue(any(f"git push origin refs/tags/{tag}" in command for command in commands))
                self.assertFalse(any(" -f " in command for command in commands))

    def test_mac_release_publishes_both_images_and_checksums_together(self) -> None:
        source = FASTFILE_HARNESS.split("module AppleBuildLease")[0] + r"""
def harness.marketing_version; "2026.9.25"; end
def harness.sh(command)
  args = Shellwords.split(command)
  (@commands ||= []) << command
  if command.include?("build-mac-direct.sh")
    arch = args.include?("arm64") ? "arm64" : "x86_64"
    platform = arch == "arm64" ? "AppleSilicon" : "Intel"
    path = File.join(ENV.fetch("SCRATCH"), "Plozz-#{platform}.dmg")
    feed = File.join(ENV.fetch("SCRATCH"), "#{arch}.xml")
    File.write(path, platform)
    File.write("#{path}.sha256", "hash")
    File.write(feed, "<rss/>")
    File.write(args.fetch(3).delete_prefix("GITHUB_OUTPUT="), "dmg=#{path}\nfeed=#{feed}\n")
  elsif command.include?("gh release upload")
    @files = args.select { |a| a.include?(".dmg") || a.end_with?(".xml") }
  elsif command.include?("gh release edit")
    @body = File.read(args[args.index("--notes-file") + 1])
  elsif command.include?("gh release create")
    @body = File.read(args[args.index("--notes-file") + 1])
    @files = args.select { |a| a.include?(".dmg") || a.end_with?(".xml") }
  elsif command.include?("--json body")
    return JSON.generate(body: "Existing paired notes")
  elsif command.include?("gh release view")
    return JSON.generate(assets: @files.map { |p|
      {name: File.basename(p), digest: "sha256:#{Digest::SHA256.file(p).hexdigest}"}
    })
  end
  ""
end
harness.tag_github_release("45", "Approved notes", true, "2026.9.29", mac: true, companion: ENV["COMPANION"] == "1")
puts JSON.generate(body: harness.instance_variable_get(:@body),
                   commands: harness.instance_variable_get(:@commands),
                   files: harness.instance_variable_get(:@files).map { |p| File.basename(p) })
"""
        result = self.ruby(source)
        self.assertIn("Approved notes", result["body"])
        self.assertEqual(len(result["files"]), 6)
        for arch, platform in (("arm64", "AppleSilicon"), ("x86_64", "Intel")):
            name = f"Plozz-{platform}.dmg"
            self.assertIn(f'/download/release/045/{name}"><img src="https://raw.githubusercontent.com/'
                          f'brandomoore/Plozz/refs/tags/release/045/docs/assets/readme/mac-{platform}.png"',
                          result["body"])
            self.assertIn(name, result["files"])
            self.assertIn(name + ".sha256", result["files"])
            self.assertIn(f"{arch}.xml", result["files"])
        companion = self.ruby(source, COMPANION="1")
        self.assertTrue(companion["body"].startswith("Existing paired notes"))
        self.assertIn("Approved notes", companion["body"])
        self.assertEqual(companion["files"], result["files"])
        commands = "\n".join(companion["commands"])
        self.assertIn("tag -a release/045-mac ", commands)
        self.assertNotIn("tag -a release/045 ", commands)
        self.assertIn("gh release upload release/045 ", commands)
        self.assertNotIn("gh release create", commands)
        self.assertNotIn("--clobber", commands)

    def test_altool_workaround_ignores_benign_resume_path_error_only(self) -> None:
        source = r"""
require "json"
require ENV.fetch("PIPELINE_HELPER")
module FastlaneCore
  module UI
    def self.verbose(*); end
  end
  class AltoolTransporterExecutor
    ERROR_REGEX = /(?:\*\*\*\s*)?ERROR:\s+(.+)/i
    attr_reader :errors
    def initialize; @errors = []; end
    def feed(line); parse_line(line, true); end
    private
    def parse_line(line, _hide_output)
      @errors << $1 if line =~ ERROR_REGEX
    end
  end
end
PlozzTestflightPipeline.install_altool_workaround!
benign = FastlaneCore::AltoolTransporterExecutor.new
benign.feed("2027-01-01 04:23:49.526 ERROR: [ContentDelivery.Uploader.7C99065800] Failed to create URL for 'CDUploaderStateInfoResumeFilePath'. The file doesn’t exist. (4) The file doesn’t exist.")
real = FastlaneCore::AltoolTransporterExecutor.new
real.feed("2027-01-01 04:23:49.526 ERROR: Asset validation failed (90062)")
puts JSON.generate(benign_errors: benign.errors, real_errors: real.errors)
"""
        gem = self.directory / "fastlane_core"
        gem.mkdir()
        (gem / "itunes_transporter.rb").write_text('raise "reloaded an already defined transporter"\n')
        result = self.ruby(source, RUBYLIB=str(self.directory))
        self.assertEqual(result["benign_errors"], [])
        self.assertEqual(result["real_errors"], ["Asset validation failed (90062)"])

    def test_empty_platform_fallback_retains_public_version(self) -> None:
        source = FASTFILE_HARNESS.split("module AppleBuildLease")[0] + r"""
entry = { "version" => "2026.9.29", "marketingVersion" => "2026.9.25", "build" => 45,
          "sections" => [{ "category" => "New",
            "items" => [{ "text" => "TV only", "platforms" => ["tvOS"] }] }] }
puts JSON.generate(
  authored: harness.release_notes_text(entry, "iOS"),
  fallback: harness.release_notes_text(entry, "iOS",
              empty_text: "No changes for this platform in this build.")
)
"""
        result = self.ruby(source)
        self.assertIsNone(result["authored"])
        self.assertEqual(result["fallback"],
                         "Plozz 2026.9.29 (45)\n\nNo changes for this platform in this build.")

    def test_github_release_title_uses_public_date_and_build(self) -> None:
        source = FASTFILE_HARNESS.split("module AppleBuildLease")[0] + r"""
def harness.sh(command)
  (@commands ||= []) << command
  ""
end
def harness.marketing_version; "2026.9.25"; end
harness.tag_github_release("45", "Approved notes", true, "2026.9.29")
puts JSON.generate(commands: harness.instance_variable_get(:@commands).map { |c| Shellwords.split(c) })
"""
        result = self.ruby(source)
        command = next(c for c in result["commands"] if ["gh", "release", "create"] == c[3:6])
        self.assertEqual(command[command.index("--title") + 1], "2026.9.29 (45)")
        self.assertIn("release/045", command)
        self.assertIn("--prerelease", command)

    def test_store_upload_reuses_matching_source_tag_without_publishing(self) -> None:
        source = FASTFILE_HARNESS.split("module AppleBuildLease")[0] + r"""
def harness.sh(command)
  (@commands ||= []) << command
  return "release/045\n" if command.include?("git tag --list")
  return "release/045\n" if command.include?("gh api") && ENV["EXISTING"] == "yes"
  ""
end
harness.define_singleton_method(:marketing_version) { "2026.9.25" }
harness.tag_github_release("45", "", false, "2026.9.29")
puts JSON.generate(commands: harness.instance_variable_get(:@commands))
"""
        commands = self.ruby(source, EXISTING="yes")["commands"]
        self.assertTrue(any("refs/tags/release/045^{commit}" in c and "rev-parse HEAD" in c for c in commands))
        self.assertTrue(any("git push origin refs/tags/release/045" in c for c in commands))
        self.assertFalse(any("tag -a" in c or "gh release" in c for c in commands))
        commands = self.ruby(source, EXISTING="no")["commands"]
        create, = [c for c in commands if "gh release create" in c]
        self.assertIn("--prerelease", create)
        self.assertNotIn("--latest", create)

    def test_failure_never_tags_or_blindly_retries(self) -> None:
        for scenario, last_event in (
            ("gate_failure", "gate"), ("archive_failure", "PlozziOS"),
            ("symbol_failure", "symbols both"), ("upload_failure", "upload both"),
        ):
            with self.subTest(scenario=scenario):
                result = self.ruby(FASTFILE_HARNESS, SCENARIO=scenario)
                self.assertIsNotNone(result["error"])
                self.assertEqual(result["events"][-1], last_event, result)
                self.assertNotIn("tag", result["events"])
                self.assertEqual(result["events"].count("number"), 1)
                expected_uploads = 1 if scenario == "upload_failure" else 0
                self.assertEqual(result["events"].count("upload both"), expected_uploads)

    def test_archive_layout_and_disc_validation_fail_before_publication(self) -> None:
        for scenario, message, last_event in (
            ("missing_archive", "Expected one archived app for tvOS", "Plozz"),
            ("ambiguous_archive", "Expected one archived app for tvOS", "Plozz"),
            ("disc_validation_failure", "disc validation failed", "validate disc Plozz"),
        ):
            with self.subTest(scenario=scenario):
                result = self.ruby(FASTFILE_HARNESS, SCENARIO=scenario)
                self.assertEqual(result["error"], message)
                self.assertEqual(result["events"][-1], last_event)
                for event in ("PlozziOS", "symbols both", "upload both", "tag"):
                    self.assertNotIn(event, result["events"])

    def test_symbol_preflight_stops_before_archiving(self) -> None:
        result = self.ruby(FASTFILE_HARNESS, SCENARIO="symbol_preflight_failure")
        self.assertEqual(result["events"], ["symbol preflight"])
        self.assertEqual(result["error"], "symbol preflight failed")

    def test_real_symbol_helpers_are_callable_before_the_build_lane(self) -> None:
        source = FASTFILE_HARNESS.split("module AppleBuildLease")[0] + r"""
def harness.sh(command)
  (@commands ||= []) << command
  raise "symbol check failed" if ENV["SCENARIO"] == "symbol_preflight_failure"
  ""
end
begin
  harness.require_sentry_symbols
  harness.upload_sentry_symbols
rescue => e
  error = e.message
end
puts JSON.generate(commands: harness.instance_variable_get(:@commands), error: error)
"""
        result = self.ruby(source)
        self.assertIsNone(result["error"])
        self.assertEqual(result["commands"], [
            "cd .. && python3 tools/upload-sentry-symbols.py --check",
            f"cd .. && python3 tools/upload-sentry-symbols.py {ROOT}/build/Plozz-tvOS.xcarchive",
            f"cd .. && python3 tools/upload-sentry-symbols.py {ROOT}/build/Plozz-iOS.xcarchive",
        ])
        failed = self.ruby(source, SCENARIO="symbol_preflight_failure")
        self.assertEqual(failed["error"], "symbol check failed")
        self.assertEqual(failed["commands"], result["commands"][:1])

    def test_app_store_symbols_precede_any_apple_changes(self) -> None:
        source = FASTFILE_HARNESS.replace("begin\n  harness.beta", """
def harness.sync_app_store_versions(*); @events << "Apple version"; end
def harness.upload_to_app_store(**); @events << "App Store upload"; end
def harness.apply_queued_store_screenshots; @events << "screenshots"; end
begin
  harness.release""")
        result = self.ruby(source)
        self.assertIsNone(result["error"], result)
        self.assertLess(result["events"].index("symbols both"), result["events"].index("Apple version"))
        self.assertEqual(result["events"].count("App Store upload"), 2)
        self.assertEqual(result["events"][-2:], ["screenshots", "tag"])
        failed = self.ruby(source, SCENARIO="symbol_failure")
        self.assertEqual(failed["error"], "symbols failed")
        self.assertNotIn("Apple version", failed["events"])
        self.assertNotIn("App Store upload", failed["events"])

    def test_package_options_are_private_and_not_xcargs(self) -> None:
        env = {
            "PLOZZ_FASTLANE_CLONED_SOURCE_PACKAGES": str(self.directory / "packages with spaces"),
            "PLOZZ_PACKAGE_CACHE_PATH": str(self.directory / "cache with spaces"),
            "GYM_CLONED_SOURCE_PACKAGES_PATH": "old-recovery-setting",
        }
        first = self.ruby(FASTFILE_HARNESS, **env)["options"]
        second = self.ruby(FASTFILE_HARNESS, **env)["options"]
        paths = [options["cloned_source_packages_path"] for options in first + second]
        self.assertEqual(len(set(paths)), 4)
        for options in first:
            self.assertTrue(options["cloned_source_packages_path"].startswith(env["PLOZZ_FASTLANE_CLONED_SOURCE_PACKAGES"] + "/"))
            self.assertEqual(options["package_cache_path"], env["PLOZZ_PACKAGE_CACHE_PATH"])
            self.assertTrue(options["disable_package_automatic_updates"])
            self.assertTrue(options["skip_package_repository_fetches"])
            self.assertFalse(options["skip_package_dependencies_resolution"])
            self.assertNotIn("Package", options["xcargs"])
            self.assertNotIn("packageCachePath", options["xcargs"])

    def test_real_gym_constructs_each_package_flag_once_in_every_phase(self) -> None:
        fastlane = shutil.which("fastlane")
        if not fastlane:
            self.skipTest("Fastlane is not installed")
        libexec = Path(fastlane).resolve().parent.parent / "libexec"
        if not (libexec / "gems").is_dir():
            self.skipTest("Non-Homebrew install: run command-construction test in its Ruby gem environment")
        options = self.ruby(
            FASTFILE_HARNESS,
            PLOZZ_FASTLANE_CLONED_SOURCE_PACKAGES=str(self.directory / "packages with spaces"),
            PLOZZ_PACKAGE_CACHE_PATH=str(self.directory / "cache with spaces"),
        )["options"][0]
        source = r"""
require "json"
require "gym"
require "pilot"
require "pilot/options"
require ENV.fetch("PIPELINE_HELPER")
require "shellwords"
FastlaneCore::Helper.define_singleton_method(:xcode_at_least?) { |_| true }
options = JSON.parse(ENV.fetch("BUILD_OPTIONS"), symbolize_names: true)
available = Gym::Options.available_options.map(&:key)
raise "unsupported option" unless (options.keys - available).empty?
options.delete(:project) # No generated Xcode project is required for this test.
options = FastlaneCore::Configuration.create(Gym::Options.available_options, options)
project = FastlaneCore::Project.allocate
project.instance_variable_set(:@options, options)
Gym.project = project
# Avoid Gym.config='s build-settings probes; exercise command construction only.
Gym.instance_variable_set(:@config, options)
Gym.cache = {}
commands = [
  project.build_xcodebuild_resolvepackagedependencies_command,
  project.build_xcodebuild_showbuildsettings_command,
  (["xcodebuild"] + Gym::BuildCommandGenerator.options + ["archive"]).join(" ")
]
job = PlozzTestflightPipeline.job(
  name: "tvOS", app_identifier: "com.thatcube.Plozz", platform: "appletvos",
  ipa: ENV.fetch("IPA"), version: "2026.9.17", build_number: "39",
  notes: "TV only", group: "Plozz External"
)
pilot = FastlaneCore::Configuration.create(
  Pilot::Options.available_options, job[:options].merge(api_key: { key: "fixture" })
)
raise "Pilot option changed" unless pilot[:groups] == ["Plozz External"] && pilot[:expire_previous_builds] == false
mac = PlozzTestflightPipeline.job(
  name: "macOS", app_identifier: "com.thatcube.Plozz", platform: "osx",
  pkg: ENV.fetch("PKG"), version: "2026.9.17", build_number: "40",
  notes: "Desktop", group: "Plozz External"
)
mac_pilot = FastlaneCore::Configuration.create(
  Pilot::Options.available_options, mac[:options].merge(api_key: { key: "fixture" })
)
raise "Wrong Mac artifact" unless mac_pilot[:app_platform] == "osx" && mac_pilot[:pkg] == ENV.fetch("PKG") && !mac_pilot[:ipa]
puts JSON.generate(commands: commands.map { |command| Shellwords.split(command) })
"""
        ipa = self.directory / "configuration-fixture.ipa"
        ipa.write_bytes(b"fixture")
        pkg = self.directory / "configuration-fixture.pkg"
        pkg.write_bytes(b"fixture")
        result = self.ruby(
            source, GEM_PATH=str(libexec), BUILD_OPTIONS=json.dumps(options),
            GYM_CLONED_SOURCE_PACKAGES_PATH="must-not-be-appended", IPA=str(ipa), PKG=str(pkg),
            PILOT_EXPIRE_PREVIOUS_BUILDS="true", PILOT_DISTRIBUTE_ONLY="true",
            PILOT_SKIP_SUBMISSION="true",
        )
        for tokens in result["commands"]:
            for flag in (
                "-clonedSourcePackagesDirPath", "-packageCachePath",
                "-disableAutomaticPackageResolution", "-skipPackageUpdates",
            ):
                self.assertEqual(tokens.count(flag), 1)
            self.assertEqual(tokens[tokens.index("-clonedSourcePackagesDirPath") + 1], options["cloned_source_packages_path"])
            self.assertEqual(tokens[tokens.index("-packageCachePath") + 1], options["package_cache_path"])

    def test_missing_release_lease_fails_before_launching(self) -> None:
        source = r"""
require ENV.fetch("PIPELINE_HELPER")
ENV.delete("APPLE_BUILD_LEASE_PROTOCOL")
Process.define_singleton_method(:spawn) { |*| raise "unexpected spawn" }
begin
  PlozzTestflightPipeline.upload_all(jobs: [], api_key: {}, output_root: ENV.fetch("SCRATCH"))
rescue => e
  puts JSON.generate(error: e.message)
end
"""
        result = self.ruby(source)
        self.assertIn("require the enclosing release's shared build lease", result["error"])

    def test_both_workers_overlap_and_keep_separate_state(self) -> None:
        result = self.run_supervisor()
        self.assertTrue(result["success"])
        tv, ios = result["results"]
        self.assertLess(max(tv["state"]["started"], ios["state"]["started"]), min(tv["state"]["finished"], ios["state"]["finished"]))
        self.assertEqual(tv["state"]["notes"], "TV only")
        self.assertEqual(ios["state"]["notes"], "iOS only")
        for child in result["results"]:
            self.assertTrue(child["reaped"])
            self.assertEqual(child["exit_status"], 0)
            with self.assertRaises(ProcessLookupError):
                os.kill(child["pid"], 0)
        for path in self.directory.rglob("*"):
            if path.is_file():
                self.assertNotIn(SECRET, path.read_text())

    def test_failed_worker_does_not_cancel_successful_sibling(self) -> None:
        result = self.run_supervisor(("failure", "success"))
        self.assertFalse(result["success"])
        self.assertEqual([child["outcome"] for child in result["results"]], ["failed", "succeeded"])
        self.assertEqual(result["results"][0]["exit_status"], 9)
        self.assertEqual(result["results"][0]["state"]["phase"], "uploaded")
        self.assertTrue(all(child["reaped"] for child in result["results"]))
        self.assertIn("do not rerun beta", result["message"])
        self.assertIn("iOS/iPadOS 2026.9.17 (39): succeeded", result["message"])

    def test_exit_zero_without_completion_is_not_success(self) -> None:
        result = self.run_supervisor(("missing_result", "success"))
        self.assertFalse(result["success"])
        self.assertEqual(result["results"][0]["outcome"], "failed")

    def test_gone_groups_are_retired_even_if_numeric_id_is_reused(self) -> None:
        source = r"""
require ENV.fetch("PIPELINE_HELPER")
results = %w[probe signal].map do |first|
  calls = []
  Process.define_singleton_method(:kill) do |signal, pid|
    calls << [signal, pid]
    raise Errno::ESRCH if calls.length == 1
    1 # This numeric PGID has now been reused by an unrelated process.
  end
  child = { "pid" => 12345, "reaped" => true }
  if first == "probe"
    PlozzTestflightPipeline.group_alive?(child)
  else
    PlozzTestflightPipeline.signal_group(child, "TERM")
  end
  PlozzTestflightPipeline.signal_group(child, "TERM")
  PlozzTestflightPipeline.signal_group(child, "KILL")
  PlozzTestflightPipeline.group_alive?(child)
  { calls: calls, child: child }
end
puts JSON.generate(results: results)
"""
        result = self.ruby(source)
        for case in result["results"]:
            self.assertEqual(len(case["calls"]), 1)
            self.assertTrue(case["child"]["group_gone"])

    def test_finished_group_is_not_signalled_again_after_sibling_finishes(self) -> None:
        source = SUPERVISOR.replace(
            "begin\n  results",
            """retired = {}
original_kill = Process.method(:kill)
Process.define_singleton_method(:kill) do |signal, pid|
  raise "retired group was revisited" if retired[pid]
  begin
    original_kill.call(signal, pid)
  rescue Errno::ESRCH
    retired[pid] = true
    raise
  end
end
begin
  results""",
        )
        worker = self.directory / "worker.rb"
        worker.write_text(FAKE_WORKER)
        result = self.ruby(
            source, WORKER=str(worker), JOBS=json.dumps(self.jobs(("failure", "success"))),
        )
        self.assertEqual([child["outcome"] for child in result["results"]], ["failed", "succeeded"])
        self.assertTrue(all(child["group_gone"] for child in result["results"]))
        self.assertTrue(all(child["reaped"] for child in result["results"]))

    def test_malformed_result_schema_fails_without_interrupting_other_reaping(self) -> None:
        worker = self.directory / "worker.rb"
        worker.write_text(FAKE_WORKER)
        malformed = [
            [], ["complete"], "complete", 1, True, None, {},
            {"phase": 1}, {"phase": "complete", "error_class": []},
        ]
        for value in malformed:
            with self.subTest(value=value):
                jobs = self.jobs(("malformed_result", "success"))
                jobs[0]["result_value"] = value
                result = self.ruby(SUPERVISOR, WORKER=str(worker), JOBS=json.dumps(jobs))
                self.assertFalse(result["success"])
                self.assertEqual([child["outcome"] for child in result["results"]], ["failed", "succeeded"])
                self.assertTrue(all(child["reaped"] for child in result["results"]))
                self.assertEqual(result["results"][0]["state"]["error_code"], "invalid_worker_result")
                self.assertIn("Worker result was not a valid status object.", result["message"])

    def test_second_spawn_failure_still_reaps_first_child(self) -> None:
        source = SUPERVISOR.replace(
            "begin\n  results",
            """spawn_count = 0
original_spawn = Process.method(:spawn)
Process.define_singleton_method(:spawn) do |*args|
  spawn_count += 1
  raise Errno::EAGAIN if spawn_count == 2
  original_spawn.call(*args)
end
begin
  results""",
        )
        worker = self.directory / "worker.rb"
        worker.write_text(FAKE_WORKER)
        result = self.ruby(source, WORKER=str(worker), JOBS=json.dumps(self.jobs()))
        self.assertFalse(result["success"])
        self.assertEqual(result["results"][0]["outcome"], "succeeded")
        self.assertTrue(result["results"][0]["reaped"])
        self.assertEqual(result["results"][1]["outcome"], "failed to start")

    def test_cancel_terminates_groups_and_reaps_both_workers(self) -> None:
        worker = self.directory / "worker.rb"
        worker.write_text(FAKE_WORKER)
        env = dict(self.env, WORKER=str(worker), JOBS=json.dumps(self.jobs(("hang", "hang"))))
        process = subprocess.Popen(
            [RUBY, "-e", SUPERVISOR], cwd=ROOT, env=env,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        )
        try:
            deadline = time.monotonic() + 10
            while len(list(self.directory.glob("runs/*/[01].json"))) < 2:
                if time.monotonic() >= deadline or process.poll() is not None:
                    self.fail("workers did not start")
                time.sleep(0.02)
            process.send_signal(signal.SIGTERM)
            stdout, stderr = process.communicate(timeout=10)
            self.assertEqual(process.returncode, 0, stderr)
            result = json.loads(stdout.splitlines()[-1])
            self.assertFalse(result["success"])
            for child in result["results"]:
                self.assertTrue(child["reaped"])
                self.assertEqual(child["outcome"], "cancelled")
                self.assertEqual(child["signal"], signal.SIGKILL)
                with self.assertRaises(ProcessLookupError):
                    os.kill(child["pid"], 0)
                descendant = child["state"]["descendant"]
                state = subprocess.run(
                    ["ps", "-p", str(descendant), "-o", "stat="],
                    text=True, capture_output=True, check=False,
                ).stdout.strip()
                self.assertTrue(not state or state.startswith("Z"), state)
        finally:
            if process.poll() is None:
                process.terminate()
                process.communicate(timeout=10)

    def test_ipa_identity_validation_rejects_stale_platform_artifact(self) -> None:
        ipa = self.directory / "fake.ipa"
        ipa.write_bytes(b"fixture")
        source = r"""
require ENV.fetch("PIPELINE_HELPER")
analyser = Object.new
def analyser.fetch_app_identifier(_); "com.thatcube.Plozz"; end
def analyser.fetch_app_platform(_); "appletvos"; end
def analyser.fetch_app_version(_); "2026.9.17"; end
def analyser.fetch_app_build(_); "38"; end
job = PlozzTestflightPipeline.job(
  name: "tvOS", app_identifier: "com.thatcube.Plozz", platform: "appletvos",
  ipa: ENV.fetch("IPA"), version: "2026.9.17", build_number: "39",
  notes: "TV only", group: "Plozz External"
)
begin
  PlozzTestflightPipeline.validate_jobs!([job], analyser: analyser)
rescue => e
  puts JSON.generate(error: e.message)
end
"""
        result = self.ruby(source, IPA=str(ipa))
        self.assertIn('IPA build_number "38" != approved "39"', result["error"])

    def test_exported_ipa_must_match_public_release_and_catalog_id(self) -> None:
        ipa = self.directory / "release.ipa"
        ipa.write_bytes(b"fixture")
        source = r"""
require ENV.fetch("PIPELINE_HELPER")
analyser = Object.new
def analyser.fetch_app_identifier(_); "com.thatcube.Plozz"; end
def analyser.fetch_app_platform(_); "appletvos"; end
def analyser.fetch_app_version(_); "2026.9.25"; end
def analyser.fetch_app_build(_); "45"; end
def analyser.fetch_info_plist_file(_); JSON.parse(ENV.fetch("PLIST")); end
job = PlozzTestflightPipeline.job(
  name: "tvOS", app_identifier: "com.thatcube.Plozz", platform: "appletvos",
  ipa: ENV.fetch("IPA"), version: "2026.9.25", build_number: "45",
  release_version: "2026.9.29", release_id: "release/045",
  notes: "TV only", group: "Plozz External"
)
begin
  PlozzTestflightPipeline.validate_jobs!([job], analyser: analyser)
rescue => e
  error = e.message
end
puts JSON.generate(error: error)
"""
        for plist, valid in (
            ({"PlozzReleaseVersion": "2026.9.29", "PlozzReleaseID": "release/045"}, True),
            ({"PlozzReleaseVersion": "2026.9.30", "PlozzReleaseID": "release/045"}, False),
            ({"PlozzReleaseVersion": "2026.9.29", "PlozzReleaseID": "release/044"}, False),
            ({"PlozzReleaseVersion": "2026.9.29.1", "PlozzReleaseID": "release/045"}, False),
            ({}, False), (None, False),
        ):
            with self.subTest(plist=plist):
                result = self.ruby(source, IPA=str(ipa), PLIST=json.dumps(plist))
                self.assertEqual(result["error"] is None, valid, result)
                if not valid:
                    self.assertIn("does not match the approved release", result["error"])

    def test_mac_worker_refuses_a_matching_build_on_the_wrong_platform(self) -> None:
        worker = self.directory / "mac-worker.rb"
        worker.write_text(MOCK_PILOT_WORKER)
        jobs = [{"name": "macOS", "options": {"app_version": "2026.9.17", "build_number": "39",
                 "changelog": "TV only", "app_platform": "osx", "groups": ["Plozz External"]}}]
        for platform in ("MAC_OS", "IOS"):
            result = self.ruby(SUPERVISOR, WORKER=str(worker), JOBS=json.dumps(jobs),
                               WORKER_SCENARIO="success", PROCESSED_PLATFORM=platform)
            self.assertEqual(result["success"], platform == "MAC_OS")
            if platform == "IOS":
                self.assertEqual(result["results"][0]["state"]["error_code"], "uploaded_build_mismatch")

    def test_worker_reports_exact_stages_and_observed_external_state(self) -> None:
        worker = self.directory / "pilot-worker.rb"
        worker.write_text(MOCK_PILOT_WORKER)
        job = {
            "name": "tvOS",
            "options": {
                "app_version": "2026.9.17", "build_number": "39", "changelog": "TV only",
                "groups": ["Plozz External"],
            },
        }
        for scenario, expected in (
            ("success", "complete"), ("missing_group", "starting"),
            ("upload_failure", "uploading"), ("processing_failure", "uploaded"),
            ("wrong_build", "uploaded"), ("distribution_failure", "distributing"),
        ):
            with self.subTest(scenario=scenario):
                result = self.ruby(
                    SUPERVISOR, WORKER=str(worker), JOBS=json.dumps([job]),
                    WORKER_SCENARIO=scenario,
                )
                state = result["results"][0]["state"]
                self.assertEqual(state["phase"], expected)
                self.assertEqual(result["success"], scenario == "success")
                if scenario in ("missing_group", "wrong_build"):
                    expected_code, expected_reason = {
                        "missing_group": ("external_group_missing", "Required external TestFlight group is missing."),
                        "wrong_build": (
                            "uploaded_build_mismatch",
                            "Apple returned a different version or build; distribution was refused.",
                        ),
                    }[scenario]
                    self.assertEqual(state["error_code"], expected_code)
                    self.assertEqual(state["reason"], expected_reason)
                    self.assertIn(expected_code, result["message"])
                    self.assertIn(expected_reason, result["message"])
                elif scenario != "success":
                    self.assertNotIn("reason", state)
                    self.assertNotIn("error_code", state)
                self.assertNotIn(SECRET, json.dumps(result))
                self.assertNotIn(SECRET, Path(result["results"][0]["log"]).read_text())
                if scenario == "success":
                    self.assertEqual(state["external_state"], "WAITING_FOR_BETA_REVIEW")
                    self.assertIn("external_state=WAITING_FOR_BETA_REVIEW", self.ruby(
                        'require ENV.fetch("PIPELINE_HELPER"); puts JSON.generate(text: '
                        'PlozzTestflightPipeline.describe(JSON.parse(ENV.fetch("RESULT"))))',
                        RESULT=json.dumps(result["results"][0]),
                    )["text"])

    def real_lease_scenario(self, scenario: str) -> None:
        # The production helper explicitly supports sentinel-backed test HOME
        # roots under TMPDIR. Keep that entire namespace inside this checkout.
        temporary_root = self.directory / "temporary-storage"
        home = temporary_root / "home"
        policy = home / ".config/smart-disk-maintenance"
        home.mkdir(parents=True, mode=0o700)
        policy.mkdir(parents=True, mode=0o700)
        sentinel = policy / ".apple-build-interlock-test-root"
        sentinel.touch(mode=0o600)
        lease_root = policy / "apple-build-interlock-v1"
        worker = self.directory / "real-lease-worker.rb"
        coordinator = self.directory / "real-lease-coordinator.rb"
        worker.write_text(REAL_LEASE_WORKER)
        coordinator.write_text(REAL_LEASE_COORDINATOR)
        env = {
            key: value for key, value in self.env.items()
            if not key.startswith(("APPLE_BUILD_LEASE_", "APPLE_BUILD_INTERLOCK_"))
        }
        scenarios = ("failure", "success") if scenario == "failure" else ("success", "success")
        env.update(
            HOME=str(home), TMPDIR=str(temporary_root),
            APPLE_BUILD_INTERLOCK_TESTING="1", APPLE_BUILD_INTERLOCK_TEST_ROOT=str(lease_root),
            REPO_ROOT=str(ROOT), WORKER=str(worker), JOBS=json.dumps(self.jobs(scenarios)),
        )
        process = subprocess.Popen(
            [str(ROOT / "tools/with-apple-build-lease.sh"), "test/fastlane-release", "--", RUBY, str(coordinator)],
            cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            text=True, start_new_session=True,
        )
        children = []
        coordinator_pid = None

        def wait_until(condition):
            deadline = time.monotonic() + 15
            while not condition():
                if process.poll() is not None:
                    stdout, stderr = process.communicate()
                    self.fail(f"lease fixture exited {process.returncode}: {stdout}\n{stderr}")
                if time.monotonic() >= deadline:
                    self.fail("timed out waiting for isolated lease fixture")
                time.sleep(0.02)

        def records():
            return [json.loads(path.read_text()) for path in (lease_root / "leases").glob("*.json")]

        def assert_locked():
            with (lease_root / "coordination.lock").open("r+") as lock:
                with self.assertRaises(BlockingIOError):
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

        def lock_available():
            with (lease_root / "coordination.lock").open("r+") as lock:
                try:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    return False
                fcntl.flock(lock, fcntl.LOCK_UN)
                return True

        try:
            wait_until(lambda: (self.directory / "coordinator.json").is_file())
            initial = json.loads((self.directory / "coordinator.json").read_text())
            coordinator_pid = initial["coordinator_pid"]
            self.assertEqual((initial["proof_fd"], initial["lock_fd"]), (8, 9))
            wait_until(lambda: len(list(self.directory.glob("runs/*/[01].json"))) == 2)
            states = sorted(self.directory.glob("runs/*/[01].json"))
            children = [json.loads(path.read_text()) for path in states]
            record = records()
            self.assertEqual(len(record), 1)
            self.assertEqual(record[0]["request_pid"], process.pid)
            self.assertEqual(record[0]["state"], "active")
            self.assertEqual(record[0]["lease_id"], initial["lease_id"])
            lock_stat = (lease_root / "coordination.lock").stat()
            for child in children:
                self.assertEqual((child["proof_fd"], child["lock_fd"]), (8, 9))
                self.assertEqual(child["lease_id"], initial["lease_id"])
                self.assertEqual(child["descriptors"]["9"], {"device": lock_stat.st_dev, "inode": lock_stat.st_ino})
                self.assertEqual(child["descriptors"]["8"], children[0]["descriptors"]["8"])
            assert_locked()

            if scenario == "cancel":
                # Signal only this fixture's coordinator, never the host lease.
                os.kill(coordinator_pid, signal.SIGTERM)
            else:
                (self.directory / "finish-appletvos").touch()
                expected_phase = "failed" if scenario == "failure" else "complete"
                wait_until(lambda: json.loads(states[0].read_text())["phase"] == expected_phase)
                self.assertEqual(json.loads(states[1].read_text())["phase"], "uploading")
                self.assertEqual(records()[0]["state"], "active")
                assert_locked()
                (self.directory / "finish-ios").touch()

            wait_until(lambda: (self.directory / "before-release.json").is_file())
            report = json.loads((self.directory / "before-release.json").read_text())
            self.assertTrue(report["children_reaped"])
            self.assertTrue(all(child["reaped"] for child in report["results"]))
            self.assertEqual(report["record_before_release"]["state"], "active")
            self.assertEqual(len(records()), 1)
            assert_locked()
            expected = {
                "success": ["succeeded", "succeeded"],
                "failure": ["failed", "succeeded"],
                "cancel": ["cancelled", "cancelled"],
            }
            self.assertEqual([child["outcome"] for child in report["results"]], expected[scenario])
            for child in children:
                with self.assertRaises(ProcessLookupError):
                    os.kill(child["pid"], 0)

            (self.directory / "allow-coordinator-exit").touch()
            stdout, stderr = process.communicate(timeout=15)
            self.assertEqual(process.returncode, 0 if scenario == "success" else 1, stderr)
            self.assertEqual(json.loads(stdout.splitlines()[-1])["success"], scenario == "success")
            if scenario == "success":
                deadline = time.monotonic() + 15
                while records() and time.monotonic() < deadline:
                    time.sleep(0.02)
                self.assertEqual(records(), [])
            else:
                # Failed/cancelled owner retains evidence, not a clean release.
                self.assertEqual(len(records()), 1)
                self.assertEqual(records()[0]["state"], "active")
                self.assertNotIn("release_requested_at", records()[0])
            deadline = time.monotonic() + 15
            while not lock_available() and time.monotonic() < deadline:
                time.sleep(0.02)
            self.assertTrue(lock_available())
        finally:
            for gate in ("finish-appletvos", "finish-ios", "allow-coordinator-exit"):
                (self.directory / gate).touch()
            if process.poll() is None:
                if coordinator_pid is not None:
                    try:
                        os.kill(coordinator_pid, signal.SIGTERM)
                    except ProcessLookupError:
                        pass
                try:
                    process.communicate(timeout=10)
                except subprocess.TimeoutExpired:
                    # Only the new fixture session and its recorded workers.
                    for child in children:
                        try:
                            os.killpg(child["pid"], signal.SIGKILL)
                        except ProcessLookupError:
                            pass
                    os.killpg(process.pid, signal.SIGKILL)
                    process.communicate(timeout=10)

    def test_real_lease_success_preserves_descriptors_until_both_workers_reaped(self) -> None:
        self.real_lease_scenario("success")

    def test_real_lease_partial_failure_reaps_both_and_retains_evidence(self) -> None:
        self.real_lease_scenario("failure")

    def test_real_lease_cancellation_reaps_both_and_retains_evidence(self) -> None:
        self.real_lease_scenario("cancel")


if __name__ == "__main__":
    unittest.main()
