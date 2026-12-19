# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
require "open3"
require "optparse"
require "rbconfig"
require "rubygems/package"
require "tmpdir"
require "zlib"
require_relative "../lib/avatcado/version"

module PackageCheck
  extend self
  ROOT = File.expand_path("..", __dir__)
  NAME = "avatcado"
  VERSION = Avatcado::VERSION
  FILENAME = "#{NAME}-#{VERSION}.gem"
  RUBY = RbConfig.ruby
  CORE_TESTS = %w[
    ClientTest#test_ambiguous_side_effects_do_not_repeat
    ClientTest#test_argument_validation
    ClientTest#test_bad_configuration_never_dispatches
    ClientTest#test_confirmed_burst_refusal_can_retry
    ClientTest#test_deadlines_and_active_cancellation
    ClientTest#test_keyword_flags_and_opaque_correlation
    ClientTest#test_malformed_success_cannot_masquerade_as_unregistered
    ClientTest#test_read_retry_headers_and_cancellation_during_wait
    ClientTest#test_safe_error_fields_and_traces
    ClientTest#test_shared_client
    ContractTest#test_gateway_rejects_missing_or_unsuitable_targets
    ExamplesTest#test_checkout
    ExamplesTest#test_first_request_requires_test_key_and_validates_once
    ExamplesTest#test_receiver_handles_repeated_events_concurrently
    FormatTest#test_eori_is_distinct_from_vat
    FormatTest#test_vat_and_gst_are_local_syntax_checks
    ReliabilityTest#test_supported_copy_and_paste_separators_work_remotely
    ReliabilityTest#test_duplicate_json_members_never_settle_a_registration_or_authorize_a_retry
    ReliabilityTest#test_ambiguous_burst_fields_never_repeat_submissions
    ReliabilityTest#test_invalid_unicode_or_json_never_authorizes_a_retry
    ReliabilityTest#test_corrupt_gzip_preserves_terminal_status_without_retry
    ReliabilityTest#test_json_syntax_inside_strings_and_distinct_objects_is_data
    ReliabilityTest#test_incomplete_batch_cannot_shift_input_rows
    ReliabilityTest#test_invalid_source_metadata_never_confirms_registration
    ReliabilityTest#test_webhook_management_requires_complete_evidence
    ReliabilityTest#test_invalid_delays_and_ambiguous_envelopes_never_repeat_submissions
    ReliabilityTest#test_incomplete_http_frames_never_authorize_another_write
    ReliabilityTest#test_complete_http_frame_preserves_an_explicit_burst_refusal
    ReliabilityTest#test_missing_chunk_trailer_keeps_known_authentication_status
    ReliabilityTest#test_attempt_deadline_keeps_a_known_terminal_response
    ReliabilityTest#test_read_timeout_discards_a_complete_looking_refusal
    ReliabilityTest#test_interrupted_terminal_http_status_stops_and_closes_session
    ReliabilityTest#test_total_deadline_and_cancellation_include_decoding
    ReliabilityTest#test_empty_signed_test_payload_is_rejected
    TestingTest#test_block_checks_all_expectations
    TestingTest#test_exact_json_and_failure_queue
    TestingTest#test_failures_are_distinct
    TestingTest#test_missing_or_unexpected_requests_fail_without_leaking_inputs
    TestingTest#test_signing_helper
    WebhookTest#test_authenticates_the_raw_bytes_before_parsing
    WebhookTest#test_clock_boundaries
    WebhookTest#test_mixed_legacy_headers_and_duplicates
  ].freeze

  def release_version?(version)
    version.is_a?(String) && version.match?(/\A(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\z/)
  end

  def required_tests
    root = JSON.parse(File.read(File.join(ROOT, "tests/fixtures/contract-v1.json")))
    cases = root.fetch("cases")
    unless root["version"] == 1 && cases.size == 53 && cases.map { |c| c.fetch("id") }.uniq.size == 53 &&
           cases.map { |c| c.fetch("operation") }.uniq.size == 14 && cases.sum { |c| c.fetch("callbacks", []).size } == 5
      raise "Incomplete contract"
    end
    CORE_TESTS + cases.map { |c| "ContractTest#test_contract_#{c.fetch("id").tr("-", "_")}" }
  end

  def check_tests(report)
    passed = report.scan(/^(\w+#test_\w+) = [\d.]+ s = \.$/).flatten
    summary = report.match(/^(\d+) runs, (\d+) assertions, 0 failures, 0 errors, 0 skips$/)
    unless summary && summary[1].to_i == passed.size && (required_tests - passed).empty? && summary[2].to_i >= 800
      raise "Missing, failed or skipped Ruby tests"
    end
    summary[0]
  end

  def check_archive(file)
    raise "Missing gem" unless File.file?(file) && !File.symlink?(file)
    package = Gem::Package.new(file)
    package.verify
    spec = package.spec
    unless spec.name == NAME && spec.version.to_s == VERSION && release_version?(VERSION) &&
           spec.runtime_dependencies.empty? && spec.authors == ["Remco de Jongh"] && spec.license == "MIT"
      raise "Unexpected gem metadata"
    end
    expected = Dir.chdir(ROOT) do
      Dir["lib/**/*.rb", "sig/**/*.rbs"] + %w[LICENSE README.md SECURITY.md CHANGELOG.md]
    end
    unless expected.sort == package.contents.sort &&
           %w[lib/avatcado.rb lib/avatcado/testing.rb lib/avatcado/webhook.rb sig/avatcado.rbs].all? { |s| expected.include?(s) }
      raise "Incorrect gem contents"
    end
    Dir.mktmpdir("avatcado-content-") do |dir|
      package.extract_files(dir)
      expected.each do |path|
        source = File.join(ROOT, path)
        installed = File.join(dir, path)
        unless !File.symlink?(source) && !File.symlink?(installed) && File.binread(source) == File.binread(installed)
          raise "Gem content differs from checked source"
        end
      end
    end
    true
  rescue Gem::Package::Error, EOFError, Zlib::Error
    raise "Unreadable gem"
  end

  def run(env, directory, *arguments)
    output, errors, status = Open3.capture3(env, *arguments, chdir: directory, unsetenv_others: true)
    raise "Command failed\n#{errors}\n#{output}" unless status.success?
    output
  end

  def verify_install(artifact, dir, env)
    home = File.join(dir, "gems")
    clean = env.merge("GEM_HOME" => home, "GEM_PATH" => home)
    run(clean, dir, RUBY, "-S", "gem", "install", "--norc", "--local", "--no-document", artifact)
    %w[tests scripts examples].each { |name| FileUtils.cp_r(File.join(ROOT, name), dir) }
    guard = <<~'RUBY'
      require "avatcado/testing"
      spec = Gem.loaded_specs.fetch("avatcado")
      expected = File.join(ENV.fetch("GEM_HOME"), "gems", "avatcado-#{Avatcado::VERSION}")
      abort "Wrong gem location" unless File.realpath(spec.full_gem_path) == File.realpath(expected)
      abort "Unexpected Rails dependency" if defined?(Rails)
      abort "Wrong gem version" unless spec.version.to_s == Avatcado::VERSION
    RUBY
    run(clean, dir, RUBY, "-e", guard)
    checkout = run(clean, dir, RUBY, "examples/checkout/app.rb")
    batch = run(clean, dir, RUBY, "examples/batch.rb")
    raise "Checkout example failed" unless checkout.lines.size == 5 && checkout.include?("Retry later")
    raise "Batch example failed" unless batch.lines.map(&:chomp) == ["Item 1 valid false", "Item 2 needs review"]
    _, error, status = Open3.capture3(clean, RUBY, "scripts/gateway.rb", "tests/fixtures/contract-v1.json",
                                     chdir: dir, unsetenv_others: true)
    raise "Gateway accepted a missing target" unless status.exitstatus == 1 && error.strip == "Ruby gateway checks failed"

    tests = clean.merge("GEM_PATH" => ([home] + Gem.path).join(File::PATH_SEPARATOR), "AVATCADO_TEST_INSTALLED" => VERSION)
    puts "Installed package", check_tests(run(tests, dir, RUBY, "scripts/test.rb", "--verbose"))
    if ENV["RAILS_VERSION"]
      raise "Set RAILS_VERSION to an exact stable release" unless ENV["RAILS_VERSION"].match?(/\A\d+\.\d+\.\d+(?:\.\d+)?\z/)
      puts run(tests.merge("RAILS_VERSION" => ENV.fetch("RAILS_VERSION")), dir, RUBY, "scripts/rails_consumer.rb")
    end
  end

  def verify(output)
    raise "Expected stable version" unless release_version?(VERSION)
    Dir.mktmpdir("avatcado-ruby-") do |dir|
      env = ENV.to_h.slice("PATH", "TMPDIR", "LANG", "GEM_HOME", "GEM_PATH")
      env.merge!("HOME" => dir, "SOURCE_DATE_EPOCH" => "1768478400", "MT_NO_PLUGINS" => "1")
      puts "Source", check_tests(run(env, ROOT, RUBY, "-Ilib", "scripts/test.rb", "--verbose"))
      run(env, ROOT, "rbs", "-I", "sig", "validate")
      artifact = File.join(dir, FILENAME)
      run(env, ROOT, RUBY, "-S", "gem", "build", "--norc", "--strict", "avatcado.gemspec", "--output", artifact)
      check_archive(artifact)
      verify_install(artifact, dir, env)
      check_archive(artifact)
      if output
        raise "Choose a new output directory" if File.exist?(output) || File.symlink?(output)
        FileUtils.mkdir_p(output)
        FileUtils.cp(artifact, File.join(output, FILENAME))
      end
      puts "#{FILENAME} #{Digest::SHA256.file(artifact).hexdigest}"
    end
  end
end

if $PROGRAM_NAME == __FILE__
  output = nil
  OptionParser.new { |opts| opts.on("--out DIRECTORY") { |value| output = value } }.parse!
  raise ArgumentError unless ARGV.empty?
  PackageCheck.verify(output)
end
