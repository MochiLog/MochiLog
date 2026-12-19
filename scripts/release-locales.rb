# frozen_string_literal: true

require "open3"

module ReleaseLocales
  REQUIRED = %w[ja en-US].freeze
  OPTIONAL = %w[zh-Hans zh-Hant ko es-MX fr-FR de-DE pt-BR vi th tr].freeze

  # App Store では既存の翻訳だけを扱い、必須言語の欠落は書き込み前に検出する。
  def self.store(available)
    missing = REQUIRED - available
    raise "Missing existing localization: #{missing.join(', ')}" unless missing.empty?
    REQUIRED + (OPTIONAL & available)
  end

  # 日英の画像検証は常に実行する。任意言語は端末別にコミット済みの PNG がある場合だけ対象とする。
  def self.assets?(device, locale)
    return true if REQUIRED.include?(locale)
    committed_folders.include?("fastlane/store-assets/#{device}/#{locale}")
  end

  def self.committed_folders
    @committed_folders ||= begin
      root = File.expand_path("..", __dir__)
      paths, status = Open3.capture2("git", "-C", root, "ls-tree", "-r", "--name-only", "HEAD", "--", "fastlane/store-assets")
      raise "Cannot list committed store assets" unless status.success?
      paths.lines(chomp: true).grep(/\.png\z/).map { |path| File.dirname(path) }.uniq
    end
  end

  # TestFlight は対象バージョンのノートがあればビルドごとに翻訳を新規作成できる。
  def self.testflight_notes(marketing_version, directory: File.expand_path("../fastlane/testflight", __dir__))
    notes = {}
    (REQUIRED + OPTIONAL).each do |locale|
      path = File.join(directory, "#{locale}.txt")
      next if OPTIONAL.include?(locale) && !File.file?(path)
      text = File.read(path, encoding: "UTF-8")
      unless text.lines.first&.strip == marketing_version
        next if OPTIONAL.include?(locale)
        raise "#{locale} note targets a different marketing version"
      end
      text = text.strip
      raise "#{locale} note exceeds 4,000 characters" if text.length > 4_000
      notes[locale] = text
    end
    notes
  end
end
