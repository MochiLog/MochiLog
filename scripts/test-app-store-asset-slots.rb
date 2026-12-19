require "minitest/autorun"
require_relative "app-store-asset-slots"
require_relative "release-locales"

class AppStoreAssetSlotsTest < Minitest::Test
  def placement(id, locale: "draft-ja", group: "duo", type: "APP_SCREENSHOT")
    {"id" => id, "attributes" => {"placementType" => type, "placementGroup" => group},
      "relationships" => {"image" => {"data" => {"id" => "image-#{id}"}},
        "appStoreVersionLocalization" => {"data" => {"id" => locale}}}}
  end

  def select(rows, desired: [])
    AppStoreAssetSlots.replacements(rows, desired_ids: desired, localization: "draft-ja", group: "duo")
  end

  def test_eight_inherited_images_do_not_need_a_slot_yet
    assert_empty select(8.times.map { |i| placement(i.to_s) })
  end

  def test_ten_images_keep_new_images_and_free_one_inherited_slot
    rows = 10.times.map { |i| placement(i.to_s) }
    assert_equal [rows[2]], select(rows, desired: ["image-0", "image-1"])
  end

  def test_other_device_groups_and_creatives_are_ignored
    rows = 8.times.map { |i| placement(i.to_s) }
    rows += [placement("ipad", group: "ipad"), placement("header", type: "PRODUCT_PAGE_HEADER_ASSET")]
    assert_empty select(rows)
  end

  def test_never_detaches_another_version_or_localization
    rows = 10.times.map { |i| placement(i.to_s, locale: "public-ja") }
    assert_raises(RuntimeError) { select(rows) }
  end

  def test_never_removes_a_desired_image_to_fit
    rows = 10.times.map { |i| placement(i.to_s) }
    assert_raises(RuntimeError) { select(rows, desired: rows.map { |r| "image-#{r['id']}" }) }
  end

  def test_unresolved_localization_must_be_fetched_before_detaching
    rows = 10.times.map { |i| placement(i.to_s) }
    rows.each { |row| row["relationships"].delete("appStoreVersionLocalization") }
    assert_raises(RuntimeError) { select(rows) }
  end
end

class AppStoreLocalesTest < Minitest::Test
  def test_only_existing_store_localizations_are_selected
    all = %w[ja en-US zh-Hans zh-Hant ko es-MX fr-FR de-DE pt-BR vi th tr]
    assert_equal all, ReleaseLocales.store(all.reverse)
    assert_equal %w[ja en-US es-MX tr], ReleaseLocales.store(%w[tr en-US ja es-MX es])
    assert_equal %w[ja en-US], ReleaseLocales.store(%w[en-US ja fr])
    assert_equal %w[ja en-US zh-Hans], ReleaseLocales.store(%w[ja en-US zh-Hans])
    assert_equal %w[ja en-US zh-Hant], ReleaseLocales.store(%w[ja en-US zh-Hant])
    assert_raises(RuntimeError) { ReleaseLocales.store(%w[ja zh-Hans zh-Hant]) }
    assert_raises(RuntimeError) { ReleaseLocales.store(%w[en-US zh-Hans zh-Hant]) }
  end

  def test_screenshots_and_creatives_are_selected_independently
    locales = ReleaseLocales.dup
    def locales.committed_folders
      %w[fastlane/store-assets/iphone/zh-Hans fastlane/store-assets/creative/zh-Hant
         fastlane/store-assets/watch/pt-BR]
    end
    assert locales.assets?("watch", "ja")
    assert locales.assets?("creative", "en-US")
    assert locales.assets?("iphone", "zh-Hans")
    refute locales.assets?("ipad", "zh-Hans")
    refute locales.assets?("creative", "zh-Hans")
    refute locales.assets?("iphone", "zh-Hant")
    assert locales.assets?("creative", "zh-Hant")
    assert locales.assets?("watch", "pt-BR")
    refute locales.assets?("iphone", "pt-BR")
    refute locales.assets?("watch", "vi")
  end
end
