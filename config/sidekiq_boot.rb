# Sidekiq boot file.
#
#   make sidekiq  →  bundle exec sidekiq -r ./config/sidekiq_boot.rb -C config/sidekiq.yml
#   config.ru     →  requires this too, so the web process can enqueue ("Enqueue
#                    now" on the Cron tab) and so Sidekiq::Web finds the job classes.
#
# Loads the app libraries (not the Sinatra routes), points Sidekiq at Redis, and
# — in the Sidekiq server process only — loads the cron schedule from
# config/sidekiq.yml. See openspec/changes/sidekiq-hourly-refresh.

$LOAD_PATH.unshift File.expand_path('../app', __dir__)

require 'dotenv'
Dotenv.load(
  File.expand_path('../.env',         __dir__),
  File.expand_path('../.credentials', __dir__)
)

require 'yaml'
require 'sidekiq'
require 'sidekiq-cron'
require 'sidekiq/throttled'

module SidekiqBoot
  CONFIG_PATH = File.expand_path('sidekiq.yml', __dir__).freeze

  module_function

  # Dedicated Redis DB index: Sidekiq 7+ has no namespaces and other local apps
  # may use DB 0.
  def redis_url
    ENV.fetch('REDIS_URL', 'redis://localhost:6379/2')
  end

  # The `:schedule:` section of config/sidekiq.yml, as { 'name' => {cron:, class:, ...} }
  # with string keys (what Sidekiq::Cron::Job.load_from_hash expects).
  def schedule
    (settings[:schedule] || {}).transform_values { |job| job.transform_keys(&:to_s) }
  end

  def settings
    YAML.safe_load_file(CONFIG_PATH, permitted_classes: [Symbol], aliases: true)
  end
end

Sidekiq.configure_client { |config| config.redis = { url: SidekiqBoot.redis_url } }

Sidekiq.configure_server do |config|
  config.redis = { url: SidekiqBoot.redis_url }

  config.on(:startup) do
    # load_from_hash! also removes schedule-sourced jobs no longer in the file.
    Sidekiq::Cron::Job.load_from_hash!(SidekiqBoot.schedule, source: 'schedule')
  end
end

require 'market_data_service'
require 'refresh_universe'
require 'jobs'
