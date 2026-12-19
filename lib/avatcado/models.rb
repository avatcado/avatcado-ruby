# frozen_string_literal: true

module Avatcado
  # The explicit readers remain available while ordinary logging and Rails
  # serialization avoid request identifiers, signatures and customer data.
  module Sensitive
    def inspect = "#<#{self.class.name} redacted>"
    def to_s = inspect
    def as_json(*) = "[redacted]"
    def to_json(*) = '"[redacted]"'
    def pretty_print(printer) = printer.text(inspect)
  end

  # Each declaration defines immutable Ruby readers and the corresponding
  # field requirements for decoding. Optional fields may also be absent.
  module Model
    def self.define(**fields, &block)
      fields.each_value(&:freeze)
      fields.freeze
      Data.define(*fields.keys) do
        include Sensitive
        define_singleton_method(:schema) { fields }
        fields.each do |name, type|
          define_method(:"#{name}?") { public_send(name) } if type == :boolean || type == [:optional, :boolean]
        end
        class_eval(&block) if block
      end
    end
  end
  private_constant :Model

  # A typed success envelope. The HTTP status and rate headers remain separate.
  Response = Data.define(:data, :meta, :status, :rate_limit) do
    include Sensitive
  end

  # Registry company details. An address can be unavailable.
  Company = Model.define(name: :text, address: [:optional, :text])

  # Completed VAT or GST check. Company and consultation number can be absent even for a valid answer.
  VATResult = Model.define(
    valid: :boolean,
    vat_number: :text,
    country_code: :text,
    company: [:nullable, :Company],
    requested_at: :time,
    consultation_number: [:optional, :text]
  )

  # Completed customs registration check.
  EORIResult = Model.define(
    valid: :boolean,
    eori_number: :text,
    country_code: :text,
    company: [:nullable, :Company],
    requested_at: :time
  )

  # Metadata for submissions and webhook management requests.
  RequestInfo = Model.define(request_id: :text)

  # Metadata for tax rate queries. Only list responses supply the count.
  RatesMeta = Model.define(request_id: :text, count: [:optional, :count])

  # Metadata for a direct batch request. Each entry has its own registry provenance.
  BatchMeta = Model.define(
    request_id: :text,
    request_duration_ms: [:optional, :count],
    mode: [:optional, :text]
  )

  # Per-item metadata. Historical callbacks can omit provenance. Older errors repeat the VAT number.
  ItemMeta = Model.define(
    vat_number: [:optional, :text],
    source: [:optional, :text],
    source_status: [:optional, :text],
    cached: [:optional, :boolean],
    stale: [:optional, :boolean],
    cached_at: [:optional, :time]
  )

  # Signed validation job metadata. Failures supply only a job request ID.
  WebhookMeta = Model.define(
    request_id: :text,
    source: [:optional, :text],
    source_status: [:optional, :text],
    cached: [:optional, :boolean],
    stale: [:optional, :boolean],
    cached_at: [:optional, :time]
  )

  # One completed check or one error. A negative validity flag is still a completed check.
  BatchItem = Model.define(
    data: [:optional, :VATResult],
    error: [:optional, :ValidationError],
    meta: :ItemMeta
  ) do
    def success? = !data.nil?
  end

  # Counts for direct or completed batches. Succeeded includes completed negative checks.
  BatchSummary = Model.define(total: :count, succeeded: :count, failed: :count)

  # Ordered results, including duplicates and per-number errors.
  BatchResult = Model.define(results: [:array, :BatchItem], summary: :BatchSummary)

  # Per-item failure. Treat the message and number as sensitive.
  ValidationError = Model.define(code: :text, message: :text, vat_number: [:optional, :text])

  # Acceptance of an asynchronous job. Its request ID matches the signed callback.
  Submission = Model.define(request_id: :text, status: :text, vat_number: :text)

  # One entry rejected before dispatch.
  Rejection = Model.define(vat_number: :text, error: :ValidationError)

  # Acknowledgment of an asynchronous batch. A fully rejected batch has a nil batch ID.
  BatchSubmission = Model.define(
    batch_id: [:nullable, :text],
    status: :text,
    total: :count,
    accepted: :count,
    rejected: [:array, :Rejection]
  )

  # Tax rates in percentage points.
  VATRate = Model.define(
    country_code: :text,
    country_name: :text,
    currency: :text,
    standard_rate: :amount,
    other_rates: [:array, :OtherRate],
    updated_at: :time
  )

  # Additional tax percentage and service-provided classification.
  OtherRate = Model.define(rate: :amount, type: :text)

  # HTTPS receiver configuration. The signing secret must remain server side.
  WebhookConfig = Model.define(url: :text, signing_secret: :text, enabled: :boolean, created_at: :time)

  # Confirmation that webhook configuration was removed.
  Deletion = Model.define(deleted: :boolean)

  # Receiver outcome. HTTP success from the API can accompany a failed delivery.
  DeliveryOutcome = Model.define(success: :boolean, status_code: [:nullable, :count], duration_ms: :count)

  # One recorded receiver attempt.
  Delivery = Model.define(
    id: :text,
    event_type: :text,
    url: :text,
    success: :boolean,
    response_status: [:nullable, :count],
    duration_ms: [:nullable, :count],
    attempt_number: :count,
    created_at: :time
  )

  # A page of recorded deliveries.
  DeliveryPage = Model.define(deliveries: [:array, :Delivery], has_more: :boolean) do
    def next_cursor = has_more? ? deliveries.last&.id : nil
  end

  # Full evidence for one attempt. Treat payload, headers and receiver text as sensitive.
  DeliveryDetail = Model.define(
    id: :text,
    event_type: :text,
    url: :text,
    success: :boolean,
    response_status: [:nullable, :count],
    duration_ms: [:nullable, :count],
    attempt_number: :count,
    created_at: :time,
    request_payload: :json,
    request_headers: :headers,
    response_body: [:nullable, :text]
  )

  # Synthetic receiver test data.
  TestMessage = Model.define(message: :text)

  # The submitted number and optional requester for a failed job.
  FailedValidation = Model.define(vat_number: :text, requester_vat_number: [:optional, :text])

  # All accepted entries of an asynchronous batch, excluding inline rejections.
  BatchCompletion = Model.define(batch_id: :text, results: [:array, :BatchItem], summary: :BatchSummary)

  # A signed receiver test with no validation job.
  TestEvent = Model.define(event: :text, data: :TestMessage, created_at: :time) do
    def event_key = nil
  end

  # A signed completed validation. Check data.valid? for the registry answer.
  ValidationCompletedEvent = Model.define(
    event: :text,
    data: :VATResult,
    meta: :WebhookMeta,
    created_at: :time
  ) do
    def event_key = "validation:#{meta.request_id}"
  end

  # A signed failure to obtain an answer.
  ValidationFailedEvent = Model.define(
    event: :text,
    data: :FailedValidation,
    error: :ValidationError,
    meta: :WebhookMeta,
    created_at: :time
  ) do
    def event_key = "validation:#{meta.request_id}"
  end

  # Signed results of an accepted batch.
  BatchCompletedEvent = Model.define(event: :text, data: :BatchCompletion, created_at: :time) do
    def event_key = "batch:#{data.batch_id}"
  end

  # A field that failed API validation. Its message may repeat input.
  FieldError = Model.define(field: :text, message: :text)

  # Registry provenance for one VAT request. Mode is test for synthetic answers.
  VATMeta = Model.define(
    request_id: :text,
    request_duration_ms: [:optional, :count],
    mode: [:optional, :text],
    source: :text,
    source_status: :text,
    cached: :boolean,
    stale: :boolean,
    cached_at: [:optional, :time]
  )

  # Registry provenance for one EORI request. Mode is test for synthetic answers.
  EORIMeta = Model.define(
    request_id: :text,
    request_duration_ms: [:optional, :count],
    mode: [:optional, :text],
    source: :text,
    source_status: :text,
    cached: :boolean,
    stale: :boolean,
    cached_at: [:optional, :time]
  )

  # Structured API error details. Treat the message and supplied numbers as private.
  Problem = Model.define(
    code: :text,
    message: [:optional, :text],
    docs_url: [:optional, :text],
    vat_number: [:optional, :text],
    requester_vat_number: [:optional, :text],
    eori_number: [:optional, :text],
    plan: [:optional, :text],
    limit: [:optional, :count],
    resets_at: [:optional, :time],
    upgrade_url: [:optional, :text],
    details: [:optional, [:array, :FieldError]]
  )

  # Parsed quota, burst and waiting headers. Missing values are nil.
  RateLimit = Model.define(
    limit: [:optional, :count],
    remaining: [:optional, :count],
    reset: [:optional, :time],
    burst_limit: [:optional, :count],
    burst_remaining: [:optional, :count],
    retry_after: [:optional, :amount]
  )

  # Redacted operation timing. Request IDs are for private correlation.
  Attempt = Model.define(
    method: :text,
    path: :text,
    request_id: :text,
    number: :count,
    status: [:optional, :count],
    elapsed: :amount,
    code: [:optional, :text],
    will_retry: :boolean
  )
end
