# Puma config for `make run` / `make serve`. Bound to loopback only: the app
# and the Sidekiq Web UI at /sidekiq have no authentication.
bind 'tcp://127.0.0.1:4567'
environment ENV.fetch('RACK_ENV', 'development')
threads 1, Integer(ENV.fetch('PUMA_THREADS', 5))
workers 0 # single process: the in-memory market cache and stores are per-process
