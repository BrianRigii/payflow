require_relative "boot"

require "rails"
# Pick the frameworks you want:
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
# require "active_storage/engine"
require "action_controller/railtie"
require "action_mailer/railtie"
# require "action_mailbox/engine"
# require "action_text/engine"
require "action_view/railtie"
# require "action_cable/engine"
# require "rails/test_unit/railtie"

# Require the gems listed in Gemfile, including any gems
# you've limited to :test, :development, or :production.
Bundler.require(*Rails.groups)

module Payflow
  class Application < Rails::Application
    # Initialize configuration defaults for originally generated Rails version.
    config.load_defaults 8.1

    # Please, add to the `ignore` list any other `lib` subdirectories that do
    # not contain `.rb` files, or that should not be reloaded or eager loaded.
    # Common ones are `templates`, `generators`, or `middleware`, for example.
    config.autoload_lib(ignore: %w[assets tasks])

    # Configuration for the application, engines, and railties goes here.
    #
    # These settings can be overridden in specific environments using the files
    # in config/environments, which are processed later.
    #
    # config.time_zone = "Central Time (US & Canada)"
    # config.eager_load_paths << Rails.root.join("extras")

    # Only loads a smaller set of middleware suitable for API only apps.
    # Middleware like session, flash, cookies can be added back manually.
    # Skip views, helpers and assets when generating a new resource.
    config.api_only = true

    # New tables get uuid primary keys and uuid foreign keys (ADR 0002).
    # Each create_table migration must still set default: -> { "uuidv7()" }
    # because Rails' own uuid default is gen_random_uuid() (UUIDv4).
    config.generators do |g|
      g.orm :active_record, primary_key_type: :uuid
    end

    # Background jobs are rows in the main database, processed by bin/jobs
    # (ADR 0005). Tests override this with the :test adapter.
    config.active_job.queue_adapter = :solid_queue

    # How long each simulated provider call waits, like a network round trip
    # (ADR 0007). Tests set it to 0.
    config.x.simulated_provider_latency = ENV.fetch("SIMULATED_PROVIDER_LATENCY_MS", "300").to_i / 1000.0
  end
end
