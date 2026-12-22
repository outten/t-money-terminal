## ADDED Requirements

### Requirement: Sidekiq Web UI mounted at /sidekiq
The system SHALL serve the Sidekiq Web dashboard at `/sidekiq` from the same server and port as the application, including the sidekiq-cron "Cron" tab, which lists the hourly refresh schedule.

#### Scenario: Dashboard reachable
- **WHEN** the user opens `http://localhost:4567/sidekiq` with Redis running
- **THEN** the Sidekiq dashboard renders, showing queues, busy workers, retries and dead jobs

#### Scenario: Cron tab shows hourly schedule
- **WHEN** the user opens the Cron tab
- **THEN** the hourly refresh job is listed with schedule `0 * * * 1-5 America/New_York`, the price-alert job with `*/15 9-16 * * 1-5 America/New_York`, each with controls to enqueue it now or disable it

#### Scenario: App routes unaffected
- **WHEN** the user opens any existing application route (e.g. `/portfolio`)
- **THEN** it is served by the application exactly as before

### Requirement: Admin UI is local-only and CSRF-protected
The server SHALL bind to the loopback interface only, so `/sidekiq` is not reachable from other machines, and SHALL provide a signed session cookie (secret from `SESSION_SECRET`) so Sidekiq Web's CSRF protection works.

#### Scenario: Not reachable from the network
- **WHEN** another machine on the LAN requests port 4567 on this host
- **THEN** the connection is refused

#### Scenario: Missing session secret
- **WHEN** `SESSION_SECRET` is not set
- **THEN** the server starts with a generated per-boot secret and logs a warning

### Requirement: Return link to the application
The Sidekiq dashboard SHALL provide a link back to the application home page.

#### Scenario: Back to app
- **WHEN** the user clicks the Sidekiq dashboard's back-to-app link
- **THEN** the browser navigates to the application's home page
