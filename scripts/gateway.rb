# frozen_string_literal: true

# Run against an installed gem and a synthetic loopback gateway only.
require "avatcado"

class Gateway
  KEY = "avat_test_sdk_fixture"
  attr_reader :cases

  def initialize(file)
    root = JSON.parse(File.binread(file))
    @cases = root.fetch("cases")
    @callbacks = cases.flat_map { |item| item.fetch("callbacks", []) }
    @secret = root.fetch("webhook_secret")
    ensure_match(root.fetch("version") == 1 && cases.size == 53 && @callbacks.size == 5)
    ensure_match(cases.map { |item| item.fetch("id") }.uniq.size == 53)
    ensure_match(cases.map { |item| item.fetch("operation") }.uniq.size == 14)
  end

  def self.origin(raw)
    unless raw.is_a?(String) && raw.match?(%r{\Ahttp://127\.0\.0\.1:[1-9][0-9]{0,4}\z}) && URI(raw).port <= 65_535
      raise ArgumentError, "Expected an explicit HTTP loopback port"
    end
    URI(raw)
  end

  def run(base_url)
    self.class.origin(base_url)
    client = Avatcado::Client.new(api_key: KEY, base_url:, timeout: 300, total_timeout: 300, retries: 0)
    # The gateway holds the replies until every operation has arrived.
    workers = cases.map do |item|
      Thread.new do
        Thread.current.report_on_exception = false
        check(client, item)
      end
    end
    workers.each(&:value)
    request = Avatcado::HTTP::Request.new(method: "GET", url: "#{base_url}/__sdk/callbacks",
                                           headers: { "Authorization" => "Bearer #{KEY}" },
                                           body: nil, timeout: 30, cancellation: nil)
    response = Avatcado::HTTP::Transport.new.call(request)
    ensure_match(response.status == 200)
    callbacks = JSON.parse(response.body)
    ensure_match(callbacks == @callbacks)
    callbacks.each { |item| verify(item) }
  end

  def check(client, item)
    expected = item.fetch("response")
    body = expected.fetch("body")
    headers = expected.fetch("headers")
    begin
      actual = invoke(client, item)
      compare(body.fetch("data"), actual.data)
      compare(body.fetch("meta"), actual.meta)
    rescue Avatcado::APIError => error
      actual = error
      compare(body.fetch("error"), error.problem)
      ensure_match(body.fetch("meta").fetch("request_id") == error.request_id)
      ensure_match(body.fetch("meta")["validation_id"] == error.validation_id)
    end
    ensure_match(actual.status == expected.fetch("status"))
    limit = actual.rate_limit
    ensure_match(limit.retry_after == headers["retry-after"]&.to_i)
    ensure_match(limit.limit == headers["x-ratelimit-limit"]&.to_i)
    ensure_match(limit.remaining == headers["x-ratelimit-remaining"]&.to_i)
    ensure_match(limit.burst_limit == headers["x-burst-limit"]&.to_i)
    ensure_match(limit.burst_remaining == headers["x-burst-remaining"]&.to_i)
    compare(headers["x-ratelimit-reset"], limit.reset)
  end

  def verify(item)
    body = item.fetch("body")
    headers = item.fetch("headers")
    now = Time.at(Integer(headers.fetch("x-avatcado-timestamp"), 10))
    event = Avatcado::Webhook.verify(body:, headers:, secret: @secret, now:)
    compare(JSON.parse(body), event)
    ensure_match(event.event_key.nil? == (event.event == "test"))
    [[body + " ", now], [body, now - 301], [body, now + 301]].each do |raw, at|
      begin
        Avatcado::Webhook.verify(body: raw, headers:, secret: @secret, now: at)
        raise "Unsafe callback accepted"
      rescue Avatcado::WebhookError
        next
      end
    end
  end

  private

  def ensure_match(condition)
    raise "Unexpected contract result" unless condition
  end

  def compare(expected, actual)
    case actual
    when Data
      fields = actual.to_h.transform_keys(&:to_s)
      expected.each { |field, value| compare(value, fields.fetch(field)) }
      fields.each { |name, value| ensure_match(value.nil?) unless expected.key?(name) }
    when Array
      ensure_match(expected.is_a?(Array) && expected.size == actual.size)
      expected.zip(actual).each { |left, right| compare(left, right) }
    when Time
      ensure_match(Time.iso8601(expected) == actual)
    else
      ensure_match(actual == expected)
    end
  end

  def invoke(client, item)
    request = item.fetch("request")
    uri = URI(request.fetch("path"))
    params = request.fetch("body", {}).transform_keys(&:to_sym)
    URI.decode_www_form(uri.query.to_s).each do |name, value|
      params[name.to_sym] = case name
                            when "cache", "fallback" then value == "true"
                            when "limit" then Integer(value, 10)
                            else value
                            end
    end
    params[:request_id] = request.fetch("headers").fetch("x-request-id")
    parts = uri.path.split("/")
    case item.fetch("operation")
    when "validateVatNumber" then client.vat.validate(**params)
    when "batchValidateVatNumbers" then client.vat.validate_batch(**params)
    when "asyncValidateVatNumber" then client.vat.submit(**params)
    when "asyncBatchValidateVatNumbers" then client.vat.submit_batch(**params)
    when "validateEoriNumber" then client.eori.validate(**params)
    when "listVatRates" then client.rates.list(**params)
    when "getVatRateByCountry" then client.rates.get(country_code: parts.fetch(3), **params)
    when "getWebhookConfig" then client.webhooks.get_config(**params)
    when "putWebhookConfig" then client.webhooks.set_config(**params)
    when "deleteWebhookConfig" then client.webhooks.delete_config(**params)
    when "testWebhook" then client.webhooks.test(**params)
    when "listWebhookDeliveries" then client.webhooks.list_deliveries(**params)
    when "getWebhookDelivery" then client.webhooks.get_delivery(id: parts.fetch(4), **params)
    when "replayWebhookDelivery" then client.webhooks.replay_delivery(id: parts.fetch(4), **params)
    else raise "Unexpected operation"
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    raise ArgumentError if ARGV.length > 1
    Timeout.timeout(330) do
      Gateway.new(ARGV.first || "contract.json").run(ENV.fetch("AVATCADO_BASE_URL"))
    end
    puts "Ruby gateway checks passed"
  rescue StandardError
    warn "Ruby gateway checks failed"
    exit 1
  end
end
