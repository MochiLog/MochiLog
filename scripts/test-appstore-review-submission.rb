# frozen_string_literal: true
require "minitest/autorun"
require "tmpdir"
require_relative "prepare-appstore-version"
require_relative "submit-appstore-review"

class AppStoreVersionTest < Minitest::Test
  class API
    attr_reader :mutations

    def initialize(result)
      @result = result
      @mutations = []
    end

    def patch(path, body)
      @mutations << [:patch, path, body]
      {"data" => @result}
    end

    def post(path, body)
      @mutations << [:post, path, body]
      {"data" => @result}
    end
  end

  def version(number, state, platform: "IOS", id: "draft")
    {"id" => id, "attributes" => {"platform" => platform, "versionString" => number, "appVersionState" => state}}
  end

  def setup
    @withdrawn = version("4.3.0", "DEVELOPER_REJECTED")
    @target = version("4.4.0", "PREPARE_FOR_SUBMISSION")
    @api = API.new(@target)
  end

  def resolve(*versions, prepare: true)
    AppStoreVersion.resolve(@api, app: "app", versions: versions, version: "4.4.0", prepare: prepare)
  end

  def test_exact_ios_version_takes_priority
    existing = version("4.4.0", "REJECTED", id: "existing")
    assert_same existing, resolve(version("4.4.0", "REJECTED", platform: "MAC_OS"), @withdrawn, existing)
    assert_empty @api.mutations
  end

  def test_withdrawn_draft_is_renamed_in_place
    output, = capture_io { assert_same @target, resolve(@withdrawn) }
    %w[4.3.0 DEVELOPER_REJECTED 4.4.0].each { |value| assert_includes output, value }
    assert_equal [[:patch, "/appStoreVersions/draft", {data: {
      type: "appStoreVersions", id: "draft", attributes: {versionString: "4.4.0"}
    }}]], @api.mutations
  end

  def test_multiple_editable_versions_cannot_mutate
    other = {"id" => "other", "attributes" => {"platform" => "IOS", "versionString" => "4.2.0",
      "appStoreState" => "METADATA_REJECTED"}}
    assert_raises(RuntimeError) { resolve(@withdrawn, other) }
    assert_empty @api.mutations
  end

  def test_only_creates_when_no_ios_draft_is_editable
    assert_same @target, resolve(version("4.2.0", "READY_FOR_SALE"), version("4.4.0", "REJECTED", platform: "TV_OS"))
    assert_equal [[:post, "/appStoreVersions", {data: {
      type: "appStoreVersions", attributes: {platform: "IOS", versionString: "4.4.0", releaseType: "AFTER_APPROVAL"},
      relationships: {app: {data: {type: "apps", id: "app"}}}
    }}]], @api.mutations
  end

  def test_other_modes_never_rename_or_create
    assert_nil resolve(@withdrawn, prepare: false)
    assert_nil resolve(prepare: false)
    assert_same @target, resolve(@target, prepare: false)
    assert_empty @api.mutations
  end

  def test_only_version_can_vary_in_asset_reference
    fields = {device: "iphone", locale: "en-US", filename: "iphone_01_home.png", checksum: "0123456789abcdef"}
    reference = "MochiLog 4.4.0 iphone en-US iphone_01_home.png 0123456789abcdef"
    assert AppStoreVersion.matching_asset_reference?(reference, **fields)
    assert AppStoreVersion.matching_asset_reference?(reference.sub("4.4.0", "4.3.0"), **fields)
    [nil, reference.sub("0123", "abcd"), reference.sub("iphone", "ipad"), reference.sub("en-US", "ja"),
      reference.sub("home", "details"), reference.sub(".png", "Xpng"), reference.sub("4.4.0", "4.4.0 extra"),
      "extra #{reference}", "#{reference}\n"].each do |invalid|
      refute AppStoreVersion.matching_asset_reference?(invalid, **fields), invalid.inspect
    end
  end

  def test_screenshots_and_creative_must_match_local_bytes_and_filename
    {"iphone" => "iphone_01_home.png", "creative" => "header.png"}.each do |device, filename|
      bytes = File.binread(File.expand_path("../fastlane/store-assets/#{device}/ja/#{filename}", __dir__))
      fields = {device: device, locale: "ja", filename: filename}
      reference = "MochiLog 4.3.0 #{device} ja #{filename} #{Digest::SHA256.hexdigest(bytes)[0, 16]}"
      image = {"attributes" => {"fileName" => filename, "referenceName" => reference}}
      AppStoreVersion.verify_asset!(image, **fields)
      image["attributes"]["fileName"] = "other.png"
      assert_raises(RuntimeError) { AppStoreVersion.verify_asset!(image, **fields) }
      image["attributes"]["fileName"] = filename
      bytes.setbyte(0, bytes.getbyte(0) ^ 1)
      image["attributes"]["referenceName"] = "MochiLog 4.4.0 #{device} ja #{filename} #{Digest::SHA256.hexdigest(bytes)[0, 16]}"
      assert_raises(RuntimeError) { AppStoreVersion.verify_asset!(image, **fields) }
    end
  end
end

