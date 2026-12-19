# frozen_string_literal: true
# Authentication stays in CI secrets. Inspection never changes a store version.
require_relative "app-store-connect-client"
require_relative "release-locales"
require "fileutils"
require "digest"
require_relative "cancel-appstore-review"
require_relative "submit-appstore-review"

api = AppStoreConnect.new
app = "6756904240"
mode = ENV.fetch("RELEASE_MODE", "inspect")
version = ENV.fetch("MARKETING_VERSION", "4.1.1")
build = ENV.fetch("BUILD_NUMBER", "1074")
raise "Unknown mode" unless %w[inspect withdraw prepare verify submit].include?(mode)
output = File.expand_path("../build/appstore-release", __dir__)
FileUtils.mkdir_p(output)
versions = api.get("/apps/#{app}/appStoreVersions", "limit" => "50")
File.write(File.join(output, "versions.json"), JSON.pretty_generate(versions))
versions.fetch("data").each do |item|
  a = item.fetch("attributes")
  puts "Store #{a['versionString']}: #{a['appVersionState'] || a['appStoreState']} (#{item['id']})"
end
selected = versions.fetch("data").find { |v| v.dig("attributes", "versionString") == version && v.dig("attributes", "platform") == "IOS" }
builds = api.get("/builds", "filter[app]" => app, "limit" => "10", "sort" => "-uploadedDate", "include" => "preReleaseVersion")
File.write(File.join(output, "builds.json"), JSON.pretty_generate(builds))
puts "Latest uploaded builds: #{builds.fetch('data').map { |b| [b.dig('attributes', 'version'), b.dig('attributes', 'processingState')] }.inspect}"
reviews = api.get("/reviewSubmissions", "filter[app]" => app, "limit" => "50")
File.write(File.join(output, "review-submissions.json"), JSON.pretty_generate(reviews))
if selected
  id = selected.fetch("id")
  %w[appStoreVersionLocalizations appStoreReviewDetail build].each do |relationship|
    data = api.get("/appStoreVersions/#{id}/#{relationship}", relationship == "appStoreVersionLocalizations" ? {"limit" => "200"} : {})
    File.write(File.join(output, "#{relationship}.json"), JSON.pretty_generate(data))
  end
  locales = api.get("/appStoreVersions/#{id}/appStoreVersionLocalizations", "limit" => "200").fetch("data")
  locales.each do |locale|
    # 画像未登録の追加言語は、明示的な調査時以外は配置一覧の取得も省く。
    language = locale.dig("attributes", "locale")
    next if mode != "inspect" && ReleaseLocales::OPTIONAL.include?(language) &&
      %w[duo iphone ipad watch creative].none? { |device| ReleaseLocales.assets?(device, language) }
    placements = api.get("/appStoreVersionLocalizations/#{locale.fetch('id')}/placements", "limit" => "200", "sort" => "placementGroupPosition", "include" => "image")
    File.write(File.join(output, "placements-#{locale.dig('attributes', 'locale')}.json"), JSON.pretty_generate(placements))
  end
end
# Preparation never submits a review request. The separate submit mode requires
# explicit authorization and verifies the selected build, metadata and artwork.
if mode == "withdraw"
  AppStoreReviewWithdrawal.cancel(api, app: app, version: selected, output: output)
end

