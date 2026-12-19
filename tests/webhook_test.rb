# frozen_string_literal: true

require_relative "test_helper"

class WebhookTest < Minitest::Test
  include Fixtures
  NOW = Time.at(1_768_478_400).freeze
  SECRET = "synthetic-webhook-key-v1"
  RAW = JSON.generate({ event: "validation.completed", data: POSITIVE.fetch(:data),
                        meta: { request_id: UUID }, created_at: NOW.getutc.iso8601 }).freeze

  def headers(body = RAW)
    stamp = NOW.to_i.to_s
    digest = OpenSSL::HMAC.hexdigest("SHA256", SECRET, "#{stamp}.#{body}")
    { "X-Avatcado-Signature" => "sha256=#{digest}", "X-Avatcado-Timestamp" => stamp }
  end

  def verify(raw = RAW, h = headers, **options)
    Avatcado::Webhook.verify(body: raw, headers: h, secret: SECRET, now: NOW, **options)
  end

  def test_authenticates_the_raw_bytes_before_parsing
    raw = "  #{RAW}\n"
    event = verify(raw, headers(raw))
    assert_instance_of Avatcado::ValidationCompletedEvent, event
    assert event.data.valid?
    assert_equal "validation:#{UUID}", event.event_key
    assert_raises(Avatcado::WebhookError) { verify(raw) }
    assert_raises(Avatcado::WebhookError) { verify(secret: "other") }
    assert_raises(Avatcado::WebhookError) { verify(secret: " ") }
    assert_raises(Avatcado::WebhookError) { verify("{}", headers("{}")) }
    assert_raises(Avatcado::WebhookError) { verify("not JSON", headers("not JSON")) }
    malformed = RAW.sub('"valid":true', '"valid":false,"valid":true')
    assert_raises(Avatcado::WebhookError) { verify(malformed, headers(malformed)) }
    refute_match(/#{UUID}|DE111|#{SECRET}/, [event.inspect, event.to_s, event.to_json].join)
  end

  def test_mixed_legacy_headers_and_duplicates
    current = headers
    legacy = current.transform_keys { |name| name.sub("Avatcado", "Vatly").downcase }
    assert verify(RAW, legacy)
    assert verify(RAW, current.merge(legacy))
    assert verify(RAW, current.transform_values { |v| [v] })
    [current.merge("X-Vatly-Signature" => legacy["x-vatly-signature"]),
     current.merge("x-avatcado-signature" => current["X-Avatcado-Signature"]),
     current.merge("X-Avatcado-Event" => "validation.failed"),
     current.merge("X-Avatcado-Delivery-ID" => "one", "X-Vatly-Delivery-ID" => "two"),
     current.merge(legacy).merge("x-vatly-timestamp" => "1"),
     current.merge("X-Avatcado-Timestamp" => "0#{NOW.to_i}"),
     current.merge("X-Avatcado-Signature" => "sha256=abc"),
     current.transform_values { |v| [v, v] }, {}].each do |bad|
      error = assert_raises(Avatcado::WebhookError) { verify(RAW, bad) }
      assert_nil error.cause
      refute_includes error.full_message, SECRET
    end
  end

  def test_clock_boundaries
    assert verify(now: NOW + 300)
    assert verify(now: NOW - 300)
    assert verify(tolerance: 0)
    [-301, 301].each { |offset| assert_raises(Avatcado::WebhookError) { verify(now: NOW + offset) } }
    [-1, 301, Float::NAN, "5"].each { |value| assert_raises(Avatcado::WebhookError) { verify(tolerance: value) } }
  end
end
