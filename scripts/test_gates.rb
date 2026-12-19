# frozen_string_literal: true

gem "minitest", "5.27.0"
require "minitest/autorun"
require_relative "verify_package"

class GateTest < Minitest::Test
  def test_incomplete_or_skipped_suite
    complete = PackageCheck.required_tests.map { |name| "#{name} = 0.01 s = ." }.join("\n")
    report = complete + "\n#{PackageCheck.required_tests.size} runs, 873 assertions, 0 failures, 0 errors, 0 skips\n"
    assert PackageCheck.check_tests(report)
    %w[
      ExamplesTest#test_checkout_matches_the_answer_to_the_requested_registration
      ExamplesTest#test_one_simulation_marker_is_enough_to_keep_an_answer_out_of_live_records
    ].each do |name|
      assert_raises(RuntimeError) { PackageCheck.check_tests(report.sub(name, "MissingTest#test_case")) }
    end
    PackageCheck.required_tests.grep(/\AReliabilityTest#/).each do |name|
      assert_raises(RuntimeError) { PackageCheck.check_tests(report.sub(name, "MissingTest#test_case")) }
    end
    assert_raises(RuntimeError) { PackageCheck.check_tests(report.sub("0 skips", "1 skips")) }
    assert_raises(RuntimeError) { PackageCheck.check_tests(report.sub("test_contract_invalid", "test_missing")) }
    assert_raises(RuntimeError) { PackageCheck.check_tests(report.sub("0 errors", "1 errors")) }
  end

  def test_damaged_or_missing_gem
    Dir.mktmpdir do |dir|
      file = File.join(dir, "avatcado-0.1.0.gem")
      assert_raises(RuntimeError) { PackageCheck.check_archive(file) }
      File.binwrite(file, "damaged")
      assert_raises(RuntimeError) { PackageCheck.check_archive(file) }
    end
  end

  def test_prerelease_is_rejected
    assert PackageCheck.release_version?("0.1.0")
    refute PackageCheck.release_version?("0.1.0.pre")
    refute PackageCheck.release_version?("1.0")
    refute PackageCheck.release_version?("")
    refute PackageCheck.release_version?(nil)
  end

  def test_readme_matches_runnable_example
    example = File.read(File.join(PackageCheck::ROOT, "examples/first_request.rb"))
    readme = File.read(File.join(PackageCheck::ROOT, "README.md"))
    assert_includes readme, "```ruby\n#{example}```"
  end
end
