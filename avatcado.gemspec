# frozen_string_literal: true

require_relative "lib/avatcado/version"

Gem::Specification.new do |spec|
  spec.name = "avatcado"
  spec.version = Avatcado::VERSION
  spec.authors = ["Remco de Jongh"]
  spec.summary = "Official Avatcado Ruby client for VAT, GST and EORI checks"
  spec.description = "Check registrations, retrieve tax rates, queue jobs and verify signed callbacks with typed Ruby responses."
  spec.homepage = "https://github.com/avatcado/avatcado-ruby"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"
  spec.files = Dir["lib/**/*.rb", "sig/**/*.rbs"].sort + %w[LICENSE README.md CHANGELOG.md SECURITY.md]
  spec.require_paths = ["lib"]
  spec.metadata = {
    "source_code_uri" => spec.homepage,
    "documentation_uri" => "https://docs.avatcado.com",
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }
end
