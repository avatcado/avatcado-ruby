# frozen_string_literal: true

if ENV["AVATCADO_TEST_INSTALLED"]
  gem "avatcado", ENV.fetch("AVATCADO_TEST_INSTALLED")
  require "avatcado"
  source = File.join(ENV.fetch("GEM_HOME"), "gems", "avatcado-#{Avatcado::VERSION}")
  abort "Wrong candidate" unless File.realpath(source) == File.realpath(Gem.loaded_specs.fetch("avatcado").full_gem_path)
end

Dir[File.expand_path("../tests/*_test.rb", __dir__)].sort.each { |file| require file }
