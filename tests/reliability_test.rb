# frozen_string_literal: true

require_relative "test_helper"
require "avatcado/testing"
require "stringio"
require "zlib"

class ReliabilityTest < Minitest::Test
  include Fixtures

  def test_duplicate_json_members_never_settle_a_registration_or_authorize_a_retry
    valid = JSON.generate(POSITIVE)
    prefixes = [
      '{"d\u0061ta":null,',
      '{"extra":{"valid":true,"v\u0061lid":false},',
      '{"extra":[{"":false,"":true}],',
      '{/* " */"extra":false,"extra":true,'
    ]
    _, warnings = capture_io do
      prefixes.each do |prefix|
        raw = prefix + valid.delete_prefix("{")
        error = assert_raises(Avatcado::InvalidResponseError) do
          client { response(200, raw) }.vat.validate(vat_number: "DE111111111")
        end
        assert_nil error.cause
      end
    end
    assert_empty warnings
    burst = '{"err\u006fr":null,' + JSON.generate(BURST).delete_prefix("{")
    attempts = 0
    sdk = client(retries: 1) { attempts += 1; response(429, burst, "retry-after" => "0") }
    refusal = assert_raises(Avatcado::RateLimitError) { sdk.vat.submit(vat_number: "DE111111111") }
    refute refusal.retryable?
    assert_equal 1, attempts
  end

  def assert_no_burst_retry(raw)
    attempts = 0
    sdk = client(retries: 1) { attempts += 1; response(429, raw, "retry-after" => "0") }
    refusal = assert_raises(Avatcado::RateLimitError) { sdk.vat.submit(vat_number: "DE111111111") }
    refute refusal.retryable?
    assert_equal 1, attempts
  end

  def test_ambiguous_burst_fields_never_repeat_submissions
    raw = JSON.generate(BURST)
    %w[code c\u006fde CODE C\u004fDE].each do |key|
      assert_no_burst_retry(raw.sub('"code":') { %("#{key}":"quota_exceeded","code":) })
    end
    assert_no_burst_retry(raw.sub('"message":', '"MESSAGE":null,"message":'))
    assert_no_burst_retry(raw.sub('"meta":', '"META":null,"meta":'))
    assert_no_burst_retry(raw.sub('"request_id":', '"REQUEST_ID":null,"request_id":'))
  end

  def test_invalid_unicode_or_json_never_authorizes_a_retry
    raw = JSON.generate(BURST)
    assert_no_burst_retry(raw.b.sub("refused", "\xff".b))
    assert_no_burst_retry(raw.chop)
    assert_no_burst_retry(raw.chop + ",}")
    assert_no_burst_retry(raw.sub('"error":') { '"extra":["\udc00"],"error":' })
    assert_no_burst_retry(raw.sub('"error":') { '"extra":{"\udc00":true},"error":' })
  end

  def test_json_syntax_inside_strings_and_distinct_objects_is_data
    punctuation = %q{https://example.test/a:b/\"quoted\":/* text */} + "\\"
    extra = [{ "name:\"" => punctuation }, { "name:\"" => "A:B" }]
    valid = JSON.generate(POSITIVE.merge(extra:)).sub("A:B") { 'A\u003aB' }
    assert client { response(200, valid) }.vat.validate(vat_number: "DE111111111").data.valid?
  end

  def test_incomplete_batch_cannot_shift_input_rows
    direct = { data: { results: [POSITIVE], summary: { total: 1, succeeded: 1, failed: 0 } },
               meta: { request_id: "offline" } }
    queued = { data: { rejected: [], total: 1, accepted: 1, batch_id: UUID, status: "pending" },
               meta: { request_id: "offline" } }
    duplicate = ["DE111111111"] * 2
    assert_raises(Avatcado::InvalidResponseError) do
      client { response(200, direct) }.vat.validate_batch(vat_numbers: duplicate)
    end
    assert_raises(Avatcado::InvalidResponseError) do
      client { response(202, queued) }.vat.submit_batch(vat_numbers: duplicate)
    end
    missing = POSITIVE.merge(meta: { cached: false, stale: false })
    row = direct.merge(data: direct[:data].merge(results: [missing]))
    assert_raises(Avatcado::InvalidResponseError) do
      client { response(200, row) }.vat.validate_batch(vat_numbers: ["DE111111111"])
    end
  end

  def test_invalid_source_metadata_never_confirms_registration
    [{ source: " " }, { source_status: "unexpected" }, { source_status: "cached" }, { source_status: "unavailable" },
     { stale: true }, { cached: true }, { cached_at: "2026-01-15T12:00:00Z" }, { mode: "invalid" }].each do |change|
      data = POSITIVE.merge(meta: POSITIVE.fetch(:meta).merge(change))
      error = assert_raises(Avatcado::InvalidResponseError, change.inspect) do
        client { response(200, data) }.vat.validate(vat_number: "DE111111111")
      end
      assert_nil error.cause
      assert_equal 200, error.status
    end
    unknown = POSITIVE.merge(meta: POSITIVE.fetch(:meta).merge(source: "future_register", extra: true))
    result = client { response(200, unknown) }.vat.validate(vat_number: "DE111111111")
    assert_equal "future_register", result.meta.source
    eori = { data: POSITIVE.fetch(:data).except(:vat_number).merge(eori_number: "DE111111111"),
             meta: POSITIVE.fetch(:meta).merge(source_status: "fallback") }
    assert_raises(Avatcado::InvalidResponseError) do
      client { response(200, eori) }.eori.validate(eori_number: "DE111111111")
    end
  end

  def test_webhook_management_requires_complete_evidence
    config = { url: "https://example.test", enabled: true, signing_secret: "test", created_at: "2026-01-15T12:00:00Z" }
    attempt = { id: "invalid", event_type: "test", url: config[:url], success: true,
                response_status: 200, duration_ms: 20, attempt_number: 1, created_at: config[:created_at] }
    [[:delete_config, { deleted: false }], [:get_config, config.merge(signing_secret: " ")],
     [:get_config, config.merge(url: "http://example.test")], [:get_config, config.merge(url: "invalid")],
     [:test, { status_code: 900, duration_ms: 10, success: true }],
     [:list_deliveries, { deliveries: [attempt], has_more: true }],
     [:list_deliveries, { deliveries: [attempt.merge(id: UUID, attempt_number: 0)], has_more: false }]].each do |name, data|
      sdk = client { response(200, { data:, meta: { request_id: "private" } }) }
      assert_raises(Avatcado::InvalidResponseError, name.to_s) { sdk.webhooks.public_send(name) }
    end
  end

  def test_invalid_delays_and_ambiguous_envelopes_never_repeat_submissions
    [[BURST, { "Retry-After" => "0, 3600" }],
     [BURST, { "Retry-After" => "ignored", "retry-after" => "0" }],
     [BURST.merge(Data: { accepted: 1 }), { "Retry-After" => "0" }],
     [BURST.merge(ERROR: { code: "other_failure" }), { "Retry-After" => "0" }]].each do |body, headers|
      attempts = 0
      sdk = client(retries: 1) { attempts += 1; response(429, body, headers) }
      error = assert_raises(Avatcado::RateLimitError) { sdk.vat.submit(vat_number: "DE111111111") }
      refute error.retryable?
      assert_equal 1, attempts
    end
  end

  class BrokenReply
    attr_reader :code

    def initialize(code)
      @code = code.to_s
    end

    def each_header = { "retry-after" => "0" }.each
    def read_body = raise(EOFError, "synthetic-private-id")
  end

  class Session
    attr_accessor :use_ssl, :open_timeout, :read_timeout, :write_timeout, :max_retries
    attr_reader :calls, :closes

    def initialize(status)
      @status = status
      @calls = @closes = 0
    end

    def use_ssl? = use_ssl

    def start
      yield self
    ensure
      @closes += 1
    end

    def request(_message)
      @calls += 1
      yield BrokenReply.new(@status)
    end
  end

  # Net::HTTP reads the body again after yielding a response unless its
  # decoder has either finished or unwound the block on an exception.
  class FramedSession < Session
    attr_accessor :ignore_eof if Net::HTTPResponse.method_defined?(:ignore_eof=)

    def initialize(wire)
      super(429)
      @wire = wire
      @ignore_eof = true
    end

    def request(message)
      @calls += 1
      socket = Net::BufferedIO.new(StringIO.new(@wire))
      reply = Net::HTTPResponse.read_new(socket)
      reply.decode_content = message.decode_content
      reply.ignore_eof = @ignore_eof if reply.respond_to?(:ignore_eof=)
      reply.reading_body(socket, true) { yield reply }
    ensure
      socket.close
    end
  end

  class LegacySession < FramedSession
    undef_method :ignore_eof= if method_defined?(:ignore_eof=)
  end

  def test_incomplete_http_frames_never_authorize_another_write
    data = JSON.generate(BURST)
    head = "HTTP/1.1 429 Rate Limit\r\nRetry-After: 0\r\n"
    incomplete = "Content-Length: #{data.bytesize + 10}\r\n\r\n#{data}"
    chunked = "Transfer-Encoding: chunked\r\n\r\n#{data.bytesize.to_s(16)}\r\n#{data}\r\n"
    [FramedSession.new(head + incomplete), FramedSession.new(head + chunked),
     LegacySession.new(head + incomplete)].each do |wire|
      Net::HTTP.stub(:new, wire) do
        sdk = Avatcado::Client.new(api_key: KEY, base_url: "http://127.0.0.1:8080", retries: 1)
        error = assert_raises(Avatcado::RateLimitError) { sdk.vat.submit(vat_number: "DE111111111") }
        refute error.retryable?
        assert_equal 1, wire.calls
        assert_equal 1, wire.closes
      end
    end
  end

  def test_complete_http_frame_preserves_an_explicit_burst_refusal
    data = JSON.generate(BURST).sub('"code":') { '"extra":"\ud83e\udd51","c\u006fde":' }
    head = "HTTP/1.1 429 Rate Limit\r\nRetry-After: 0\r\nContent-Length: #{data.bytesize}\r\n\r\n"
    wire = FramedSession.new(head + data)
    Net::HTTP.stub(:new, wire) do
      sdk = Avatcado::Client.new(api_key: KEY, base_url: "http://127.0.0.1:8080", retries: 1)
      error = assert_raises(Avatcado::RateLimitError) { sdk.vat.submit(vat_number: "DE111111111") }
      assert error.retryable?
      assert_equal 2, wire.calls
      assert_equal 2, wire.closes
    end
  end

  def test_corrupt_gzip_preserves_terminal_status_without_retry
    data = Zlib.gzip(JSON.generate(BURST))
    data.setbyte(-5, data.getbyte(-5) ^ 1)
    [401, 429].each do |status|
      head = "HTTP/1.1 #{status} Error\r\nContent-Encoding: gzip\r\nContent-Length: #{data.bytesize}\r\n\r\n"
      wire = FramedSession.new(head.b + data)
      Net::HTTP.stub(:new, wire) do
        sdk = Avatcado::Client.new(api_key: KEY, base_url: "http://127.0.0.1:8080", retries: 1)
        error = assert_raises(Avatcado::Error) { sdk.rates.list }
        assert_equal status, error.status
        refute error.retryable?
        assert_equal 1, wire.calls
        assert_equal 1, wire.closes
      end
    end
  end

  def test_missing_chunk_trailer_keeps_known_authentication_status
    wire = FramedSession.new("HTTP/1.1 401 Denied\r\nTransfer-Encoding: chunked\r\n\r\n2\r\n{}\r\n")
    Net::HTTP.stub(:new, wire) do
      sdk = Avatcado::Client.new(api_key: KEY, base_url: "http://127.0.0.1:8080", retries: 1)
      error = assert_raises(Avatcado::AuthenticationError) { sdk.rates.list }
      refute error.retryable?
      assert_equal 1, wire.calls
      assert_equal 1, wire.closes
    end
  end

  class TimedOutSession < Session
    class TimedOutReply < BrokenReply
      def read_body
        yield JSON.generate(Fixtures::BURST)
        raise Net::ReadTimeout
      end
    end

    def request(_message)
      @calls += 1
      yield TimedOutReply.new(@status)
    end
  end

  def test_read_timeout_discards_a_complete_looking_refusal
    [401, 429].product([:read, :submit]).each do |status, operation|
      wire = TimedOutSession.new(status)
      Net::HTTP.stub(:new, wire) do
        sdk = Avatcado::Client.new(api_key: KEY, base_url: "http://127.0.0.1:8080", retries: 1)
        expected = status == 401 ? Avatcado::AuthenticationError : Avatcado::RateLimitError
        error = assert_raises(expected) do
          operation == :read ? sdk.rates.list : sdk.vat.submit(vat_number: "DE111111111")
        end
        refute error.retryable?
        assert_equal 1, wire.calls
        assert_equal 1, wire.closes
      end
    end
  end

  class StalledSession < Session
    class StalledReply < BrokenReply
      def read_body = sleep(3)
    end

    def request(_message)
      @calls += 1
      yield StalledReply.new(@status)
    end
  end

  def test_attempt_deadline_keeps_a_known_terminal_response
    [401, 429].product([nil, Avatcado::Cancellation.new]).each do |status, token|
      wire = StalledSession.new(status)
      Net::HTTP.stub(:new, wire) do
        sdk = Avatcado::Client.new(api_key: KEY, base_url: "http://127.0.0.1:8080", retries: 1, timeout: 0.05)
        expected = status == 401 ? Avatcado::AuthenticationError : Avatcado::RateLimitError
        error = assert_raises(expected) { sdk.rates.list(cancellation: token) }
        refute error.retryable?
        assert_equal 1, wire.calls
        assert_equal 1, wire.closes
      end
    end
  end

  def test_interrupted_terminal_http_status_stops_and_closes_session
    [401, 403, 429, 503].each do |status|
      wire = Session.new(status)
      Net::HTTP.stub(:new, wire) do
        sdk = Avatcado::Client.new(api_key: KEY, base_url: "http://127.0.0.1:8080", retries: 1)
        error = assert_raises(Avatcado::Error) { sdk.rates.list }
        assert_equal status, error.status
        assert_equal status == 503 ? 2 : 1, wire.calls
        assert_equal wire.calls, wire.closes
        refute_match(/synthetic-private-id|avat_test/, error.full_message)
      end
    end
  end

  def test_total_deadline_and_cancellation_include_decoding
    token = Avatcado::Cancellation.new
    interrupted = Class.new(Avatcado::HTTP::Response) do
      define_method(:body) { token.cancel; super() }
    end
    reply = interrupted.new(status: 200, body: JSON.generate(POSITIVE))
    assert_raises(Avatcado::CancelledError) do
      client { reply }.vat.validate(vat_number: "DE111111111", cancellation: token)
    end
    slow = Class.new(Avatcado::HTTP::Response) do
      def body
        sleep 0.06
        super
      end
    end
    delayed = slow.new(status: 200, body: JSON.generate(POSITIVE))
    assert_raises(Avatcado::TimeoutError) do
      client(total_timeout: 0.02) { delayed }.vat.validate(vat_number: "DE111111111")
    end
  end

  def test_empty_signed_test_payload_is_rejected
    body = JSON.generate(event: "test", data: { message: "" }, created_at: "2026-01-15T12:00:00Z")
    headers = Avatcado::Testing.sign_webhook(body:, secret: "example")
    assert_raises(Avatcado::WebhookError) { Avatcado::Webhook.verify(body:, secret: "example", headers:) }
  end
  def test_supported_copy_and_paste_separators_work_remotely
    number = "DE\u00A0111111111"
    requester = "NL\u202F111111111B01"
    eori = "NL\u00A0111111111"
    assert_equal :recognized, Avatcado::Format.vat(number)
    assert_equal :recognized, Avatcado::Format.eori(eori)
    Avatcado::Testing.mock do |mock|
      mock.respond(method: "GET", path: "/v1/validate?vat_number=DE111111111&requester_vat_number=NL111111111B01",
                   body: POSITIVE)
      mock.eori("NL111111111", :valid)
      assert mock.client.vat.validate(vat_number: number, requester_vat_number: requester).data.valid?
      assert mock.client.eori.validate(eori_number: eori).data.valid?
    end
    refute_equal :recognized, Avatcado::Format.vat("FR\u00DF123456789")
    refute_equal :recognized, Avatcado::Format.eori("NL\u00DF123")
    assert_raises(ArgumentError) { client { flunk }.vat.validate(vat_number: "DE❤") }
  end
end
