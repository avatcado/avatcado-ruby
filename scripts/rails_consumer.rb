# frozen_string_literal: true

# Load the installed plain client into a real Rails process.
gem "avatcado", ENV.fetch("AVATCADO_TEST_INSTALLED")
gem "railties", ENV.fetch("RAILS_VERSION")
gem "activemodel", ENV.fetch("RAILS_VERSION")
require "rails"
require "active_model"
require "avatcado/testing"

class Customer
  include ActiveModel::Model
  attr_accessor :vat_number

  def lookup(client)
    client.vat.validate(vat_number:).data.valid?
  end
end

raise "Unexpected Rails version" unless Rails.version == ENV.fetch("RAILS_VERSION")
expected = File.join(ENV.fetch("GEM_HOME"), "gems", "avatcado-#{Avatcado::VERSION}")
raise "Wrong Ruby candidate" unless File.realpath(expected) == File.realpath(Gem.loaded_specs.fetch("avatcado").full_gem_path)
Avatcado::Testing.mock do |mock|
  mock.vat("DE000000000", :invalid)
  raise "Expected a negative result" if Customer.new(vat_number: "DE000000000").lookup(mock.client)
end
puts "Verified Rails #{Rails.version} consumer"
