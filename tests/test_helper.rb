# frozen_string_literal: true

require "minitest/autorun"
require "avatcado"

module Fixtures
  KEY = "avat_test_sdk_fixture"
  UUID = "00000000-0000-4000-8000-000000000001"
  POSITIVE = {
    data: { valid: true, vat_number: "DE111111111", country_code: "DE", company: nil, requested_at: "2026-01-15T12:00:00Z" },
    meta: { request_id: "synthetic-private-id", source: "test", source_status: "live", mode: "test", cached: false, stale: false }
  }.freeze
  BURST = { error: { code: "burst_limit_exceeded", message: "refused" }, meta: { request_id: "synthetic-private-id" } }.freeze

  def client(**options, &adapter)
    Avatcado::Client.new(api_key: KEY, transport: adapter, **options)
  end

  def response(status = 200, body = POSITIVE, headers = {})
    Avatcado::HTTP::Response.new(status:, headers:, body: body.is_a?(String) ? body : JSON.generate(body))
  end
end
