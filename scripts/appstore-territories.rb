# frozen_string_literal: true
require_relative "app-store-connect-client"

module AppStoreTerritories
  APP_ID = "6756904240"
  BUNDLE_ID = "net.ryuya-dev.MochiLog"
  DEFAULT_TERRITORIES = "HKG,TWN,MAC"
  LIST_OPTIONS = %w[UNAVAILABLE ALL].freeze
  PAGE_PARAMS = { "limit" => "200", "include" => "territory" }.freeze

  module_function

  def run(api = nil, mode: "inspect", territories: DEFAULT_TERRITORIES, output: $stdout)
    raise ArgumentError, "不明なモードです" unless %w[inspect enable].include?(mode)
    codes = territories.split(",", -1).uniq
    # 認証情報の読み込みや API 呼び出しより先に、中国本土の有効化を拒否する。
    if mode == "enable" && codes.include?("CHN")
      raise ArgumentError, "ICP 備案のない中国本土（CHN）は有効化できません"
    end
    # ALL は地域コードの形式にも一致するため、一覧指定は inspect での単独指定に限る。
    listing = LIST_OPTIONS.include?(territories)
    if listing
      raise ArgumentError, "#{territories} は inspect でのみ指定できます" unless mode == "inspect"
    elsif codes.empty? || codes.any? { |code| LIST_OPTIONS.include?(code) || !code.match?(/\A[A-Z]{3}\z/) }
      raise ArgumentError, "地域コードは英大文字3文字をカンマ区切りで指定してください"
    end

    api ||= AppStoreConnect.new
    app = api.get("/apps/#{APP_ID}").fetch("data")
    unless app["id"] == APP_ID && app.dig("attributes", "bundleId") == BUNDLE_ID
      raise "MochiLog の App ID または Bundle ID が一致しません"
    end
    availability = api.get("/apps/#{APP_ID}/appAvailabilityV2").fetch("data")
    path = "/v2/appAvailabilities/#{resource_id(availability)}/territoryAvailabilities"
    rows = read_territories(api, path)
    return report_listing(rows, territories, output) if listing

    report(rows, codes, output)
    return if mode == "inspect"

    # 参考表示用の CHN は更新対象に含めない。
    codes.each do |code|
      row = rows.fetch(code)
      next if row.dig("attributes", "available") == true

      id = row.fetch("id")
      output.puts "#{code} を有効化します"
      api.patch("/territoryAvailabilities/#{id}",
        data: { type: "territoryAvailabilities", id: id, attributes: { available: true } })
    end

    output.puts "更新後の確認"
    rows = read_territories(api, path)
    report(rows, codes, output)
    pending = codes.reject { |code| rows.fetch(code).dig("attributes", "available") == true }
    raise "有効化を確認できませんでした（#{pending.join(',')}）" unless pending.empty?
    output.puts "有効化を確認しました（#{codes.join(',')}）"
  end

  def resource_id(resource)
    id = resource.fetch("id")
    raise "配信設定の ID が不正です" unless id.is_a?(String) && id.match?(/\A[A-Za-z0-9_+=-]+\z/)
    id
  end

  def read_territories(api, path)
    rows = {}
    ids = {}
    params = PAGE_PARAMS
    seen = {}
    loop do
      raise "地域一覧のページが循環しています" if seen[params]
      seen[params] = true
      page = api.get(path, params)
      page.fetch("data").each do |row|
        code = row.dig("relationships", "territory", "data", "id")
        id = resource_id(row)
        raise "地域情報が欠落または重複しています" if !code || rows.key?(code) || ids.key?(id)
        rows[code] = row
        ids[id] = code
      end
      next_url = page.dig("links", "next")
      break unless next_url

      # 同じアプリの地域一覧に限り、次ページのクエリを引き継ぐ。
      uri = URI(next_url)
      unless uri.scheme == "https" && uri.host == "api.appstoreconnect.apple.com" &&
          uri.port == 443 && !uri.userinfo && uri.path == path
        raise "地域一覧の次ページの URL が不正です"
      end
      params = URI.decode_www_form(uri.query.to_s).to_h.merge(PAGE_PARAMS)
    end
    rows
  end

  def report_listing(rows, option, output)
    unavailable = rows.reject { |_, row| row.dig("attributes", "available") == true }
    output.puts "SUMMARY total=#{rows.size} available=#{rows.size - unavailable.size} unavailable=#{unavailable.size}"
    if option == "UNAVAILABLE"
      return output.puts "UNAVAILABLE none" if unavailable.empty?
      rows = unavailable
    end
    rows.keys.sort.each do |code|
      attrs = rows.fetch(code).fetch("attributes")
      report_row(code, attrs, output, available: attrs["available"] == true)
    end
  end

  def report_row(code, attrs, output, available: attrs["available"])
    output.puts "#{code} available=#{available.inspect} contentStatuses=#{JSON.generate(attrs['contentStatuses'])}"
  end

  def report(rows, codes, output)
    (codes | ["CHN"]).each do |code|
      row = rows[code]
      if row
        report_row(code, row.fetch("attributes"), output)
      else
        output.puts "#{code} の配信設定が見つかりません"
      end
    end
    missing = codes - rows.keys
    raise "指定地域の配信設定がありません（#{missing.join(',')}）" unless missing.empty?
  end
end

if __FILE__ == $PROGRAM_NAME
  AppStoreTerritories.run(mode: ENV.fetch("TERRITORY_MODE", "inspect"),
    territories: ENV.fetch("TERRITORIES", AppStoreTerritories::DEFAULT_TERRITORIES))
end
