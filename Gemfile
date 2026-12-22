source "https://rubygems.org"

# Runtime dependencies are declared in dam.gemspec.
gemspec

# Omakase Ruby styling [https://github.com/rails/rubocop-rails-omakase/]
gem "rubocop-rails-omakase", require: false

group :development, :test do
  gem "rspec-rails", "~> 6.1"
  gem "rswag-specs", "~> 2.17" # generates swagger/v1/openapi.yaml from spec/openapi

  # AI provider SDKs are optional at runtime (hosts add the one they use); the specs
  # exercise every adapter.
  gem "anthropic", "~> 2.23"
  gem "ruby-openai", "~> 7.0"
  gem "webmock", "~> 3.23"

  # Hosts that store files in S3 have it; the specs cover uploads straight to a bucket.
  gem "aws-sdk-s3", "~> 1.245", require: false
end
