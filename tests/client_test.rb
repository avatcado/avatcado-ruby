# frozen_string_literal: true

require_relative "test_helper"

class ClientTest < Minitest::Test
  include Fixtures

  def test_keyword_flags_and_opaque_correlation
    observed = nil
    service = client do |request|
      observed = request
      response(200, POSITIVE, {
        "X-RateLimit-Limit" => "500", "X-RateLimit-Remaining" => "499",
        "X-RateLimit-Reset" => "2026-02-01T00:00:00Z", "X-Burst-Limit" => "10", "X-Burst-Remaining" => "9"
      })
    end
    answer = service.vat.validate(vat_number: "A &+/", requester_vat_number: "NL111111111B01",
                                  cache: false, fallback: true, request_id: "synthetic-private-id")
    assert_equal "https://api.avatcado.com/v1/validate?vat_number=A+%26%2B%2F&requester_vat_number=NL111111111B01&cache=false&fallback=true", observed.url
    assert_equal "GET", observed.method
    assert_nil observed.body
    assert_equal "Bearer #{KEY}", observed.headers.fetch("Authorization")
    assert_equal "synthetic-private-id", observed.headers.fetch("X-Request-ID")
    assert observed.headers.frozen?
    assert answer.data.valid?
    assert_nil answer.data.company
    assert_nil answer.data.consultation_number
    assert_equal Time.utc(2026, 1, 15, 12), answer.data.requested_at
    assert_equal 500, answer.rate_limit.limit
    assert_equal 499, answer.rate_limit.remaining
    assert_equal Time.utc(2026, 2), answer.rate_limit.reset
    assert_equal 10, answer.rate_limit.burst_limit
    assert_equal 9, answer.rate_limit.burst_remaining
    assert_raises(FrozenError) { answer.data.vat_number.replace("other") }
    [service, service.vat, observed, answer, answer.data, answer.meta].each do |value|
      refute_match(/synthetic-private-id|DE111|NL111|avat_test/, [value.inspect, value.to_s, value.to_json].join)
    end
  end

  def test_bad_configuration_never_dispatches
    [{ timeout: 0 }, { total_timeout: -1 }, { timeout: Float::NAN }, { max_retry_delay: 0 },
     { retries: 11 }, { retries: 1.5 }, { base_url: "https://other.invalid" },
     { base_url: "http://127.0.0.1:8080@other" }, { base_url: "http://127.0.0.1:65536" },
     { on_attempt: 1 }].each do |options|
      assert_raises(Avatcado::ConfigurationError) { client(**options) { flunk } }
    end
    ["", " ", "test\r\nAuthorization: bad", nil].each do |key|
      assert_raises(Avatcado::ConfigurationError) { Avatcado::Client.new(api_key: key) }
    end
  end

  def test_argument_validation
    sdk = client { flunk }
    assert_raises(ArgumentError) { sdk.vat.validate(vat_number: "") }
    assert_raises(ArgumentError) { sdk.vat.validate(vat_number: "DE", cache: "false") }
    assert_raises(ArgumentError) { sdk.vat.validate_batch(vat_numbers: ["DE"] * 51) }
    assert_raises(ArgumentError) { sdk.vat.submit_batch(vat_numbers: []) }
    assert_raises(ArgumentError) { sdk.vat.submit_batch(vat_numbers: ["DE"] * 1001) }
    assert_raises(ArgumentError) { sdk.eori.validate(eori_number: " ") }
    assert_raises(ArgumentError) { sdk.rates.get(country_code: "../") }
    assert_raises(ArgumentError) { sdk.rates.list(request_id: "bad\r\n") }
    assert_raises(ArgumentError) { sdk.webhooks.list_deliveries(status: "bad") }
    assert_raises(ArgumentError) { sdk.webhooks.list_deliveries(limit: 0) }
    assert_raises(ArgumentError) { sdk.webhooks.list_deliveries(cursor: "../") }
    assert_raises(ArgumentError) { sdk.webhooks.set_config(url: "http://example.test") }
    assert_raises(ArgumentError) { sdk.webhooks.replay_delivery(id: "bad") }
  end

  def test_malformed_success_cannot_masquerade_as_unregistered
    raw = JSON.generate(POSITIVE)
    ["{}", "null", "<html>", raw + "{}", raw.sub('"valid":true', '"valid":null'),
     raw.sub('"valid":true,', ""), raw.sub('"valid":true', '"valid":"false"'),
     raw.sub('"valid":true', '"valid":false,"valid":true'), raw.sub("2026-01-15", "invalid")].each do |invalid|
      error = assert_raises(Avatcado::InvalidResponseError) do
        client { response(200, invalid) }.vat.validate(vat_number: "DE111111111")
      end
      refute_match(/synthetic-private-id|DE111/, error.full_message)
    end
    assert client { response(200, POSITIVE.merge(future: "field")) }.vat.validate(vat_number: "DE").data.valid?
  end

  def test_read_retry_headers_and_cancellation_during_wait
    traces = []
    calls = 0
    sdk = client(retries: 1, on_attempt: traces.method(:<<)) do
      calls += 1
      calls == 1 ? response(503, "unavailable", "Retry-After" => "0") : response
    end
    assert sdk.vat.validate(vat_number: "DE111111111").data.valid?
    assert_equal 2, calls
    assert_equal traces.first.request_id, traces.last.request_id
    assert traces.first.will_retry?
    refute traces.last.will_retry?
    assert_equal "/v1/validate", traces.first.path
    token = Avatcado::Cancellation.new
    sdk = client(retries: 1, on_attempt: ->(attempt) { token.cancel if attempt.will_retry? }) do
      response(503, "unavailable", "Retry-After" => "1")
    end
    assert_raises(Avatcado::CancelledError) { sdk.rates.list(cancellation: token) }
    assert_raises(Avatcado::CancelledError) { client { flunk }.rates.list(cancellation: token) }
  end

  def test_deadlines_and_active_cancellation
    [{ timeout: 0.04 }, { total_timeout: 0.04 }].each do |options|
      sdk = client(**options) { sleep 1 }
      assert_raises(Avatcado::TimeoutError) { sdk.rates.list }
    end
    started = Queue.new
    token = Avatcado::Cancellation.new
    thread = Thread.new { started.pop; token.cancel }
    sdk = client { started << true; sleep 1 }
    assert_raises(Avatcado::CancelledError) { sdk.rates.list(cancellation: token) }
    thread.join
  end

  def test_ambiguous_side_effects_do_not_repeat
    [-> { raise IOError, "synthetic-private-id" }, -> { response(503, "unavailable") }, -> { response(307, "") },
     -> { response(429, { error: { code: "burst_limit_exceeded" } }) },
     -> { response(429, BURST.merge(data: nil)) }, -> { response(429, BURST, "Retry-After" => "999999999") }].each do |failure|
      [->(c) { c.vat.submit(vat_number: "DE111111111") }, ->(c) { c.vat.submit_batch(vat_numbers: ["DE111111111"]) },
       ->(c) { c.vat.validate_batch(vat_numbers: ["DE111111111"]) },
       ->(c) { c.webhooks.set_config(url: "https://example.test/receive") },
       ->(c) { c.webhooks.delete_config }, ->(c) { c.webhooks.test },
       ->(c) { c.webhooks.replay_delivery(id: UUID) }].each do |operation|
        attempts = 0
        sdk = client(retries: 2) { attempts += 1; failure.call }
        error = assert_raises(Avatcado::Error) { operation.call(sdk) }
        assert_equal 1, attempts
        refute_match(/synthetic-private-id|DE111|avat_test/, error.full_message)
        assert_nil error.cause
      end
    end
  end

  def test_confirmed_burst_refusal_can_retry
    sent = []
    sdk = client(retries: 1) do |req|
      sent << req
      next response(429, BURST, "Retry-After" => "0") if sent.size == 1
      response(202, { data: { request_id: UUID, vat_number: "DE111111111", status: "pending" }, meta: { request_id: "synthetic-private-id" } })
    end
    assert_equal UUID, sdk.vat.submit(vat_number: "DE111111111").data.request_id
    assert_equal 2, sent.size
    assert_equal sent.first.body, sent.last.body
    assert_equal sent.first.headers, sent.last.headers
  end

  def test_safe_error_fields_and_traces
    traces = []
    sdk = client(on_attempt: traces.method(:<<)) do
      response(403, { error: { code: "private_identifier", message: "DE111111111", docs_url: "https://other.invalid",
                                upgrade_url: "https://other.invalid" }, meta: { request_id: "synthetic-private-id" } })
    end
    error = assert_raises(Avatcado::PermissionError) { sdk.webhooks.get_delivery(id: UUID) }
    assert_equal "synthetic-private-id", error.request_id
    assert_equal 403, error.status
    assert_nil error.problem.docs_url
    assert_nil error.problem.upgrade_url
    refute_match(/synthetic-private-id|private_identifier|DE111|00000000/, [error.inspect, error.to_s, error.full_message, error.to_json, traces.first.code, traces.first.path].join)
  end

  def test_shared_client
    ids = Queue.new
    sdk = client { |req| ids << req.headers["X-Request-ID"]; response }
    threads = 24.times.map { Thread.new { sdk.vat.validate(vat_number: "DE111111111").data.valid? } }
    assert threads.all?(&:value)
    assert_equal 24, 24.times.map { ids.pop }.uniq.size
  end
end
