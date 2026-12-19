# frozen_string_literal: true

require_relative "test_helper"
require_relative "../scripts/gateway"

class ContractTest < Minitest::Test
  CONTRACT = Gateway.new(File.expand_path("fixtures/contract-v1.json", __dir__))

  CONTRACT.cases.each do |item|
    define_method("test_contract_#{item.fetch("id").tr("-", "_")}") do
      count = 0
      adapter = lambda do |request|
        count += 1
        expected = item.fetch("request")
        assert_equal expected.fetch("method"), request.method
        assert_equal "http://127.0.0.1:8080" + expected.fetch("path"), request.url
        assert_equal "Bearer #{Gateway::KEY}", request.headers.fetch("Authorization")
        assert_equal "application/json", request.headers.fetch("Accept")
        assert_equal "avatcado-ruby/#{Avatcado::VERSION}", request.headers.fetch("User-Agent")
        headers = request.headers.transform_keys(&:downcase)
        expected.fetch("headers").each { |name, value| assert_equal value, headers.fetch(name) }
        if expected.key?("body")
          assert_equal expected.fetch("body"), JSON.parse(request.body)
        else
          assert_nil request.body
        end
        reply = item.fetch("response")
        Avatcado::HTTP::Response.new(status: reply.fetch("status"), headers: reply.fetch("headers"),
                                      body: JSON.generate(reply.fetch("body")))
      end
      client = Avatcado::Client.new(api_key: Gateway::KEY, base_url: "http://127.0.0.1:8080", transport: adapter)
      CONTRACT.check(client, item)
      assert_equal 1, count
      item.fetch("callbacks", []).each { |event| CONTRACT.verify(event) }
    end
  end

  def test_gateway_rejects_missing_or_unsuitable_targets
    ["", "http://localhost:3000", "http://127.0.0.1:0", "http://127.0.0.1:65536",
     "https://api.avatcado.com", "http://127.0.0.1:80@other", "http://127.0.0.1:80/"].each do |url|
      assert_raises(ArgumentError) { Gateway.origin(url) }
    end
    assert_equal 8080, Gateway.origin("http://127.0.0.1:8080").port
  end
end