if mode == "prepare"
  unless selected
    selected = api.post("/appStoreVersions", data: {
      type: "appStoreVersions", attributes: {platform: "IOS", versionString: version, releaseType: "AFTER_APPROVAL"},
      relationships: {app: {data: {type: "apps", id: app}}}
    }).fetch("data")
  end
  id = selected.fetch("id")
  state = selected.dig("attributes", "appVersionState") || selected.dig("attributes", "appStoreState")
  raise "Version is not editable: #{state}" unless %w[PREPARE_FOR_SUBMISSION DEVELOPER_REJECTED REJECTED METADATA_REJECTED].include?(state)
  localizations = api.get("/appStoreVersions/#{id}/appStoreVersionLocalizations", "limit" => "200").fetch("data")
  by_locale = localizations.to_h { |item| [item.dig("attributes", "locale"), item] }
  ReleaseLocales.store(by_locale.keys).each do |locale|
    item = by_locale.fetch(locale)
    notes = File.read(File.expand_path("../fastlane/metadata/#{locale}/release_notes.txt", __dir__), encoding: "UTF-8").strip
    raise "Invalid note size" unless notes.length.between?(10, 4000)
    localization_id = item.fetch("id")
    api.patch("/appStoreVersionLocalizations/#{localization_id}", data: {type: "appStoreVersionLocalizations", id: localization_id, attributes: {whatsNew: notes, description: File.read(File.expand_path("../fastlane/metadata/#{locale}/description.txt", __dir__), encoding: "UTF-8").strip}})
    puts "Saved #{locale} release notes and description"
  end
  detail = api.get("/appStoreVersions/#{id}/appStoreReviewDetail").fetch("data")
  raise "No review contact details" unless detail
  detail_id = detail.fetch("id")
  api.patch("/appStoreReviewDetails/#{detail_id}", data: {type: "appStoreReviewDetails", id: detail_id,
    attributes: {notes: File.read(File.expand_path("../fastlane/review_notes.txt", __dir__), encoding: "UTF-8").strip}})
  uploaded = builds.fetch("data").find { |x| x.dig("attributes", "version") == build && x.dig("attributes", "processingState") == "VALID" }
  if uploaded
    prerelease_id = uploaded.dig("relationships", "preReleaseVersion", "data", "id")
    prerelease = builds.fetch("included", []).find { |x| x["type"] == "preReleaseVersions" && x["id"] == prerelease_id }
    raise "Build marketing version differs" unless prerelease&.dig("attributes", "version") == version
    api.patch("/appStoreVersions/#{id}/relationships/build", data: {type: "builds", id: uploaded.fetch("id")})
    puts "Selected #{version} (#{build})"
  else
    puts "Build #{build} is not VALID yet; metadata prepared without selecting a build"
  end
  File.write(File.join(output, "prepared-version.json"), JSON.pretty_generate(api.get("/appStoreVersions/#{id}", "include" => "build,appStoreVersionLocalizations,appStoreReviewDetail")))
  puts "Prepared #{version}; NO review submission was created or submitted"
end

