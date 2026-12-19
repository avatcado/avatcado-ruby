# frozen_string_literal: true

module Avatcado
  # Local verification only. The HTTP client and API key are never used.
  module Webhook
    EVENT_TYPES = {
      "test" => TestEvent, "validation.completed" => ValidationCompletedEvent,
      "validation.failed" => ValidationFailedEvent, "batch.completed" => BatchCompletedEvent
    }.freeze
    HEADER = /\Ax-(avatcado|vatly)-(signature|timestamp|event|delivery-id)\z/

    # Verify the exact raw HTTP entity. Test events have no signed business key.
    # Record event_key atomically with the business change, scoped by account.
    def self.verify(body:, headers:, secret:, now: Time.now, tolerance: 300)
      raise ArgumentError unless body.is_a?(String) && body.bytesize <= Decoder::MAX_BYTES
      raise ArgumentError unless secret.is_a?(String) && !secret.strip.empty?
      raise ArgumentError unless now.is_a?(Time) && tolerance.is_a?(Integer) && tolerance.between?(0, 300)

      fields = signed_headers(headers)
      timestamp = fields.fetch("timestamp")
      signature = fields.fetch("signature")
      raise ArgumentError unless timestamp.match?(/\A[1-9]\d{0,11}\z/) && signature.match?(/\Asha256=[a-f0-9]{64}\z/)
      raise ArgumentError if (now.to_i - Integer(timestamp, 10)).abs > tolerance

      raw = body.b.freeze
      digest = OpenSSL::HMAC.hexdigest("SHA256", secret, timestamp.b + ".".b + raw)
      raise ArgumentError unless OpenSSL.fixed_length_secure_compare(digest, signature.delete_prefix("sha256="))

      payload = Decoder.parse(raw)
      kind = payload.fetch("event")
      raise ArgumentError if fields["event"] && fields["event"] != kind
      Decoder.record(EVENT_TYPES.fetch(kind), payload)
    rescue StandardError
      raise WebhookError.new, cause: nil
    end

    # A complete current or legacy header pair is accepted. Conflicting
    # duplicates, partial pairs and multiple values are always rejected.
    def self.signed_headers(headers)
      families = { "avatcado" => {}, "vatly" => {} }
      headers.each do |name, values|
        match = HEADER.match(name.to_s.downcase)
        next unless match
        family = families.fetch(match[1])
        key = match[2]
        raise ArgumentError if family.key?(key)
        value = values.is_a?(Array) && values.size == 1 ? values.first : values
        unless value.is_a?(String) && value.ascii_only? && !value.empty? && !value.include?(",")
          raise ArgumentError
        end
        family[key] = value.dup.freeze
      end
      families.each_value do |family|
        raise ArgumentError unless family.key?("timestamp") == family.key?("signature")
      end
      families.fetch("avatcado").merge(families.fetch("vatly")) do |_key, current, legacy|
        raise ArgumentError unless current == legacy
        current
      end
    end
    private_class_method :signed_headers
  end
end
