# frozen_string_literal: true

require "avatcado"
require "avatcado/testing"

class Checkout
  SCENARIOS = {
    "valid" => ["DE111111111", :valid],
    "invalid" => ["DE000000000", :invalid],
    "malformed" => ["DE123", :malformed],
    "outage" => ["DE999999999", :unavailable],
    "stale" => ["DE555555555", :stale]
  }.freeze

  def initialize(client)
    @client = client
  end

  def decision(number)
    result = @client.vat.validate(vat_number: number)
    return "Review" unless result.data.vat_number == number
    return "Review" if result.meta.stale? || result.meta.cached? || result.meta.source_status != "live"
    if result.meta.mode == "test" || result.meta.source == "test"
      return result.data.valid? ? "Simulated valid" : "Simulated invalid"
    end

    result.data.valid? ? "Verified" : "Unregistered"
  rescue Avatcado::InvalidRequestError => e
    e.code == "invalid_vat_format" ? "Correct format" : "Review"
  rescue Avatcado::UnavailableError, Avatcado::NetworkError, Avatcado::TimeoutError, Avatcado::RateLimitError
    "Retry later"
  rescue Avatcado::Error
    "Review"
  end

  def self.example(scenario)
    number, outcome = SCENARIOS.fetch(scenario) { raise ArgumentError, "Unknown checkout scenario" }
    Avatcado::Testing.mock do |mock|
      mock.vat(number, outcome)
      new(mock.client).decision(number)
    end
  end
end

if $PROGRAM_NAME == __FILE__
  (ARGV.empty? ? Checkout::SCENARIOS.keys : ARGV).each do |name|
    puts format("%-12s %s", name, Checkout.example(name))
  end
end
