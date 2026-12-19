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
