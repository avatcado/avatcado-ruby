# frozen_string_literal: true

source "https://rubygems.org"
gemspec

gem "minitest", "~> 5.27"
gem "rbs", "~> 4.3"

if ENV["RAILS_VERSION"]
  gem "activemodel", ENV.fetch("RAILS_VERSION")
  gem "railties", ENV.fetch("RAILS_VERSION")
end
