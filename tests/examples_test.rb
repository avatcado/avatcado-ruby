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
    { "valid" => "Verified", "invalid" => "Unregistered", "malformed" => "Correct format",
      "outage" => "Retry later", "stale" => "Review" }.each do |name, decision|
      assert_equal decision, Checkout.example(name)
    end
    assert_raises(ArgumentError) { Checkout.example("other") }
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
