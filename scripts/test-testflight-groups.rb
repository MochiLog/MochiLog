#!/usr/bin/env ruby
# frozen_string_literal: true
require "minitest/autorun"
require "stringio"
require "tmpdir"
require_relative "release-locales"
require_relative "testflight-groups"
require_relative "testflight-beta-review"

class TestFlightGroupsTest < Minitest::Test
  class API
    attr_reader :posts
    def initialize(groups, pending: {})
      @groups, @pending, @posts, @assigned = groups, pending.dup, [], {}
    end
    def get(path, _params = {})
      return { "data" => @groups } if path == "/betaGroups"
      id = path.split("/")[2]
      remaining = @pending.fetch(id, 0)
      @pending[id] = remaining - 1 if remaining.positive?
      linked = @assigned[id] || (remaining.zero? && @groups.find { |g| g["id"] == id }.dig("attributes", "hasAccessToAllBuilds"))
      { "data" => linked ? [{ "id" => "build" }] : [] }
    end
    def post(path, body)
      @posts << [path, body]
      @assigned[path.split("/")[2]] = true
    end
  end

  def group(id, internal:, automatic: false)
    { "id" => id, "attributes" => { "name" => id,
      "isInternalGroup" => internal, "hasAccessToAllBuilds" => automatic } }
  end

  def assign(api, **options)
    time = 0
    TestFlightGroups.assign(api, "app", "build", **options, timeout: 30, poll: 10,
      clock: -> { time }, sleeper: ->(seconds) { time += seconds }, output: StringIO.new)
  end

  def test_automatic_propagation_never_posts_an_internal_build
    api = API.new([group("internal", internal: true, automatic: true), group("external", internal: false)],
      pending: { "internal" => 2 })
    assert_equal 1, assign(api)
    assert_equal ["/betaGroups/external/relationships/builds"], api.posts.map(&:first)
  end

  def test_unconfirmed_automatic_access_is_a_failure
    api = API.new([group("internal", internal: true, automatic: true)], pending: { "internal" => 100 })
    assert_raises(RuntimeError) { assign(api) }
    assert_empty api.posts
  end

  def test_manual_internal_groups_are_assigned_and_external_can_be_excluded
    api = API.new([group("internal", internal: true), group("external", internal: false)])
    assert_equal 0, assign(api, include_external: false)
    assert_equal ["/betaGroups/internal/relationships/builds"], api.posts.map(&:first)
  end

  def test_no_groups_never_creates_a_group_or_invites_testers
    api = API.new([])
    assert_raises(RuntimeError) { assign(api) }
    assert_empty api.posts
  end
end

