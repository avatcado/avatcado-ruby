# frozen_string_literal: true

module Avatcado
  class Executor
    include Sensitive

    ORIGIN = "https://api.avatcado.com"
    TRACE_CODES = %w[invalid_vat_format invalid_eori_format unauthorized forbidden not_found
                     tier_insufficient webhook_not_configured upstream_unavailable
                     upstream_member_state_unavailable burst_limit_exceeded rate_limit_exceeded
                     network_error timeout cancelled invalid_response].freeze

    def initialize(api_key:, base_url:, timeout:, total_timeout:, max_retry_delay:, transport:, retries:, on_attempt:)
      raise ConfigurationError unless api_key.is_a?(String) && api_key.ascii_only? && api_key.match?(/\A[!-~]{1,512}\z/)
      raise ConfigurationError unless [timeout, total_timeout, max_retry_delay].all? do |number|
        (number.is_a?(Integer) || number.is_a?(Float)) && number.positive? && number.to_f.finite?
      end
      raise ConfigurationError unless retries.is_a?(Integer) && retries.between?(0, 10)
      raise ConfigurationError unless transport.respond_to?(:call) && (on_attempt.nil? || on_attempt.respond_to?(:call))
      raise ConfigurationError unless base_url.is_a?(String) && base_url.ascii_only?
      @base_url = base_url.delete_suffix("/").freeze
      unless @base_url == ORIGIN || (@base_url.match?(%r{\Ahttp://127\.0\.0\.1:[1-9]\d{0,4}\z}) && URI(@base_url).port <= 65_535)
        raise ConfigurationError
      end
      @authorization = "Bearer #{api_key}".freeze
      @timeout = timeout.to_f
      @total_timeout = total_timeout.to_f
      @max_retry_delay = max_retry_delay.to_f
      @retries = retries
      @transport = transport
      @on_attempt = on_attempt
      freeze
    end

    def call(method, path, data, meta, params: {}, expected: 200, template: path, request_id: nil, cancellation: nil)
      request_id = SecureRandom.hex(16) if request_id.nil?
      unless request_id.is_a?(String) && request_id.ascii_only? && request_id.match?(/\A[A-Za-z0-9._:-]{1,128}\z/)
        raise ArgumentError, "Invalid request ID"
      end
      raise ArgumentError, "Invalid cancellation token" unless cancellation.nil? || cancellation.is_a?(Cancellation)
      request_id = request_id.dup.freeze
      deadline = clock + @total_timeout
      read = method == "GET"
      headers = { "Accept" => "application/json", "User-Agent" => "avatcado-ruby/#{VERSION}".freeze,
                  "Authorization" => @authorization, "X-Request-ID" => request_id }
      url = @base_url + path
      body = nil
      unless params.empty?
        if read
          url << "?" << URI.encode_www_form(params)
        else
          body = JSON.generate(params).freeze
          headers["Content-Type"] = "application/json"
        end
      end
      batch_size = params[:vat_numbers]&.size
      headers.freeze
      url.freeze

      (@retries + 1).times do |index|
        raise CancelledError.new(request_id:) if cancellation&.cancelled?
        started = clock
        timeout = [@timeout, deadline - started].min
        raise TimeoutError.new(request_id:) unless timeout.positive?
        request = HTTP::Request.new(method:, url:, headers:, body:, timeout:, cancellation:)
        result = nil
        failure = nil
        begin
          reply = exchange(request, request_id, read)
          result = Decoder.response(reply, data, meta, expected:, request_id:, read:, batch_size:)
          raise CancelledError.new(request_id:) if cancellation&.cancelled?
          raise TimeoutError.new(request_id:) if clock >= deadline
        rescue Error => e
          failure = e
        end
        delay = retry_delay(failure, index, deadline)
        observe(method, template, request_id, index, started, result, failure, delay)
        return result unless failure
        raise failure, cause: nil unless delay
        cancellation ? cancellation.wait(delay) : sleep(delay)
      end
    end

    private

    def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def retry_delay(failure, index, deadline)
      return unless failure&.retryable? && index < @retries
      delay = failure.rate_limit&.retry_after || (0.1 * (2**index) * (1 + rand))
      delay if delay <= @max_retry_delay && delay < deadline - clock
    end

    def observe(method, template, request_id, index, started, result, failure, delay)
      return unless @on_attempt
      code = failure&.code
      code = "api_error" if code && !TRACE_CODES.include?(code)
      @on_attempt.call(Attempt.new(method:, path: template.freeze, request_id:, number: index + 1,
                                   status: result&.status || failure&.status, elapsed: clock - started,
                                   code:, will_retry: !delay.nil?))
    rescue StandardError
      # An instrumentation failure must not turn a successful write into an apparent failure.
      nil
    end

    def exchange(request, request_id, read)
      response = request.cancellation ? cancellable(request) : transmit(request)
      raise InvalidResponseError unless response.is_a?(HTTP::Response)
      response
    rescue Timeout::Error
      raise TimeoutError.new(request_id:, retryable: read), cause: nil
    rescue CancelledError
      raise CancelledError.new(request_id:), cause: nil
    rescue InvalidResponseError
      raise InvalidResponseError.new(request_id:), cause: nil
    rescue StandardError
      # A low-level exception can embed the entire URL, headers or payload.
      raise NetworkError.new(request_id:, retryable: read), cause: nil
    end

    # Keep the attempt deadline in the same thread as the HTTP exchange.
    # Net::HTTP can retain a status already received when its body stalls.
    def transmit(request)
      exception = Timeout::Error if @transport.instance_of?(HTTP::Transport)
      Timeout.timeout(request.timeout, exception) { @transport.call(request) }
    end

    # A dedicated worker isolates transport interruption from application threads.
    # Joining it runs Net::HTTP cleanup before a cancellation is reported.
    def cancellable(request)
      worker = Thread.new do
        Thread.current.report_on_exception = false
        transmit(request)
      end
      until worker.join(0.01)
        raise CancelledError if request.cancellation.cancelled?
      end
      raise CancelledError if request.cancellation.cancelled?
      worker.value
    ensure
      worker.kill.join if worker&.alive?
    end
  end
  private_constant :Executor
end
