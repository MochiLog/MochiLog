# frozen_string_literal: true

require "uri"
require_relative "app-store-connect-client"

module TestFlightBetaReview
  CONFLICT = "ENTITY_UNPROCESSABLE.ANOTHER_BUILD_IN_REVIEW"
  READY = "READY_FOR_BETA_SUBMISSION"
  REVIEW_STATES = %w[WAITING_FOR_BETA_REVIEW IN_BETA_REVIEW].freeze
  BLOCKED_STATES = %w[BETA_REJECTED MISSING_EXPORT_COMPLIANCE PROCESSING_EXCEPTION].freeze
  MAX_RETRIES = 5
  POLL_SECONDS = 15

  extend self

  def submit_if_needed(api, app_id, build, marketing_version, sleeper: ->(seconds) { sleep(seconds) }, output: $stdout)
    build_id = build.fetch("id")
    state = target_state(api, build_id)
    if state == READY
      begin
        submit(api, build_id)
      rescue AppStoreConnect::Error => error
        raise unless review_conflict?(error)
        raise unless expire_older_reviews(api, app_id, build, marketing_version, output)
        retry_submission(api, build_id, sleeper)
      end
      output.puts "Submitted the build for external TestFlight beta review."
      state = target_state(api, build_id)
    end
    output.puts "External testing state: #{state}."
  end

  private

  def target_state(api, build_id)
    state = external_state(api, build_id)
    raise "External testing is blocked: #{state}" if BLOCKED_STATES.include?(state)
    state
  end

  def external_state(api, build_id)
    api.get("/builds/#{build_id}/buildBetaDetail").fetch("data").dig("attributes", "externalBuildState")
  end

  def submit(api, build_id)
    api.post("/betaAppReviewSubmissions",
      data: { type: "betaAppReviewSubmissions",
        relationships: { build: { data: { type: "builds", id: build_id } } } })
  end

  def review_conflict?(error)
    error.status == 422 && error.codes.uniq == [CONFLICT]
  end

  def retry_submission(api, build_id, sleeper)
    # 期限切れの反映を待つ間は、提出対象だけを確認する。
    MAX_RETRIES.times do |attempt|
      sleeper.call(POLL_SECONDS)
      next unless target_state(api, build_id) == READY

      begin
        return submit(api, build_id)
      rescue AppStoreConnect::Error => error
        raise unless review_conflict?(error) && attempt + 1 < MAX_RETRIES
      end
    end
    raise "Build #{build_id} did not become ready for beta submission"
  end

  def expire_older_reviews(api, app_id, target, marketing_version, output)
    expired = false
    older_builds(api, app_id, target, marketing_version).each do |build|
      id = build.fetch("id")
      state = external_state(api, id)
      next unless REVIEW_STATES.include?(state)

      api.patch("/builds/#{id}", data: { type: "builds", id: id, attributes: { expired: true } })
      output.puts "Expired #{marketing_version} (#{build.dig('attributes', 'version')}) in #{state}."
      expired = true
    end
    expired
  end

  def older_build?(build, target_id, target_number, train_id)
    return false if build["id"].to_s.empty? || build["id"] == target_id
    return false unless build.dig("relationships", "preReleaseVersion", "data", "id") == train_id
    return false if build.dig("attributes", "expired") == true

    number = build.dig("attributes", "version").to_s
    number.match?(/\A[0-9]+\z/) && number.to_i < target_number
  end

  def older_builds(api, app_id, target, marketing_version)
    target_id = target.fetch("id")
    train_id = target.dig("relationships", "preReleaseVersion", "data", "id")
    number = target.dig("attributes", "version").to_s
    return [] if train_id.to_s.empty? || !number.match?(/\A[0-9]+\z/)
    target_number = number.to_i

    # 期限切れで一覧が変化するため、全ページを取得してから更新する。
    params = { "filter[app]" => app_id, "filter[preReleaseVersion]" => train_id,
      "filter[expired]" => "false", "include" => "preReleaseVersion", "limit" => "200" }
    candidates = []
    loop do
      page = api.get("/builds", params)
      # API の絞り込みに加え、対象と同じトレインの ID とバージョンを照合する。
      train = page.fetch("included", []).find { |item|
        item["type"] == "preReleaseVersions" && item["id"] == train_id
      }
      if train && train.dig("attributes", "version") == marketing_version
        candidates.concat(page.fetch("data").select { |build| older_build?(build, target_id, target_number, train_id) })
      end
      next_url = page.dig("links", "next")
      break unless next_url
      cursor = URI.decode_www_form(URI(next_url).query.to_s).to_h.fetch("cursor")
      params = params.merge("cursor" => cursor)
    end
    candidates.uniq { |build| build.fetch("id") }
  end
end
