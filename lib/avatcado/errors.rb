# frozen_string_literal: true

module Avatcado
  # The root for SDK failures. Details stay available through explicit readers.
  class Error < StandardError
    attr_reader :status, :request_id, :rate_limit, :code

    def initialize(summary, code:, status: nil, request_id: nil, rate_limit: nil, retryable: false)
      @status = status
      @code = code
      @request_id = request_id
      @rate_limit = rate_limit
      @retryable = retryable
      super(summary)
    end

    def retryable? = @retryable
    def as_json(*) = { error: self.class.name, status: }
    def to_json(*) = JSON.generate(as_json)
    def pretty_print(printer) = printer.text(inspect)
  end

  class ConfigurationError < Error
    def initialize
      super("Invalid Avatcado client configuration", code: "configuration_error")
    end
  end

  class APIError < Error
    attr_reader :problem, :validation_id

    def initialize(problem:, status:, validation_id: nil, **options)
      @problem = problem
      @validation_id = validation_id
      super("Avatcado request failed (HTTP #{status})", code: problem.code, status:, **options)
    end
  end

  class AuthenticationError < APIError; end
  class PermissionError < APIError; end
  class InvalidRequestError < APIError; end
  class NotFoundError < APIError; end
  class RateLimitError < APIError; end
  class UnavailableError < APIError; end

  class NetworkError < Error
    def initialize(**options) = super("Avatcado network failure", code: "network_error", **options)
  end

  class TimeoutError < Error
    def initialize(**options) = super("Avatcado request timed out", code: "timeout", **options)
  end

  class CancelledError < Error
    def initialize(**options) = super("Avatcado request cancelled", code: "cancelled", **options)
  end

  class InvalidResponseError < Error
    def initialize(**options) = super("Invalid Avatcado response", code: "invalid_response", **options)
  end

  class WebhookError < Error
    def initialize = super("Invalid Avatcado webhook", code: "invalid_webhook")
  end
end
