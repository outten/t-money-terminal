## ADDED Requirements

### Requirement: Price alerts are checked by a scheduled Sidekiq job
The system SHALL evaluate all active price alerts in a Sidekiq job scheduled every 15 minutes, Monday through Friday, in US Eastern time, and SHALL only evaluate them while the US market is open (09:30–16:00 ET). Alert checking SHALL NOT also be scheduled through `scripts/scheduler.rb`.

#### Scenario: Check during the session
- **WHEN** it is 10:45 ET on a weekday and Sidekiq is running
- **THEN** the alert-check job runs and evaluates every active alert

#### Scenario: Skip outside the session
- **WHEN** the alert-check job fires at 09:15 ET or 16:15 ET
- **THEN** it exits without fetching quotes or evaluating alerts

#### Scenario: No weekend checks
- **WHEN** it is Saturday or Sunday in US Eastern time
- **THEN** the alert-check job is not enqueued

#### Scenario: Scheduler tier removed
- **WHEN** the user runs `make scheduler TIER=alerts`
- **THEN** the scheduler rejects the tier, so alerts cannot run from two schedulers

### Requirement: Alerts use fresh quotes for alerted symbols
Each alert-check run SHALL bypass the live quote cache for the distinct symbols that have active alerts, fetch their current quotes through the provider waterfall, and evaluate alerts against those prices. It SHALL NOT refresh quotes for symbols without active alerts.

#### Scenario: Fresh price used
- **WHEN** AAPL has an active alert and its cached quote is 40 minutes old
- **THEN** the job fetches a new AAPL quote before evaluating the alert

#### Scenario: Only alerted symbols fetched
- **WHEN** active alerts exist for AAPL and MSFT only
- **THEN** the job makes quote requests for AAPL and MSFT and no other symbols

### Requirement: Triggered alerts notify exactly once
When an alert's condition is met, the system SHALL record the trigger price, mark the alert triggered, append it to the triggered-alerts log, and dispatch it through every configured notifier channel exactly once. Overlapping or retried runs SHALL NOT dispatch a second notification for the same trigger.

#### Scenario: Alert fires
- **WHEN** an "above 200" alert exists for AAPL and the fresh price is 201.50
- **THEN** the alert is marked triggered at 201.50 and one notification is sent per configured channel

#### Scenario: Retry does not re-notify
- **WHEN** the job is retried after an error that occurred after an alert had already been marked triggered
- **THEN** no second notification is sent for that alert

#### Scenario: Runs never overlap
- **WHEN** an alert-check job is still running when the next 15-minute tick fires
- **THEN** the new run is skipped

### Requirement: Manual alert check remains available
The system SHALL keep `make check-alerts` as a manual one-off that runs the same evaluation code as the Sidekiq job, without requiring Redis or Sidekiq.

#### Scenario: Manual run without Sidekiq
- **WHEN** Redis is stopped and the user runs `make check-alerts`
- **THEN** active alerts are evaluated and notifications are dispatched as in the scheduled job