if %w[verify submit].include?(mode)
  raise "No #{version} draft exists" unless selected
  state = selected.dig("attributes", "appVersionState") || selected.dig("attributes", "appStoreState")
  raise "Version is not editable: #{state}" unless AppStoreReviewWithdrawal::EDITABLE_STATES.include?(state)
  selected_build = api.get("/appStoreVersions/#{selected.fetch('id')}/build").fetch("data")
  unless selected_build&.dig("attributes", "version") == build && selected_build.dig("attributes", "processingState") == "VALID"
    raise "Expected valid build #{build} is not selected"
  end

  groups = {
    "duo" => "IPHONE_DUO_PROFILE",
    "iphone" => "IPHONE_DYNAMIC_ISLAND_LARGE_PROFILE",
    "ipad" => "IPAD_13_PROFILE",
    "watch" => "WATCH_SERIES_10_PROFILE"
  }
  locales = api.get("/appStoreVersions/#{selected.fetch('id')}/appStoreVersionLocalizations", "limit" => "200").fetch("data")
  report = {version: version, build: build, state: state, locales: {}}
  by_locale = locales.to_h { |item| [item.dig("attributes", "locale"), item] }
  ReleaseLocales.store(by_locale.keys).each do |locale|
    localization = by_locale.fetch(locale)
    {"whatsNew" => "release_notes.txt", "description" => "description.txt"}.each do |attribute, filename|
      expected = File.read(File.expand_path("../fastlane/metadata/#{locale}/#{filename}", __dir__), encoding: "UTF-8").strip
      raise "#{locale} #{attribute} differs from the committed metadata" unless localization.dig("attributes", attribute).to_s.strip == expected
    end
    report[:locales][locale] = {}
    device_groups = groups.select { |device, _| ReleaseLocales.assets?(device, locale) }
    verify_creative = ReleaseLocales.assets?("creative", locale)
    next if device_groups.empty? && !verify_creative

    placements = api.get("/appStoreVersionLocalizations/#{localization.fetch('id')}/placements",
      "limit" => "200", "sort" => "placementGroupPosition", "include" => "image,appStoreVersionLocalization")
    raise "Unexpected screenshot pagination" if placements.dig("links", "next")
    images = placements.fetch("included", []).select { |item| item["type"] == "appAssetLibraryImages" }.to_h { |item| [item.fetch("id"), item] }
    device_groups.each do |device, group|
      rows = placements.fetch("data").select do |item|
        item.dig("attributes", "placementType") == "APP_SCREENSHOT" && item.dig("attributes", "placementGroup") == group
      end
      screens = device == "watch" ? %w[01_devices 02_logs 03_health 04_metrics] : %w[01_home 02_details 03_analytics 04_settings]
      expected_order = if device == "duo"
        %w[inner outer].flat_map { |pose| screens.map { |screen| "duo_#{pose}_#{screen}.png" } }
      else
        screens.map { |screen| "#{device}_#{screen}.png" }
      end
      raise "#{locale} #{device}: expected #{expected_order.size} actual placements, got #{rows.size}" unless rows.size == expected_order.size
      filenames = rows.zip(expected_order).map do |placement, expected_filename|
        raise "#{locale} #{device}: placement is not active" unless %w[ACTIVE PARENT_PREPARE_FOR_SUBMISSION].include?(placement.dig("attributes", "state"))
        raise "#{locale} #{device}: wrong target localization" unless placement.dig("relationships", "appStoreVersionLocalization", "data", "id") == localization.fetch("id")
        image = images.fetch(placement.dig("relationships", "image", "data", "id"))
        name = image.dig("attributes", "fileName")
        raise "#{locale} #{device}: wrong image order" unless name == expected_filename
        prefix = "MochiLog #{version} #{device} #{locale} "
        raise "#{locale} #{device}: screenshots were inherited from another release" unless image.dig("attributes", "referenceName").to_s.start_with?(prefix)
        name
      end
      report[:locales][locale][device] = filenames
      puts "Verified #{version} #{locale}: #{device}, #{rows.size} ordered screenshots"
    end
    next unless verify_creative
    {"header.png" => "PRODUCT_PAGE_HEADER_ASSET", "search.png" => "APP_STORE_SEARCH_RESULTS_ASSET"}.each do |filename, placement_type|
      rows = placements.fetch("data").select do |item|
        item.dig("attributes", "placementType") == placement_type && item.dig("attributes", "placementGroup") == "DEFAULT_PROFILE"
      end
      raise "#{locale}: expected one #{placement_type}, got #{rows.size}" unless rows.size == 1
      placement = rows.first
      raise "#{locale}: creative is not active" unless %w[ACTIVE PARENT_PREPARE_FOR_SUBMISSION].include?(placement.dig("attributes", "state"))
      raise "#{locale}: wrong creative localization" unless placement.dig("relationships", "appStoreVersionLocalization", "data", "id") == localization.fetch("id")
      image = images.fetch(placement.dig("relationships", "image", "data", "id"))
      file = File.expand_path("../fastlane/store-assets/creative/#{locale}/#{filename}", __dir__)
      checksum = Digest::SHA256.file(file).hexdigest[0,16]
      expected_reference = "MochiLog #{version} creative #{locale} #{filename} #{checksum}"
      raise "#{locale}: creative differs from the committed image" unless image.dig("attributes", "referenceName") == expected_reference && image.dig("attributes", "fileName") == filename
      report[:locales][locale][placement_type] = filename
      puts "Verified #{version} #{locale}: #{placement_type} matches committed artwork"
    end
  end
  File.write(File.join(output, "verified-release.json"), JSON.pretty_generate(report))
  puts "Verified build, localized metadata and applicable store assets. NO review submitted."
end

if mode == "submit"
  AppStoreReviewSubmission.submit(api, app: app, version: selected, build: build, output: output,
    allow_internal_testflight: ENV["ALLOW_INTERNAL_TESTFLIGHT_REVIEW"] == "1")
end
