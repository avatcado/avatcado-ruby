# frozen_string_literal: true

require "avatcado"

module Avatcado
  # Explicit offline test tools. No global interception or network fallback.
  module Testing
    class ExpectationError < StandardError; end

    # Automatically check the expected exchanges after a successful block.
    def self.mock
      mock = Mock.new
      result = yield mock
      mock.verify!
      result
    end

    # Use a disposable secret and the exact bytes you will pass to the receiver.
    def self.sign_webhook(body:, secret:, now: Time.now)
      stamp = now.to_i.to_s
      digest = OpenSSL::HMAC.hexdigest("SHA256", secret, stamp.b + ".".b + body.b)
      { "X-Avatcado-Timestamp" => stamp, "X-Avatcado-Signature" => "sha256=#{digest}" }.freeze
    end

    # Per-test response queue. Matching requests can arrive concurrently.
    class Mock
      include Sensitive
      attr_reader :client

      def initialize
        @mutex = Mutex.new
        @pending = []
        @calls = @unexpected = 0
        @client = Client.new(api_key: "avat_test_sdk_fixture", transport: self)
      end

      def calls = @mutex.synchronize { @calls }

      def vat(number, outcome)
        lookup(:vat_number, "/v1/validate", number, outcome)
      end

      def eori(number, outcome)
        lookup(:eori_number, "/v1/eori/validate", number, outcome)
      end

      def respond(method:, path:, body:, status: 200, headers: {}, request_body: nil)
        raw = body.is_a?(String) ? body : JSON.generate(body)
        enqueue(method, path, request_body, HTTP::Response.new(status:, headers:, body: raw))
      end

      def fail(method:, path:, request_body: nil)
        enqueue(method, path, request_body, nil)
      end

      def verify!
        @mutex.synchronize do
          unless @pending.empty? && @unexpected.zero?
            raise ExpectationError, "#{@pending.size} unused responses and #{@unexpected} unexpected requests"
          end
        end
        true
      end

      # Implements the same callable interface as the default HTTP transport.
      def call(request)
        path = URI(request.url).request_uri
        key = [request.method, path, request.body && JSON.parse(request.body)]
        @mutex.synchronize do
          @calls += 1
          index = @pending.index { |expected, _| expected == key }
          unless index
            @unexpected += 1
            raise IOError, "Unexpected offline request"
          end
          _, response = @pending.delete_at(index)
          raise IOError, "Simulated network failure" unless response
          response
        end
      end

      private

      def enqueue(method, path, body, response)
        expected = body.is_a?(String) ? JSON.parse(body) : JSON.parse(JSON.generate(body))
        key = [method.dup.freeze, path.dup.freeze, expected].freeze
        @mutex.synchronize { @pending << [key, response] }
        self
      end

      def lookup(field, endpoint, number, outcome)
        path = "#{endpoint}?#{URI.encode_www_form(field => number)}"
        meta = { request_id: "offline" }
        case outcome
        when :malformed, :unavailable
          code = field == :vat_number ? "invalid_vat_format" : "invalid_eori_format"
          code = "upstream_unavailable" if outcome == :unavailable
          status = outcome == :malformed ? 422 : 503
          respond(method: "GET", path:, status:,
                  body: { error: { code:, message: "Synthetic lookup failure", field => number }, meta: })
        when :valid, :invalid, :stale
          now = "2026-01-15T12:00:00Z"
          stale = outcome == :stale
          data = { field => number, valid: outcome != :invalid, country_code: number[0, 2].upcase,
                   company: nil, requested_at: now }
          meta.merge!(mode: "test", source: "test", source_status: stale ? "unavailable" : "live", cached: stale, stale:)
          meta[:cached_at] = now if stale
          respond(method: "GET", path:, body: { data:, meta: })
        else
          raise ArgumentError, "Unknown synthetic outcome"
        end
      end
    end
  end
end
