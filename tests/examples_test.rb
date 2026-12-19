# frozen_string_literal: true

require_relative "test_helper"
require_relative "../examples/checkout/app"
require_relative "../examples/checkout/receiver"
require_relative "../examples/first_request"

class ExamplesTest < Minitest::Test
  include Fixtures

  def test_first_request_requires_test_key_and_validates_once
    ["", "avat_live_example", "avat_test_"].each do |bad|
      assert_raises(ArgumentError) { first_request(bad, transport: ->(_) { flunk }) }
    end
    Avatcado::Testing.mock do |mock|
      mock.vat("DE111111111", :valid)
      assert_output("true test\n") { first_request(KEY, transport: mock) }
    end
  end

  def test_checkout
    { "valid" => "Simulated valid", "invalid" => "Simulated invalid", "malformed" => "Correct format",
      "outage" => "Retry later", "stale" => "Review" }.each do |name, decision|
      assert_equal decision, Checkout.example(name)
    end
    assert_raises(ArgumentError) { Checkout.example("other") }
  end

  def test_checkout_matches_the_answer_to_the_requested_registration
    meta = POSITIVE.fetch(:meta).except(:mode).merge(source: "vies")
    answer = POSITIVE.merge(meta:)
    checkout = Checkout.new(client { response(200, answer) })
    assert_equal "Verified", checkout.decision("DE111111111")
    assert_equal "Review", checkout.decision("DE000000000")
    negative = answer.merge(data: answer.fetch(:data).merge(valid: false))
    assert_equal "Unregistered", Checkout.new(client { response(200, negative) }).decision("DE111111111")
  end

  def test_one_simulation_marker_is_enough_to_keep_an_answer_out_of_live_records
    [{ source: "vies", mode: "test" }, { source: "test", mode: nil }].each do |markers|
      answer = POSITIVE.merge(meta: POSITIVE.fetch(:meta).merge(markers).compact)
      assert_equal "Simulated valid", Checkout.new(client { response(200, answer) }).decision("DE111111111")
    end
  end

  def test_receiver_handles_repeated_events_concurrently
    receiver = Receiver.new("synthetic")
    raw = JSON.generate(event: "validation.completed", data: POSITIVE.fetch(:data),
                        meta: { request_id: UUID }, created_at: "2026-01-15T12:00:00Z")
    headers = Avatcado::Testing.sign_webhook(body: raw, secret: "synthetic")
    assert_equal 400, receiver.call(raw + " ", headers)
    assert_equal 0, receiver.size
    threads = 12.times.map { Thread.new { receiver.call(raw, headers) } }
    assert threads.all? { |thread| thread.value == 204 }
    assert_equal 1, receiver.size
  end
end