class TestFlightBetaReviewTest < Minitest::Test
  READY = "READY_FOR_BETA_SUBMISSION"
  WAITING = "WAITING_FOR_BETA_REVIEW"
  CONFLICT = "ENTITY_UNPROCESSABLE.ANOTHER_BUILD_IN_REVIEW"
  SUBMISSION = "/betaAppReviewSubmissions"

  class API
    attr_reader :calls, :pages, :states, :errors

    def initialize
      @calls, @pages, @states, @errors = [], {}, {}, []
    end

    def get(path, params = {})
      @calls << [:get, path, params]
      return @pages.fetch(params["cursor"]) if path == "/builds"

      states = @states.fetch(path)
      state = states.length > 1 ? states.shift : states.fetch(0)
      { "data" => { "attributes" => { "externalBuildState" => state } } }
    end

    def post(path, body)
      @calls << [:post, path, body]
      raise @errors.shift unless @errors.empty?
    end

    def patch(path, body)
      @calls << [:patch, path, body]
    end
  end

  def build(id, number, train: "train", expired: false)
    { "id" => id, "attributes" => { "version" => number, "expired" => expired },
      "relationships" => { "preReleaseVersion" => { "data" => { "id" => train } } } }
  end

  def page(*builds, version: "4.4.0")
    { "data" => builds, "included" => [
      { "type" => "preReleaseVersions", "id" => "train", "attributes" => { "version" => version } },
      { "type" => "preReleaseVersions", "id" => "other", "attributes" => { "version" => "4.3.0" } }
    ] }
  end

  def error(status: "422", code: CONFLICT)
    AppStoreConnect::Error.new("POST", SUBMISSION, status, [{ "code" => code, "detail" => CONFLICT }])
  end

  def setup
    @api = API.new
    @api.states["/builds/target/buildBetaDetail"] = [READY, WAITING]
    @api.states["/builds/old/buildBetaDetail"] = [WAITING]
    @api.pages[nil] = page(build("old", "1089"))
    @target_get = [:get, "/builds/target/buildBetaDetail", {}]
    @post = [:post, SUBMISSION, { data: { type: "betaAppReviewSubmissions",
      relationships: { build: { data: { type: "builds", id: "target" } } } } }]
    @list = [:get, "/builds", { "filter[app]" => "app", "filter[preReleaseVersion]" => "train",
      "filter[expired]" => "false", "include" => "preReleaseVersion", "limit" => "200" }]
    @patch = [:patch, "/builds/old", { data: { type: "builds", id: "old", attributes: { expired: true } } }]
  end

  def submit
    TestFlightBetaReview.submit_if_needed(@api, "app", build("target", "1091"), "4.4.0",
      sleeper: ->(seconds) { @api.calls << [:sleep, seconds] }, output: StringIO.new)
  end

  def test_success_does_not_look_up_other_builds
    submit
    assert_equal [@target_get, @post, @target_get], @api.calls
  end

  def test_only_expires_older_waiting_build_after_conflict
    @api.errors << error
    @api.pages[nil] = page(build("old", "1089"), build("new", "1092"), build("target", "1091"))
    @api.states["/builds/target/buildBetaDetail"] = [READY, READY, WAITING]
    submit
    assert_equal [@target_get, @post, @list, [:get, "/builds/old/buildBetaDetail", {}],
      @patch, [:sleep, 15], @target_get, @post, @target_get], @api.calls
  end

  def test_no_eligible_build_preserves_original_error
    original = error
    @api.errors << original
    @api.pages[nil] = page(build("target", "1088"), build("equal", "1091"), build("new", "1092"),
      build("expired", "1089", expired: true), build("invalid", "1089.1"), build("invalid2", "1089x"),
      build("different", "1089", train: "other"), build("testing", "1089"))
    @api.states["/builds/testing/buildBetaDetail"] = ["IN_BETA_TESTING"]
    assert_same original, assert_raises(AppStoreConnect::Error) { submit }
    assert_equal [@target_get, @post, @list, [:get, "/builds/testing/buildBetaDetail", {}]], @api.calls
  end

  def test_train_version_must_match_exactly_even_when_id_matches
    original = error
    @api.errors << original
    @api.pages[nil] = page(build("old", "1089"), version: "4.4.0.1")
    assert_same original, assert_raises(AppStoreConnect::Error) { submit }
    assert_equal [@target_get, @post, @list], @api.calls
  end

  def test_other_errors_do_not_trigger_recovery
    [error(status: "409"), error(code: "ENTITY_UNPROCESSABLE.OTHER")].each do |original|
      @api.states["/builds/target/buildBetaDetail"] = [READY]
      @api.errors << original
      assert_same original, assert_raises(AppStoreConnect::Error) { submit }
      assert_equal [@target_get, @post], @api.calls
      @api.calls.clear
    end
  end

  def test_in_review_on_second_page_and_transient_conflict_only_expire_once
    @api.pages[nil] = page(build("new", "1092")).merge(
      "links" => { "next" => "https://api.appstoreconnect.apple.com/v1/builds?cursor=next" })
    @api.pages["next"] = page(build("old", "1089"))
    @api.states["/builds/old/buildBetaDetail"] = ["IN_BETA_REVIEW"]
    @api.states["/builds/target/buildBetaDetail"] = [READY, "PROCESSING", READY, READY, WAITING]
    @api.errors.push(error, error)
    submit
    assert_equal [@target_get, @post, @list, [:get, "/builds", @list.last.merge("cursor" => "next")],
      [:get, "/builds/old/buildBetaDetail", {}], @patch, [:sleep, 15], @target_get,
      [:sleep, 15], @target_get, @post, [:sleep, 15], @target_get, @post, @target_get], @api.calls
  end

  def test_persistent_conflict_stops_without_expiring_more_builds
    @api.states["/builds/target/buildBetaDetail"] = [READY]
    @api.errors.concat(Array.new(6) { error })
    last = @api.errors.last
    assert_same last, assert_raises(AppStoreConnect::Error) { submit }
    assert_equal 5, @api.calls.count([:sleep, 15])
    assert_equal 6, @api.calls.count(@post)
    assert_equal [@patch], @api.calls.select { |call| call.first == :patch }
    assert_equal 1, @api.calls.count(@list)
  end

  def test_target_that_never_becomes_ready_is_not_resubmitted
    @api.states["/builds/target/buildBetaDetail"] = [READY, "PROCESSING"]
    @api.errors << error
    failure = assert_raises(RuntimeError) { submit }
    assert_match(/did not become ready/, failure.message)
    assert_equal 5, @api.calls.count([:sleep, 15])
    assert_equal 1, @api.calls.count(@post)
  end

  def test_unrelated_resubmission_error_stops_immediately
    @api.states["/builds/target/buildBetaDetail"] = [READY]
    failure = error(code: "ENTITY_UNPROCESSABLE.OTHER")
    @api.errors.push(error, failure)
    assert_same failure, assert_raises(AppStoreConnect::Error) { submit }
    assert_equal 1, @api.calls.count([:sleep, 15])
    assert_equal 2, @api.calls.count(@post)
  end
end

class TestFlightNotesTest < Minitest::Test
  def test_only_matching_optional_notes_are_published
    Dir.mktmpdir do |directory|
      %w[ja en-US].each { |locale| File.write(File.join(directory, "#{locale}.txt"), "4.4.0\n#{locale}") }
      notes = -> { ReleaseLocales.testflight_notes("4.4.0", directory: directory) }
      assert_equal %w[ja en-US], notes.call.keys
      File.write(File.join(directory, "zh-Hans.txt"), "4.3.0\n旧版")
      File.write(File.join(directory, "zh-Hant.txt"), "4.4.0\n測試版")
      assert_equal %w[ja en-US zh-Hant], notes.call.keys
      File.write(File.join(directory, "zh-Hans.txt"), "4.4.0\n测试版")
      assert_equal %w[ja en-US zh-Hans zh-Hant], notes.call.keys
      %w[ko es-MX fr-FR de-DE pt-BR vi th tr].each do |locale|
        File.write(File.join(directory, "#{locale}.txt"), "4.4.0\n#{locale}")
      end
      assert_equal %w[ja en-US zh-Hans zh-Hant ko es-MX fr-FR de-DE pt-BR vi th tr], notes.call.keys
      File.write(File.join(directory, "ja.txt"), "4.3.0")
      assert_raises(RuntimeError) { notes.call }
      File.delete(File.join(directory, "ja.txt"))
      assert_raises(Errno::ENOENT) { notes.call }
    end
  end
end