class AppStoreReviewSubmissionTest < Minitest::Test
  class API
    attr_reader :mutations
    attr_accessor :beta_state, :internal_state, :reviews, :rows, :selected_number, :change_build

    def initialize
      @mutations, @reviews, @rows = [], [], []
      @beta_state, @selected_number, @submitted = "IN_BETA_TESTING", "1063", false
      @internal_state = "IN_BETA_TESTING"
      @build_reads = 0
    end

    def get(path, params = {})
      case path
      when "/appStoreVersions/version/build"
        @build_reads += 1
        {"data" => {"id" => (@change_build && @build_reads > 1 ? "other" : "build"),
          "attributes" => {"version" => @selected_number, "processingState" => "VALID", "expired" => false}}}
      when "/builds/build/buildBetaDetail"
        {"data" => {"attributes" => {"externalBuildState" => @beta_state, "internalBuildState" => @internal_state}}}
      when "/reviewSubmissions"
        {"data" => @reviews}
      when %r{\A/reviewSubmissions/[^/]+/items\z}
        raise "Request the version relationship explicitly" unless params["include"] == "appStoreVersion"
        {"data" => @rows}
      when "/reviewSubmissions/review"
        {"data" => {"id" => "review", "attributes" => {"state" => @submitted ? "WAITING_FOR_REVIEW" : "READY_FOR_REVIEW"}}}
      when "/appStoreVersions/version"
        {"data" => {"id" => "version", "attributes" => {"appVersionState" => "WAITING_FOR_REVIEW"}}}
      else
        raise "Unexpected API request: #{path}"
      end
    end

    def post(path, body)
      @mutations << [path, body]
      if path == "/reviewSubmissionItems"
        @rows = [{"relationships" => {"appStoreVersion" => {"data" => {"id" => "version"}}}}]
      end
      {"data" => {"id" => path == "/reviewSubmissions" ? "review" : "item"}}
    end

    def patch(path, body)
      @mutations << [path, body]
      @submitted = true
      get(path)
    end
  end

  def submit(api, allow_internal_testflight: false)
    Dir.mktmpdir("mochilog-review-test") do |directory|
      capture_io do
        AppStoreReviewSubmission.submit(api, app: "app", version: {"id" => "version"},
          build: "1063", output: directory, allow_internal_testflight: allow_internal_testflight,
          sleeper: ->(_) {})
      end
    end
  end

  def test_only_requested_version_is_submitted_after_testflight
    api = API.new
    submit(api)
    assert_equal ["/reviewSubmissions", "/reviewSubmissionItems", "/reviewSubmissions/review"], api.mutations.map(&:first)
    assert_equal({submitted: true}, api.mutations.last.last.fetch(:data).fetch(:attributes))
  end

  def test_unpublished_beta_or_wrong_build_cannot_mutate
    api = API.new
    api.beta_state = "WAITING_FOR_BETA_REVIEW"
    assert_raises(RuntimeError) { submit(api) }
    assert_empty api.mutations
    api = API.new
    api.selected_number = "1062"
    assert_raises(RuntimeError) { submit(api) }
    assert_empty api.mutations
  end

  def test_explicit_parallel_review_requires_internal_availability_and_external_submission
    %w[WAITING_FOR_BETA_REVIEW IN_BETA_REVIEW].each do |state|
      api = API.new
      api.beta_state = state
      submit(api, allow_internal_testflight: true)
      assert_equal({submitted: true}, api.mutations.last.last.fetch(:data).fetch(:attributes))
    end
  end

  def test_parallel_review_cannot_submit_an_unavailable_or_rejected_beta
    %w[PROCESSING READY_FOR_BETA_TESTING].each do |state|
      api = API.new
      api.beta_state = "WAITING_FOR_BETA_REVIEW"
      api.internal_state = state
      assert_raises(RuntimeError) { submit(api, allow_internal_testflight: true) }
      assert_empty api.mutations
    end
    %w[READY_FOR_BETA_SUBMISSION BETA_REJECTED EXPIRED].each do |state|
      api = API.new
      api.beta_state = state
      assert_raises(RuntimeError) { submit(api, allow_internal_testflight: true) }
      assert_empty api.mutations
    end
  end

  def test_active_foreign_submission_is_never_modified
    api = API.new
    api.reviews = [{"id" => "review", "attributes" => {"platform" => "IOS", "state" => "IN_REVIEW"}}]
    api.rows = [{"relationships" => {"appStoreVersion" => {"data" => {"id" => "other"}}}}]
    assert_raises(RuntimeError) { submit(api) }
    assert_empty api.mutations
  end

  def test_existing_target_draft_is_reused_without_adding_another_item
    api = API.new
    api.reviews = [{"id" => "review", "attributes" => {"platform" => "IOS", "state" => "READY_FOR_REVIEW"}}]
    api.rows = [{"relationships" => {"appStoreVersion" => {"data" => {"id" => "version"}}}}]
    submit(api)
    assert_equal ["/reviewSubmissions/review"], api.mutations.map(&:first)
  end

  def test_already_submitted_target_is_idempotent
    api = API.new
    api.reviews = [{"id" => "review", "attributes" => {"platform" => "IOS", "state" => "WAITING_FOR_REVIEW"}}]
    api.rows = [{"relationships" => {"appStoreVersion" => {"data" => {"id" => "version"}}}}]
    submit(api)
    assert_empty api.mutations
  end

  def test_changed_build_is_not_submitted
    api = API.new
    api.change_build = true
    assert_raises(RuntimeError) { submit(api) }
    refute api.mutations.any? { |_, body| body.dig(:data, :attributes, :submitted) }
  end
end
