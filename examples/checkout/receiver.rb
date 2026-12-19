# frozen_string_literal: true

require "avatcado"

# A single-account inbox. Persist each job and its unique account-scoped
# key in a durable transaction before acknowledging real deliveries.
class Receiver
  include Avatcado::Sensitive

  def initialize(secret)
    @secret = secret
    @inbox = {}
    @mutex = Mutex.new
  end

  def call(raw_body, headers)
    event = Avatcado::Webhook.verify(body: raw_body, headers:, secret: @secret)
    if (key = event.event_key)
      @mutex.synchronize { @inbox[key] ||= event }
    end
    204
  rescue Avatcado::WebhookError
    400
  end

  def size = @mutex.synchronize { @inbox.size }
end
