source "https://rubygems.org"

ruby file: ".ruby-version"

# Rails
gem "rails", "~> 8.1.0"

# Drivers
gem "pg", "~> 1.5"
gem "redis", "~> 5.4"

# Deployment
gem "puma", ">= 7.2.1"
gem "bootsnap", require: false

# Assets
gem "importmap-rails"
gem "propshaft"
gem "tailwindcss-rails"
gem "lucide-rails"

# Hotwire + UI
gem "stimulus-rails"
gem "turbo-rails"
gem "view_component"

gem "hotwire_combobox"

# Background Jobs
gem "connection_pool", "~> 2.5" # pin to 2.x; 3.0 breaks sidekiq 8.x
gem "sidekiq"
gem "sidekiq-cron"
gem "sidekiq-unique-jobs"

# Profiling
gem "rack-mini-profiler"

# Active Storage
gem "image_processing", ">= 2.2.1"
# ImageProcessing 2 makes its backends optional; Active Storage uses Vips.
gem "ruby-vips", "~> 2.2"

# Other
gem "ostruct"
gem "bcrypt", "~> 3.1"
gem "jwt"
gem "countries"

# Security
gem "rack-attack", "~> 6.6"
gem "faraday"
gem "faraday-retry"
gem "faraday-multipart"
gem "inline_svg"
gem "pagy"
gem "rails-settings-cached"
gem "tzinfo-data", platforms: %i[mswin mswin64 mingw x64_mingw jruby]
gem "csv"
gem "rchardet" # Character encoding detection
gem "redcarpet"
gem "stripe"
gem "plaid"
gem "httparty"
gem "websocket-driver", "~> 0.9"
gem "activerecord-import"
gem "rubyzip", "~> 3.4"

# State machines
gem "aasm"
gem "after_commit_everywhere", "~> 1.0"

group :development, :test do
  gem "debug", platforms: %i[mri mswin mswin64 mingw x64_mingw]
  gem "brakeman", require: false
  gem "bundler-audit", "~> 0.9", require: false
  gem "rubocop-rails-omakase", require: false
  gem "erb_lint"
  gem "dotenv-rails"
end

group :development do
  gem "hotwire-livereload"
  gem "letter_opener"
  gem "ruby-lsp-rails"
  gem "web-console"
  gem "foreman"
end

group :test do
  gem "minitest", "~> 6.1"
  gem "minitest-mock"
  gem "mocha"
  gem "vcr"
  gem "webmock"
  gem "climate_control"
  gem "simplecov", require: false
end
