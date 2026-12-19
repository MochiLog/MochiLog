# frozen_string_literal: true
require "minitest/autorun"
require "stringio"
require_relative "appstore-territories"

class AppStoreTerritoriesTest < Minitest::Test
  class API
    PATH = "/v2/appAvailabilities/availability/territoryAvailabilities"
    attr_reader :app, :gets, :patches, :rows
    attr_accessor :next_url, :ignore_changes

    def initialize
      @app = { "id" => "6756904240", "attributes" => { "bundleId" => "net.ryuya-dev.MochiLog" } }
      @gets, @patches = [], []
      @rows = [
        row("HKG", "hk", false), row("TWN", "tw", true),
        row("CHN", "cn", false, ["ICP_NUMBER_MISSING"]), row("MAC", "mo", false)
      ]
      @next_url = "https://api.appstoreconnect.apple.com#{PATH}?cursor=page%2B2"
    end

    def row(code, id, available, statuses = [])
      { "type" => "territoryAvailabilities", "id" => id,
        "attributes" => { "available" => available, "contentStatuses" => statuses },
        "relationships" => { "territory" => { "data" => { "type" => "territories", "id" => code } } } }
    end

    def get(path, params = {})
      @gets << [path, params]
      case path
      when "/apps/6756904240"
        { "data" => @app }
      when "/apps/6756904240/appAvailabilityV2"
        { "data" => { "id" => "availability" } }
      when PATH
        if params["cursor"] == "page+2"
          { "data" => @rows.drop(3) }
        else
          { "data" => @rows.take(3), "links" => { "next" => @next_url } }
        end
      else
        raise "想定外の GET（#{path}）"
      end
    end

    def patch(path, body)
      @patches << [path, body]
      row = @rows.find { |item| path == "/territoryAvailabilities/#{item['id']}" }
      row.fetch("attributes")["available"] = true unless ignore_changes
    end
  end

  def setup
    @api = API.new
    @output = StringIO.new
  end

  def manage(**options)
    AppStoreTerritories.run(@api, output: @output, **options)
  end

  def test_inspect_by_default_includes_second_page_and_china_without_writes
    manage
    assert_empty @api.patches
    params = { "limit" => "200", "include" => "territory" }
    assert_equal [[API::PATH, params], [API::PATH, params.merge("cursor" => "page+2")]], @api.gets.drop(2)
    assert_includes @output.string, "HKG available=false"
    assert_includes @output.string, "TWN available=true"
    assert_includes @output.string, "MAC available=false"
    assert_includes @output.string, 'CHN available=false contentStatuses=["ICP_NUMBER_MISSING"]'
  end

  def test_inspect_unavailable_lists_only_unavailable_territories_in_order
    @api.rows << @api.row("JPN", "jp", nil)
    manage(mode: "inspect", territories: "UNAVAILABLE")
    assert_empty @api.patches
    assert_equal <<~EXPECTED, @output.string
      SUMMARY total=5 available=1 unavailable=4
      CHN available=false contentStatuses=["ICP_NUMBER_MISSING"]
      HKG available=false contentStatuses=[]
      JPN available=false contentStatuses=[]
      MAC available=false contentStatuses=[]
    EXPECTED
  end

  def test_inspect_unavailable_reports_none_when_all_are_available
    @api.rows.each { |row| row.fetch("attributes")["available"] = true }
    manage(mode: "inspect", territories: "UNAVAILABLE")
    assert_empty @api.patches
    assert_equal <<~EXPECTED, @output.string
      SUMMARY total=4 available=4 unavailable=0
      UNAVAILABLE none
    EXPECTED
  end

  def test_inspect_all_lists_every_territory_in_order
    manage(mode: "inspect", territories: "ALL")
    assert_empty @api.patches
    assert_equal <<~EXPECTED, @output.string
      SUMMARY total=4 available=1 unavailable=3
      CHN available=false contentStatuses=["ICP_NUMBER_MISSING"]
      HKG available=false contentStatuses=[]
      MAC available=false contentStatuses=[]
      TWN available=true contentStatuses=[]
    EXPECTED
  end

  def test_listing_options_are_rejected_before_any_api_call_for_enable
    %w[UNAVAILABLE ALL HKG,ALL ALL,ALL HKG,UNAVAILABLE].each do |value|
      assert_raises(ArgumentError) { manage(mode: "enable", territories: value) }
    end
    assert_empty @api.gets
    assert_empty @api.patches
  end

  def test_enable_only_unavailable_targets_and_verify_both_pages
    manage(mode: "enable")
    expected = %w[hk mo].map do |id|
      ["/territoryAvailabilities/#{id}",
        { data: { type: "territoryAvailabilities", id: id, attributes: { available: true } } }]
    end
    assert_equal expected, @api.patches
    assert_equal [nil, "page+2", nil, "page+2"], @api.gets.drop(2).map { |_, params| params["cursor"] }
    assert_includes @output.string, "HKG available=true"
    assert_includes @output.string, "MAC available=true"

    manage(mode: "enable")
    assert_equal expected, @api.patches
  end

  def test_only_requested_territories_are_enabled_once
    manage(mode: "enable", territories: "MAC,MAC")
    assert_equal ["/territoryAvailabilities/mo"], @api.patches.map(&:first)
  end

  def test_china_is_rejected_before_any_api_call
    error = assert_raises(ArgumentError) { manage(mode: "enable", territories: "HKG,CHN,MAC") }
    assert_includes error.message, "CHN"
    assert_empty @api.gets
    assert_empty @api.patches
    manage(territories: "CHN")
    assert_empty @api.patches
  end

  def test_invalid_mode_or_codes_are_rejected
    assert_raises(ArgumentError) { manage(mode: "publish") }
    ["", "hkg", "HK", "TWNN", "CH1", "HKG,", "HKG,,MAC", "HKG\nCHN", " MAC"].each do |value|
      assert_raises(ArgumentError) { manage(mode: "enable", territories: value) }
    end
    assert_empty @api.gets
    assert_empty @api.patches
  end

  def test_wrong_app_or_bundle_stops_before_reading_availability
    @api.app["id"] = "123"
    assert_raises(RuntimeError) { manage(mode: "enable") }
    @api.app["id"] = "6756904240"
    @api.app["attributes"]["bundleId"] = "another.app"
    assert_raises(RuntimeError) { manage(mode: "enable") }
    assert_equal ["/apps/6756904240"] * 2, @api.gets.map(&:first)
    assert_empty @api.patches
  end

  def test_untrusted_or_unrelated_next_url_stops_before_writes
    url = @api.next_url
    [url.sub("apple.com", "apple.com.example.org"), url.sub("https:", "http:"),
      url.sub("/availability/", "/other/")].each do |invalid|
      @api.next_url = invalid
      assert_raises(RuntimeError) { manage(mode: "enable") }
    end
    assert_empty @api.patches
  end

  def test_missing_target_prevents_partial_update
    @api.rows.pop
    assert_raises(RuntimeError) { manage(mode: "enable") }
    assert_empty @api.patches
  end

  def test_shared_id_with_china_prevents_update
    @api.rows.last["id"] = "cn"
    assert_raises(RuntimeError) { manage(mode: "enable") }
    assert_empty @api.patches
  end

  def test_failed_readback_raises
    @api.ignore_changes = true
    error = assert_raises(RuntimeError) { manage(mode: "enable") }
    assert_includes error.message, "HKG,MAC"
  end
end
