# frozen_string_literal: true

module Avatcado
  # Reuse a client across requests. Inject a thread-safe callable transport when sharing it.
  class Client
    include Sensitive
    attr_reader :vat, :eori, :rates, :webhooks

    def initialize(api_key:, base_url: Executor::ORIGIN, timeout: 10, total_timeout: 30, retries: 0,
                   max_retry_delay: 5, transport: HTTP::Transport.new, on_attempt: nil)
      executor = Executor.new(api_key:, base_url:, timeout:, total_timeout:, retries:, max_retry_delay:, transport:, on_attempt:)
      @vat = VAT.new(executor)
      @eori = EORI.new(executor)
      @rates = Rates.new(executor)
      @webhooks = Webhooks.new(executor)
      freeze
    end
  end

  class Service
    include Sensitive

    def initialize(executor)
      @executor = executor
      freeze
    end

    private

    def text(input)
      unless input.is_a?(String) && input.valid_encoding? && input.ascii_only? && !input.strip.empty?
        raise ArgumentError, "A nonempty identifier is required"
      end
      input
    end

    def registration(value) = text(Identifier.text(value))

    def flag(value)
      raise ArgumentError, "Expected true, false or nil" unless [nil, true, false].include?(value)
      value
    end

    def uuid(input)
      raise ArgumentError, "Expected a UUID" unless Decoder::UUID.match?(text(input))
      input
    end
  end
  private_constant :Service

  # VAT and GST lookups share the same endpoints and options.
  class VAT < Service
    def validate(vat_number:, requester_vat_number: nil, cache: nil, fallback: nil, request_id: nil, cancellation: nil)
      params = { vat_number: registration(vat_number) }.merge(options(requester_vat_number, cache, fallback))
      @executor.call("GET", "/v1/validate", :VATResult, VATMeta, params:, request_id:, cancellation:)
    end

    def validate_batch(vat_numbers:, requester_vat_number: nil, cache: nil, fallback: nil, request_id: nil, cancellation: nil)
      params = { vat_numbers: numbers(vat_numbers, 50) }.merge(options(requester_vat_number, cache, fallback))
      @executor.call("POST", "/v1/validate/batch", :BatchResult, BatchMeta, params:, request_id:, cancellation:)
    end

    def submit(vat_number:, requester_vat_number: nil, cache: nil, fallback: nil, request_id: nil, cancellation: nil)
      params = { vat_number: registration(vat_number) }.merge(options(requester_vat_number, cache, fallback))
      @executor.call("POST", "/v1/validate/async", :Submission, RequestInfo, params:, expected: 202, request_id:, cancellation:)
    end

    def submit_batch(vat_numbers:, requester_vat_number: nil, cache: nil, fallback: nil, request_id: nil, cancellation: nil)
      params = { vat_numbers: numbers(vat_numbers, 1000) }.merge(options(requester_vat_number, cache, fallback))
      @executor.call("POST", "/v1/validate/async/batch", :BatchSubmission, RequestInfo,
                     params:, expected: 202, request_id:, cancellation:)
    end

    private

    def options(requester, cache, fallback)
      { requester_vat_number: requester.nil? ? nil : registration(requester), cache: flag(cache), fallback: flag(fallback) }.compact
    end

    def numbers(values, maximum)
      unless values.is_a?(Array) && values.size.between?(1, maximum)
        raise ArgumentError, "Batch must contain between 1 and #{maximum} identifiers"
      end
      values.map { |value| registration(value) }
    end
  end

  class EORI < Service
    def validate(eori_number:, cache: nil, request_id: nil, cancellation: nil)
      params = { eori_number: registration(eori_number), cache: flag(cache) }.compact
      @executor.call("GET", "/v1/eori/validate", :EORIResult, EORIMeta, params:, request_id:, cancellation:)
    end
  end

  class Rates < Service
    def list(request_id: nil, cancellation: nil)
      @executor.call("GET", "/v1/rates", [:array, :VATRate], RatesMeta, request_id:, cancellation:)
    end

    def get(country_code:, request_id: nil, cancellation: nil)
      raise ArgumentError, "Expected a two-letter code" unless text(country_code).match?(/\A[A-Za-z]{2}\z/)
      @executor.call("GET", "/v1/rates/#{country_code.upcase}", :VATRate, RatesMeta,
                     template: "/v1/rates/{country_code}", request_id:, cancellation:)
    end
  end

  class Webhooks < Service
    CONFIG = "/v1/webhooks/config"
    DELIVERIES = "/v1/webhooks/deliveries"

    def get_config(request_id: nil, cancellation: nil)
      @executor.call("GET", CONFIG, :WebhookConfig, RequestInfo, request_id:, cancellation:)
    end

    def set_config(url:, enabled: nil, request_id: nil, cancellation: nil)
      target = URI.parse(text(url))
      unless target.is_a?(URI::HTTPS) && target.hostname && !target.userinfo && !target.fragment
        raise ArgumentError, "Expected an HTTPS receiver URL"
      end
      params = { url:, enabled: flag(enabled) }.compact
      @executor.call("PUT", CONFIG, :WebhookConfig, RequestInfo, params:, request_id:, cancellation:)
    rescue URI::InvalidURIError
      raise ArgumentError, "Expected an HTTPS receiver URL", cause: nil
    end

    def delete_config(request_id: nil, cancellation: nil)
      @executor.call("DELETE", CONFIG, :Deletion, RequestInfo, request_id:, cancellation:)
    end

    def test(request_id: nil, cancellation: nil)
      @executor.call("POST", "/v1/webhooks/test", :DeliveryOutcome, RequestInfo, request_id:, cancellation:)
    end

    def list_deliveries(limit: nil, cursor: nil, status: nil, request_id: nil, cancellation: nil)
      unless limit.nil? || (limit.is_a?(Integer) && limit.between?(1, 50))
        raise ArgumentError, "Expected a delivery limit from 1 to 50"
      end
      unless status.nil? || %w[failed success].include?(status)
        raise ArgumentError, "Expected failed or success"
      end
      params = { limit:, cursor: cursor.nil? ? nil : uuid(cursor), status: }.compact
      @executor.call("GET", DELIVERIES, :DeliveryPage, RequestInfo, params:, request_id:, cancellation:)
    end

    def get_delivery(id:, request_id: nil, cancellation: nil)
      @executor.call("GET", "#{DELIVERIES}/#{uuid(id)}", :DeliveryDetail, RequestInfo,
                     template: "#{DELIVERIES}/{id}", request_id:, cancellation:)
    end

    def replay_delivery(id:, request_id: nil, cancellation: nil)
      @executor.call("POST", "#{DELIVERIES}/#{uuid(id)}/replay", :DeliveryOutcome, RequestInfo,
                     template: "#{DELIVERIES}/{id}/replay", request_id:, cancellation:)
    end
  end
end
