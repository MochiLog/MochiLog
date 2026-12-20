# frozen_string_literal: true

require "digest"
require_relative "cancel-appstore-review"

module AppStoreVersion
  def self.state(item)
    item.dig("attributes", "appVersionState") || item.dig("attributes", "appStoreState")
  end

  # 準備時だけ、取り下げなどで編集可能になった既存のドラフトを再利用する。
  def self.resolve(api, app:, versions:, version:, prepare: false)
    ios = versions.select { |item| item.dig("attributes", "platform") == "IOS" }
    selected = ios.find { |item| item.dig("attributes", "versionString") == version }
    return selected if selected || !prepare

    editable = ios.select { |item| AppStoreReviewWithdrawal::EDITABLE_STATES.include?(state(item)) }
    raise "Multiple editable iOS versions; refusing to rename a draft" if editable.size > 1

    if editable.empty?
      return api.post("/appStoreVersions", data: {
        type: "appStoreVersions", attributes: {platform: "IOS", versionString: version, releaseType: "AFTER_APPROVAL"},
        relationships: {app: {data: {type: "apps", id: app}}}
      }).fetch("data")
    end

    draft = editable.first
    id = draft.fetch("id")
    previous_version = draft.dig("attributes", "versionString")
    previous_state = state(draft)
    updated = api.patch("/appStoreVersions/#{id}", data: {
      type: "appStoreVersions", id: id, attributes: {versionString: version}
    }).fetch("data")
    puts "Renamed iOS draft #{previous_version} (#{previous_state}) to #{version}"
    updated
  end

  # 版番号だけは異なってもよい。端末・言語・ファイル名・SHA256 の先頭16桁は完全一致させる。
  def self.matching_asset_reference?(reference_name, device:, locale:, filename:, checksum:)
    /\AMochiLog \S+ #{Regexp.escape(device)} #{Regexp.escape(locale)} #{Regexp.escape(filename)} #{Regexp.escape(checksum)}\z/.match?(reference_name)
  end

  def self.verify_asset!(image, device:, locale:, filename:)
    raise "#{locale} #{device}: expected #{filename}" unless image.dig("attributes", "fileName") == filename

    file = File.expand_path("../fastlane/store-assets/#{device}/#{locale}/#{filename}", __dir__)
    checksum = Digest::SHA256.file(file).hexdigest[0, 16]
    unless matching_asset_reference?(image.dig("attributes", "referenceName"),
      device: device, locale: locale, filename: filename, checksum: checksum)
      raise "#{locale} #{device}: #{filename} differs from the committed image (expected SHA256 prefix #{checksum})"
    end
  end
end
