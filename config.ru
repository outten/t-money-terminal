# Rack entry point: the Sinatra app at / and the Sidekiq Web UI at /sidekiq.
# Used by `make run` / `make serve` (puma -C config/puma.rb).
$LOAD_PATH.unshift File.expand_path('app', __dir__)

require 'securerandom'
require 'rack/session/cookie' # Rack 2.x; Rack 3 moved this to the rack-session gem
require_relative 'config/sidekiq_boot' # also loads .credentials (SESSION_SECRET, REDIS_URL)
require 'sidekiq/web'
require 'sidekiq/cron/web'              # adds the Cron tab
require_relative 'app/main'

secret = ENV['SESSION_SECRET'].to_s
if secret.length < 64
  warn '[config.ru] SESSION_SECRET missing or shorter than 64 chars; using a per-boot secret ' \
       '(Sidekiq Web sessions reset on restart). See CREDENTIALS.md.'
  secret = SecureRandom.hex(32)
end

Sidekiq::Web.app_url = '/'
sidekiq_web = Rack::Builder.new do
  use Rack::Session::Cookie, secret: secret, same_site: true, max_age: 86_400, key: 'tmt.sidekiq'
  run Sidekiq::Web
end

run Rack::URLMap.new(
  '/'        => TMoneyTerminal,
  '/sidekiq' => sidekiq_web
)
