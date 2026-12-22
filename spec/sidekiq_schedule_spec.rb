require 'spec_helper'
require 'fugit'
require 'tzinfo'
$LOAD_PATH.unshift File.expand_path('../app', __dir__)
require 'yaml'

RSpec.describe 'config/sidekiq.yml' do
  let(:cfg) { YAML.safe_load_file(File.expand_path('../config/sidekiq.yml', __dir__), permitted_classes: [Symbol], aliases: true) }
  let(:schedule) { cfg[:schedule] }

  it 'runs 10 workers on the fast and slow queues' do
    expect(cfg[:concurrency]).to eq(10)
    expect(cfg[:queues].map(&:first)).to eq(%w[fast slow])
  end

  it 'schedules the hourly refresh and alert check in Eastern time, weekdays only' do
    expect(schedule['refresh_hourly']['cron']).to eq('0 * * * 1-5 America/New_York')
    expect(schedule['refresh_hourly']['class']).to eq('HourlyRefreshJob')
    expect(schedule['check_alerts']['cron']).to eq('*/15 9-16 * * 1-5 America/New_York')
    expect(schedule['check_alerts']['class']).to eq('CheckAlertsJob')
  end

  describe 'refresh_hourly occurrences' do
    let(:cron) { Fugit.parse_cron(schedule['refresh_hourly']['cron']) }

    def next_n(from, count)
      t = EtOrbi.make_time(from)
      Array.new(count) { t = cron.next_time(t) }
    end

    it 'never fires on Saturday or Sunday' do
      times = next_n('2026-03-06 16:30:00 America/New_York', 80) # starts Friday evening
      expect(times.map(&:wday)).to all(satisfy { |d| (1..5).cover?(d) })
    end

    it 'fires at the top of every Eastern hour and resumes Monday 00:00 EDT after the March DST change' do
      times = next_n('2026-03-06 22:00:00 America/New_York', 40) # DST starts Sun 2026-03-08
      expect(times.map(&:min).uniq).to eq([0])
      expect(times.map { |t| t.zone.name }.uniq).to eq(['America/New_York'])
      monday = times.find { |t| t.wday == 1 }
      expect(monday.strftime('%a %H:%M %z')).to eq('Mon 00:00 -0400')
      expect(times.first.strftime('%a %H:%M %z')).to eq('Fri 23:00 -0500')
    end
  end
end
