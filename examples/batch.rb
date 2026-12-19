# frozen_string_literal: true

require "avatcado/testing"

numbers = %w[DE000000000 DE999999999]
Avatcado::Testing.mock do |mock|
  items = [
    { data: { valid: false, vat_number: numbers.first, company: nil, country_code: "DE", requested_at: "2026-01-15T12:00:00Z" },
      meta: { source: "test", source_status: "live", cached: false, stale: false } },
    { error: { code: "upstream_unavailable", message: "Unavailable", vat_number: numbers.last },
      meta: { vat_number: numbers.last } }
  ]
  mock.respond(method: "POST", path: "/v1/validate/batch",
               request_body: { vat_numbers: numbers, cache: false },
               body: { data: { results: items, summary: { total: 2, succeeded: 1, failed: 1 } },
                       meta: { request_id: "offline" } })
  result = mock.client.vat.validate_batch(vat_numbers: numbers, cache: false)
  result.data.results.each_with_index do |item, index|
    if item.success?
      puts "Item #{index + 1} valid #{item.data.valid?}"
    else
      puts "Item #{index + 1} needs review"
    end
  end
end
