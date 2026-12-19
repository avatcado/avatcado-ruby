# Avatcado for Ruby

<img src="https://www.avatcado.com/logo-512.png" width="64" height="64" alt="" />

[![CI](https://github.com/avatcado/avatcado-ruby/actions/workflows/ci.yml/badge.svg)](https://github.com/avatcado/avatcado-ruby/actions/workflows/ci.yml)
[![Ruby 3.3+](https://img.shields.io/badge/Ruby-3.3%2B-CC342D)](https://www.ruby-lang.org/)
[![License](https://img.shields.io/badge/license-MIT-green)](LICENSE)

Check VAT, GST and EORI registrations, look up tax rates and process signed callbacks. The gem uses Ruby's standard library and ships [RBS signatures](sig/avatcado.rbs). Each client has its own credentials, transport and retry settings.

## Start offline

With Ruby 3.3 or newer, run the [checkout application](examples/checkout/app.rb) from a source checkout. It needs no credentials or network connection.

```sh
ruby -Ilib examples/checkout/app.rb
ruby -Ilib examples/checkout/app.rb invalid outage
ruby -Ilib examples/batch.rb
```

| Scenario | Application decision |
| --- | --- |
| Positive test answer | Simulated valid |
| Negative test answer | Simulated invalid |
| Malformed VAT number | Correct format |
| Registry outage | Retry later |
| Stale cache | Review |

Keep simulated answers out of live customer records. This example uses canonical VAT numbers and sends a mismatched reply for review. Only a matching, fresh registry answer can produce `Verified` or `Unregistered`.

## Install

Add `gem "avatcado", "~> 0.1.0"` to your Gemfile and run `bundle install`, or install the gem directly.

```sh
gem install avatcado --version 0.1.0
```

## Make your first test request

[Create a test key](https://www.avatcado.com/sign-up) and set `AVATCADO_TEST_KEY` on your server. Save this [tested example](examples/first_request.rb) as `check.rb` and run `ruby check.rb`. Expect `true test`.

```ruby
# frozen_string_literal: true

require "avatcado"

def first_request(key, transport: Avatcado::HTTP::Transport.new)
  unless key.start_with?("avat_test_") && key != "avat_test_"
    raise ArgumentError, "Set AVATCADO_TEST_KEY to a test key"
  end
  client = Avatcado::Client.new(api_key: key, transport:, timeout: 5)
  result = client.vat.validate(vat_number: "DE111111111")
  puts "#{result.data.valid?} #{result.meta.mode}"
rescue Avatcado::UnavailableError, Avatcado::TimeoutError, Avatcado::NetworkError
  warn "Try the lookup again later"
  false
end

if $PROGRAM_NAME == __FILE__
  exit 1 if first_request(ENV.fetch("AVATCADO_TEST_KEY")) == false
end
```

Test keys return synthetic answers. Keep these separate from live customer records. Inject a server-side key into `Avatcado::Client.new(api_key: key)` and reuse the client. The gem never reads environment variables or global credentials.

## Pick an operation

A successful response has `data`, `meta`, `status` and `rate_limit` readers. Every operation accepts optional `request_id:` and `cancellation:` keywords.

| Client call | Result and handling |
| --- | --- |
| `client.vat.validate(vat_number: number)` | VAT or GST lookup. Inspect `data.valid?`. |
| `client.vat.validate_batch(vat_numbers: numbers)` | Up to 50 entries. Results preserve order and duplicates. |
| `client.vat.submit(vat_number: number)` | Save `data.request_id` for the signed callback. |
| `client.vat.submit_batch(vat_numbers: numbers)` | Up to 200 on Pro or 1,000 on Business. Inspect `data.rejected` immediately. |
| `client.eori.validate(eori_number: number)` | EU or UK customs lookup. Use `cache: false` to request a fresh check. |
| `client.rates.list` | Array of countries with standard and additional rates in percentage points. |
| `client.rates.get(country_code: "NL")` | Rates for one country. |
| `client.webhooks.get_config` | Sensitive receiver settings including its signing secret. |
| `client.webhooks.set_config(url: receiver, enabled: true)` | Configure an HTTPS URL. Omitting `enabled:` turns delivery on. |
| `client.webhooks.delete_config` | Remove the receiver. |
| `client.webhooks.test` | Send a test event. Confirm `data.success?`. |
| `client.webhooks.list_deliveries(limit: 25, status: "failed")` | Filter by `"failed"` or `"success"`. Pass `cursor: page.data.next_cursor` when available. The maximum limit is 50. |
| `client.webhooks.get_delivery(id: id)` | Sensitive headers, payload and receiver response. |
| `client.webhooks.replay_delivery(id: id)` | Send a recorded payload to the current receiver. Inspect `data.success?`. |

### Interpret a validation

VAT methods accept `requester_vat_number:`, `cache:` and `fallback:`. An omitted or nil flag leaves the server default intact. A requester normally disables both cache and fallback. Pass `true` or `false` to override either independently.

Check `meta.source`, `meta.source_status`, `meta.cached?` and `meta.stale?` before relying on an answer. A fallback can come from a national register. A fresh VIES consultation needs a live VIES answer with no stale or cached flag. Both `data.company` and `data.consultation_number` can be nil for a valid registration. Direct answers require consistent source and cache information. Unknown registry names remain available. Contradictory provenance or a batch that does not account for every input raises `Avatcado::InvalidResponseError`.

For local input checks, `Avatcado::Format.vat(number)` and `Avatcado::Format.eori(number)` return `:recognized`, `:malformed` or `:unsupported` without network access. Recognition only establishes syntax. The VAT helper also checks Swiss, Norwegian and Australian check digits. Local and remote operations accept pasted identifiers containing nonbreaking spaces.

In a [mixed batch](examples/batch.rb), inspect `item.success?` and then `item.data.valid?` or `item.error`. A completed negative registration counts toward `summary.succeeded`. Queued validation requires a paid live account with an enabled HTTPS receiver. A fully rejected batch has a nil `batch_id` and sends no event. The HTTP correlation ID in `meta.request_id` is separate from signed job identifiers.

### Handle failures

| Result or exception under `Avatcado` | Application response |
| --- | --- |
| `result.data.valid? == false` | Handle a completed negative answer. |
| `InvalidRequestError` | For `invalid_vat_format` or `invalid_eori_format`, request corrected input. |
| `UnavailableError` | Defer the decision or retry a safe lookup. |
| `RateLimitError` | Check `code`, `rate_limit.retry_after` and `problem.resets_at`. |
| `AuthenticationError`, `PermissionError`, `NotFoundError` | Check server credentials, plan and resource ownership. |
| `CancelledError`, `TimeoutError`, `NetworkError`, `InvalidResponseError` | Preserve an unresolved outcome. |
| `WebhookError` | Reject the event without processing its contents. |

Rescue `Avatcado::APIError` for HTTP errors or `Avatcado::Error` for any SDK failure. Invalid local arguments raise `ArgumentError`. HTTP errors expose `status`, `code`, `request_id`, `validation_id`, `retryable?`, `problem` and `rate_limit`. Treat messages, company details, delivery evidence and identifiers as private. Default formatting and JSON output redact SDK records. Read explicitly selected fields when producing your own output.

### Configure reliability

| Client keyword | Default and behavior |
| --- | --- |
| `timeout:` | Ten seconds per HTTP exchange. |
| `total_timeout:` | Thirty seconds across attempts and waiting. |
| `retries:` | Zero extra attempts by default. Choose up to ten. |
| `max_retry_delay:` | Five seconds. Longer required waits suppress a retry. |
| `transport:` | The default `HTTP::Transport` uses Net::HTTP without redirects or independent retries. |
| `on_attempt:` | Optional callable receiving duration, status, safe operation template and retry decision. |
| `base_url:` | Defaults to `https://api.avatcado.com`. The only other accepted target is explicit HTTP loopback at `127.0.0.1` with a port. Use synthetic data there. |

Create `token = Avatcado::Cancellation.new` and pass `cancellation: token` to any operation. Calling `token.cancel` from another thread stops an in-flight call or retry wait. Token-bound calls run the transport on a dedicated worker. Injected transports must be thread-safe, release resources on interruption and honor the supplied timeout. Implement `call(request)` to return an `Avatcado::HTTP::Response`. Never log authenticated requests or retry them inside an adapter.

Safe reads can repeat after network errors, attempt timeouts or HTTP 502, 503 and 504. Only a structured HTTP 429 `burst_limit_exceeded` refusal allows a write to repeat. The client respects `Retry-After` and otherwise uses exponential backoff with jitter. Ambiguous or malformed delay headers suppress retries. A broken response body cannot make a known authentication or quota rejection retryable. A lost response to a submission, test or replay can mean the server acted. Reconcile such failures before sending again.

Use a short opaque `request_id:` for private correlation. Generated IDs stay stable across attempts. Keep customer identifiers out of trace fields and metric labels.

## Verify signed webhooks

Pass the original HTTP body and multi-value header hash to `Avatcado::Webhook.verify(body: raw, headers: headers, secret: secret)`. Preserve duplicate headers for rejection. The SDK checks the timestamp and HMAC-SHA256 signature before parsing JSON. The default window is five minutes in either direction. A fixed `now:` and integer `tolerance:` from zero to 300 seconds support deterministic testing.

Handle `TestEvent`, `ValidationCompletedEvent`, `ValidationFailedEvent` and `BatchCompletedEvent` separately. `event.event_key` uses the signed validation or batch identifier. Test events have no key. Unsigned delivery IDs can change on replay. The [receiver example](examples/checkout/receiver.rb) deduplicates jobs in memory. Persist each job and account-scoped key in a durable transaction before acknowledging real deliveries.

## Test your application offline

Require `"avatcado/testing"` and use `Avatcado::Testing.mock` with a block. Queue VAT and EORI outcomes with `mock.vat(number, :invalid)` or `mock.eori(number, :unavailable)`. Inject `mock.client`. The block checks missed and unexpected requests automatically. Use `mock.respond` for precise JSON and header checks, `mock.fail` for network errors and `Avatcado::Testing.sign_webhook` for synthetic callbacks. See [executable examples](tests/testing_test.rb).

## Compatibility

Ruby 3.3 and newer are supported. Rails users can use the plain client directly. The optional Rails integration has a separate release cycle. The first release has no earlier registry baseline.

Patch releases preserve existing signatures. Additive features use minor releases. Breaking changes require migration notes and a minor release before 1.0 or a major release after 1.0. Deprecations include a replacement and remain available through at least one later minor release before removal at a breaking boundary.

Maintained by Remco de Jongh. See the [MIT license](LICENSE), [changelog](CHANGELOG.md), [contribution guide](CONTRIBUTING.md) and [security policy](SECURITY.md).
