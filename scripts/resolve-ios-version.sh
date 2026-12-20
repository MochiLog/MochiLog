#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Watch や拡張ターゲットの設定順に依存せず、本体の Release 設定を読む。
plutil -convert json -o - MochiLog.xcodeproj/project.pbxproj | ruby -rjson -e '
  objects = JSON.parse(STDIN.read).fetch("objects")
  app = objects.values.find { |o| o["isa"] == "PBXNativeTarget" && o["name"] == "MochiLog" }
  configs = objects.fetch(app.fetch("buildConfigurationList")).fetch("buildConfigurations")
  settings = configs.map { |id| objects.fetch(id) }.find { |c| c["name"] == "Release" }.fetch("buildSettings")
  version = settings.fetch("MARKETING_VERSION")
  build = ENV["BUILD_NUMBER"].to_s
  build = settings.fetch("CURRENT_PROJECT_VERSION").to_s if build.empty?
  abort "Invalid version" unless version.match?(/\A\d+\.\d+\.\d+\z/)
  abort "Invalid build number" unless build.match?(/\A\d+(\.\d+){0,2}\z/)
  puts "MARKETING_VERSION=#{version}"
  puts "RESOLVED_BUILD_NUMBER=#{build}"
'
