# frozen_string_literal: true

module Avatcado
  module Decoder
    extend self

    UUID = /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/i
    MAX_BYTES = 16 * 1024 * 1024
    ERROR_CLASSES = {
      400 => InvalidRequestError, 401 => AuthenticationError, 403 => PermissionError, 404 => NotFoundError,
      422 => InvalidRequestError, 429 => RateLimitError, 502 => UnavailableError, 503 => UnavailableError,
      504 => UnavailableError
    }.freeze

    def parse(body)
      raise ArgumentError unless body.is_a?(String) && body.bytesize <= MAX_BYTES
      text = body.dup.force_encoding(Encoding::UTF_8)
      raise ArgumentError unless text.valid_encoding?
      # Some bundled JSON versions collapse keys before calling a custom
      # Hash. Others have an unsafe duplicate-key error path (CVE-2026-33210).
      # Parse silently and reject any lost members before using the result.
      result = JSON.parse(text, allow_duplicate_key: true, allow_comments: false, max_nesting: 64)
      raise ArgumentError unless result.is_a?(Hash) && member_count(result) == wire_member_count(text)
      result
    end

    def member_count(value)
      case value
      when Hash
        # Older JSON parsers can decode an unpaired surrogate to invalid
        # UTF-8 even though the original escaped bytes were valid.
        value.sum do |key, child|
          raise ArgumentError unless key.valid_encoding?
          1 + member_count(child)
        end
      when Array then value.sum { |child| member_count(child) }
      when String
        raise ArgumentError unless value.valid_encoding?
        0
      else 0
      end
    end

    # Each JSON member has one colon outside a quoted string. Escapes consume
    # the next character. Reject nonstandard comments outside strings.
    def wire_member_count(text)
      count = 0
      quoted = false
      text.scan(%r{\\.|["/:]}m) do |token|
        if token == '"'
          quoted = !quoted
        elsif !quoted
          raise ArgumentError unless token == ":"
          count += 1
        end
      end
      raise ArgumentError if quoted
      count
    end
    private :member_count, :wire_member_count

    def freeze_json(value)
      case value
      when Hash
        value.each_value { |item| freeze_json(item) }
      when Array
        value.each { |item| freeze_json(item) }
      end
      value.freeze
    end

    def convert(type, value)
      case type
      when Array
        kind, element = type
        if kind == :array
          raise ArgumentError unless value.is_a?(Array)
          return value.map { |item| convert(element, item) }.freeze
        end
        return nil if value.nil?
        convert(element, value)
      when :text
        raise ArgumentError unless value.is_a?(String)
        value.freeze
      when :boolean
        raise ArgumentError unless value == true || value == false
        value
      when :count
        raise ArgumentError unless value.is_a?(Integer) && value >= 0
        value
      when :amount
        raise ArgumentError unless value.is_a?(Numeric) && value.finite?
        value
      when :time
        raise ArgumentError unless value.is_a?(String) && value.match?(/(?:Z|[+-]\d\d:\d\d)\z/)
        at = Time.iso8601(value)
        raise ArgumentError unless at.strftime("%Y-%m-%d") == value[0, 10]
        at.freeze
      when :json, :headers
        raise ArgumentError unless value.is_a?(Hash)
        raise ArgumentError if type == :headers && !value.values.all?(String)
        freeze_json(value)
      else
        # The schema names are internal constants, never supplied by a response.
        record(Avatcado.const_get(type, false), value)
      end
    end

    def record(model, raw)
      raise ArgumentError unless raw.is_a?(Hash)
      fields = model.schema.to_h do |name, type|
        optional = type.is_a?(Array) && type.first == :optional
        value = optional ? raw[name.to_s] : raw.fetch(name.to_s)
        [name, convert(type, value)]
      end
      validate(model.new(**fields))
    end

    # Metadata from older signed events remains optional. A direct registry
    # answer must identify its source and distinguish fresh from cached data.
    def provenance!(meta)
      raise ArgumentError if meta.source.to_s.strip.empty? || meta.cached.nil? || meta.stale.nil?
      raise ArgumentError if meta.cached? != !meta.cached_at.nil? || (meta.stale? && !meta.cached?)
      consistent = case meta.source_status
                   when "live" then !meta.cached?
                   when "cached" then meta.cached? && !meta.stale?
                   when "unavailable" then meta.cached?
                   when "fallback" then !meta.is_a?(EORIMeta) && !meta.cached?
                   when "degraded" then !meta.is_a?(EORIMeta) && meta.cached?
                   end
      raise ArgumentError unless consistent
    end

    def receiver!(url)
      uri = URI.parse(url)
      unless uri.is_a?(URI::HTTPS) && !uri.hostname.to_s.empty? && !uri.userinfo && !uri.fragment
        raise ArgumentError
      end
    rescue URI::Error
      raise ArgumentError, "Invalid receiver", cause: nil
    end

    def validate(value)
      if value.respond_to?(:request_id)
        raise ArgumentError if value.request_id.strip.empty?
      end
      raise ArgumentError if value.respond_to?(:mode) && value.mode && value.mode != "test"
      case value
      when VATMeta, EORIMeta
        provenance!(value)
      when VATResult, EORIResult
        raise ArgumentError unless value.country_code.match?(/\A[A-Z]{2}\z/i)
        raise ArgumentError if (value.is_a?(VATResult) ? value.vat_number : value.eori_number).strip.empty?
      when BatchItem
        raise ArgumentError if value.data.nil? == value.error.nil?
        if value.error
          number = value.error.vat_number || value.meta.vat_number
          raise ArgumentError if number.nil? || number.empty?
          value = value.with(error: value.error.with(vat_number: number))
        end
      when BatchResult, BatchCompletion
        failed = value.results.count { |item| item.error }
        summary = value.summary
        raise ArgumentError unless summary.total.positive? && value.results.size == summary.total && failed == summary.failed &&
                                   summary.succeeded == summary.total - failed
        if value.is_a?(BatchCompletion)
          raise ArgumentError unless UUID.match?(value.batch_id)
        else
          value.results.each do |item|
            provenance!(item.meta) if item.data
          end
        end
      when Submission
        raise ArgumentError unless value.status == "pending" && UUID.match?(value.request_id)
      when BatchSubmission
        raise ArgumentError unless value.total.positive? && value.total == value.accepted + value.rejected.size
        if value.accepted.zero?
          raise ArgumentError unless value.batch_id.nil? && value.status == "completed"
        else
          raise ArgumentError unless UUID.match?(value.batch_id) && value.status == "pending"
        end
      when WebhookConfig
        receiver!(value.url)
        raise ArgumentError if value.signing_secret.strip.empty?
      when Deletion
        raise ArgumentError unless value.deleted?
      when DeliveryOutcome
        raise ArgumentError if value.status_code && !value.status_code.between?(100, 599)
      when Delivery, DeliveryDetail
        receiver!(value.url)
        raise ArgumentError unless UUID.match?(value.id) && value.attempt_number.positive? && !value.event_type.strip.empty?
        raise ArgumentError if value.response_status && !value.response_status.between?(100, 599)
      when TestMessage
        raise ArgumentError if value.message.strip.empty?
      when FailedValidation
        raise ArgumentError if value.vat_number.strip.empty?
      when DeliveryPage
        raise ArgumentError if value.has_more? && value.deliveries.empty?
      when ValidationCompletedEvent, ValidationFailedEvent
        raise ArgumentError unless UUID.match?(value.meta.request_id)
      when ValidationError
        raise ArgumentError if value.code.empty?
      end
      value
    end

    def response(reply, data_type, meta_type, expected:, request_id:, read:, batch_size: nil)
      limit = rate_limit(reply.headers)
      status = reply.status
      unless status.between?(200, 299)
        raise failure(reply, limit, request_id, read), cause: nil
      end
      raise ArgumentError unless status == expected
      raw = parse(reply.body)
      raise ArgumentError if raw.key?("error")
      data = convert(data_type, raw.fetch("data"))
      meta = record(meta_type, raw.fetch("meta"))
      raise ArgumentError if data.is_a?(Array) && data.length != meta.count
      if batch_size
        total = data.is_a?(BatchSubmission) ? data.total : data.summary.total
        raise ArgumentError unless total == batch_size
      end
      Response.new(data:, meta:, status:, rate_limit: limit)
    rescue ArgumentError, KeyError, TypeError, RangeError, JSON::ParserError
      raise InvalidResponseError.new(status:, rate_limit: limit, request_id:), cause: nil
    end

    def unambiguous?(object, *names)
      names.all? { |name| object.key?(name) && object.each_key.one? { |key| key.casecmp?(name) } }
    end
    private :unambiguous?

    def failure(reply, rate_limit, request_id, read)
      status = reply.status
      problem = nil
      validation_id = nil
      burst = false
      begin
        body = parse(reply.body)
        fields = body.fetch("error")
        problem = record(Problem, fields)
        raise ArgumentError unless problem.code.match?(/\A(?!(?:avat|vtly|whsec)_)[a-z][a-z0-9_]{0,79}\z/)
        docs = "https://docs.avatcado.com/errors/#{problem.code}"
        upgrade = %w[https://www.avatcado.com/dashboard/billing https://avatcado.com/dashboard/billing]
        problem = problem.with(docs_url: problem.docs_url == docs ? problem.docs_url : nil,
                               upgrade_url: upgrade.include?(problem.upgrade_url) ? problem.upgrade_url : nil)
        meta = body.fetch("meta", {})
        raise ArgumentError unless meta.is_a?(Hash)
        id = meta["request_id"]
        request_id = id.freeze if id.is_a?(String) && !id.empty?
        validation_id = meta["validation_id"].freeze if meta["validation_id"].is_a?(String)
        burst = status == 429 && problem.code == "burst_limit_exceeded" && !problem.message.to_s.strip.empty? &&
                id.is_a?(String) && !id.strip.empty? && body.keys.none? { |key| key.casecmp?("data") } &&
                unambiguous?(body, "error", "meta") && unambiguous?(fields, "code", "message") &&
                unambiguous?(meta, "request_id")
      rescue ArgumentError, KeyError, TypeError, RangeError, JSON::ParserError
        problem = record(Problem, { "code" => "invalid_response" })
      end
      delays = reply.headers.keys.count { |key| key.casecmp?("retry-after") }
      wait_known = delays.zero? || (delays == 1 && !rate_limit.retry_after.nil?)
      retryable = wait_known && (burst || (read && [502, 503, 504].include?(status)))
      ERROR_CLASSES.fetch(status, APIError).new(problem:, request_id:, validation_id:, rate_limit:, retryable:, status:)
    end

    def rate_limit(headers)
      values = headers.transform_keys(&:downcase)
      count = ->(name) { Integer(values[name], 10) if values[name]&.match?(/\A\d+\z/) }
      at = begin
        convert(:time, values["x-ratelimit-reset"])
      rescue ArgumentError, RangeError
        nil
      end
      delay = count.call("retry-after")
      if !delay && values["retry-after"]
        begin
          delay = [Time.httpdate(values["retry-after"]) - Time.now, 0].max
        rescue ArgumentError
          delay = nil
        end
      end
      RateLimit.new(limit: count.call("x-ratelimit-limit"), remaining: count.call("x-ratelimit-remaining"),
                    reset: at, burst_limit: count.call("x-burst-limit"), burst_remaining: count.call("x-burst-remaining"),
                    retry_after: delay)
    end
  end
  private_constant :Decoder
end
