require "bundler/setup"

APP_RAKEFILE = File.expand_path("spec/dummy/Rakefile", __dir__)
load "rails/tasks/engine.rake"


require "bundler/gem_tasks"

require "rspec/core/rake_task"
RSpec::Core::RakeTask.new(:spec)
task default: :spec

desc "Regenerate swagger/v1/openapi.yaml from spec/openapi"
task :openapi do
  sh "bundle exec rspec spec/openapi --format Rswag::Specs::SwaggerFormatter --order defined"
end
