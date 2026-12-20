require "open3"
require "time"
require_relative "app-store-connect-client"

module WidgetRegistration
  IDENTIFIER = "net.ryuya-dev.MochiLog.widget"
  GROUP = "group.net.ryuya-dev.MochiLog"
  PROFILE_NAME = "match AppStore #{IDENTIFIER}"

  def self.ensure_bundle(api)
    matches = api.get("/bundleIds", "filter[identifier]" => IDENTIFIER).fetch("data")
    bundle = matches.find { |item| item.dig("attributes", "identifier") == IDENTIFIER }
    unless bundle
      bundle = api.post("/bundleIds", data: {
        type: "bundleIds",
        attributes: { identifier: IDENTIFIER, name: "MochiLog Widget", platform: "IOS" }
      }).fetch("data")
    end
    abort "登録結果の Bundle ID が一致しません。" unless bundle.dig("attributes", "identifier") == IDENTIFIER
    id = bundle.fetch("id")
    capabilities = api.get("/bundleIds/#{id}/bundleIdCapabilities", "limit" => 200).fetch("data")
    unless capabilities.any? { |item| item.dig("attributes", "capabilityType") == "APP_GROUPS" }
      api.post("/bundleIdCapabilities", data: {
        type: "bundleIdCapabilities",
        attributes: { capabilityType: "APP_GROUPS" },
        relationships: { bundleId: { data: { type: "bundleIds", id: id } } }
      })
    end
    puts "#{IDENTIFIER} の登録と App Groups の有効化を確認しました。"
  rescue AppStoreConnect::Error => error
    if [401, 403].include?(error.status)
      abort <<~MESSAGE
        App Store Connect API で認証または権限のエラーが発生しました（HTTP #{error.status}）。
        API キーの設定と「Certificates, Identifiers & Profiles」のアクセス権を確認してください。
        Authentication failed or access denied. Check the API key, issuer ID and permissions for Certificates, Identifiers & Profiles.
      MESSAGE
    end
    raise
  end

  def self.decode_profile(path)
    xml, _, status = Open3.capture3("security", "cms", "-D", "-i", path)
    return unless status.success?
    # 証明書のバイナリと日付はそのままでは JSON に変換できない。
    xml.gsub!(%r{<data>.*?</data>}m, "<string></string>")
    xml.gsub!(%r{<date>(.*?)</date>}, '<string>\1</string>')
    json, _, status = Open3.capture3("plutil", "-convert", "json", "-o", "-", "-", stdin_data: xml)
    JSON.parse(json) if status.success?
  rescue JSON::ParserError
    nil
  end

  def self.widget_profile?(profile)
    entitlements = profile.fetch("Entitlements", {})
    identifier = entitlements["application-identifier"]
    return false if identifier && !identifier.end_with?(".#{IDENTIFIER}")
    return false if profile["ProvisionedDevices"] || profile["ProvisionsAllDevices"] || entitlements["get-task-allow"]
    return false if profile["ExpirationDate"] && Time.iso8601(profile["ExpirationDate"]) <= Time.now

    profile["Name"] == PROFILE_NAME || (identifier && entitlements["beta-reports-active"] == true)
  end

  def self.verify_profile
    roots = ["MobileDevice", "Developer/Xcode/UserData"]
    profiles = roots.flat_map do |root|
      Dir.glob(File.expand_path("~/Library/#{root}/Provisioning Profiles/*.mobileprovision"))
    end.filter_map do |path|
      profile = decode_profile(path)
      profile if profile && widget_profile?(profile)
    end
    # 再生成前のプロファイルが残っていても、署名に使う名前の最新版を優先する。
    profile = profiles.max_by { |item| [item["Name"] == PROFILE_NAME ? 1 : 0, item["CreationDate"].to_s] }
    abort "有効な Widget 用 App Store プロファイルが見つかりません。Match の実行結果を確認してください。" unless profile

    if Array(profile.dig("Entitlements", "com.apple.security.application-groups")).include?(GROUP)
      puts "確認成功：#{profile.fetch('Name', IDENTIFIER)} で #{GROUP} が利用できます。"
      return
    end
    abort <<~MESSAGE
      Widget のプロファイルに #{GROUP} がありません。
      App Store Connect API では App Groups を有効化できますが、グループの紐付けのみ Apple Developer Portal で必要です。
      Identifiers → #{IDENTIFIER} → App Groups → Configure → #{GROUP} にチェックして保存
      その後、Register Widget Provisioning Profile ワークフローを force_regenerate=true で再実行してください。
    MESSAGE
  end
end

if $PROGRAM_NAME == __FILE__
  case ARGV
  when ["ensure"] then WidgetRegistration.ensure_bundle(AppStoreConnect.new)
  when ["verify-profile"] then WidgetRegistration.verify_profile
  else abort "使い方：ruby #{$PROGRAM_NAME} ensure | verify-profile"
  end
end
