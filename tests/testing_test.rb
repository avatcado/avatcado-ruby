# frozen_string_literal: true

require_relative "test_helper"
require "avatcado/testing"

class TestingTest < Minitest::Test
  def test_block_checks_all_expectations
    decisions = Avatcado::Testing.mock do |mock|
      mock.vat("DE111111111", :valid).vat("DE000000000", :invalid).eori("GB111111111111", :valid)
      [mock.client.vat.validate(vat_number: "DE111111111").data.valid?,
       mock.client.vat.validate(vat_number: "DE000000000").data.valid?,
       mock.client.eori.validate(eori_number: "GB111111111111").data.valid?, mock.calls]
    end
    assert_equal [true, false, true, 3], decisions
  end

  def test_failures_are_distinct
    Avatcado::Testing.mock do |mock|
      mock.vat("DE123", :malformed).vat("DE999999999", :unavailable).vat("DE555555555", :stale)
      assert_raises(Avatcado::InvalidRequestError) { mock.client.vat.validate(vat_number: "DE123") }
      assert_raises(Avatcado::UnavailableError) { mock.client.vat.validate(vat_number: "DE999999999") }
      assert mock.client.vat.validate(vat_number: "DE555555555").meta.stale?
      assert_equal 3, mock.calls
    end
  end

  def test_missing_or_unexpected_requests_fail_without_leaking_inputs
    error = assert_raises(Avatcado::Testing::ExpectationError) do
      Avatcado::Testing.mock { |mock| mock.vat("DE111111111", :valid) }
    end
    refute_includes error.message, "DE111111111"
    assert_raises(Avatcado::Testing::ExpectationError) do
      Avatcado::Testing.mock do |mock|
        mock.vat("DE111111111", :valid)
        assert_raises(Avatcado::NetworkError) { mock.client.vat.validate(vat_number: "DE111111111", cache: false) }
      end
    end
  end

  def test_exact_json_and_failure_queue
    Avatcado::Testing.mock do |mock|
      mock.respond(method: "POST", path: "/v1/validate/async", request_body: { vat_number: "DE111111111", cache: false },
                   status: 429, headers: { "Retry-After" => "7" },
                   body: { error: { code: "rate_limit_exceeded", message: "Quota" }, meta: { request_id: "offline" } })
      mock.fail(method: "GET", path: "/v1/rates")
      error = assert_raises(Avatcado::RateLimitError) do
        mock.client.vat.submit(vat_number: "DE111111111", cache: false)
      end
      assert_equal 7, error.rate_limit.retry_after
      assert_raises(Avatcado::NetworkError) { mock.client.rates.list }
    end
  end

  def test_signing_helper
    body = JSON.generate(event: "test", data: { message: "Connected" }, created_at: "2026-01-15T12:00:00Z")
    headers = Avatcado::Testing.sign_webhook(body:, secret: "synthetic")
    event = Avatcado::Webhook.verify(body:, secret: "synthetic", headers:)
    assert_instance_of Avatcado::TestEvent, event
    assert_nil event.event_key
  end
end
