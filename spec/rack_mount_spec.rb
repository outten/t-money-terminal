require 'spec_helper'
require 'rack/test'
require 'rack/builder'

RSpec.describe 'config.ru' do
  include Rack::Test::Methods

  def app
    @app ||= begin
      parsed = Rack::Builder.parse_file(File.expand_path('../config.ru', __dir__))
      parsed.is_a?(Array) ? parsed.first : parsed # Rack 2 returns [app, options]
    end
  end

  it 'serves the Sinatra app at / (layout includes the Sidekiq menu link)' do
    get '/trades'
    expect(last_response.status).to eq(200)
    expect(last_response.body).to include('<a href="/sidekiq">Sidekiq</a>')
  end

  it 'mounts Sidekiq::Web under /sidekiq' do
    mapping = app.instance_variable_get(:@mapping)
    locations = mapping.map { |m| m[1] } # [host, location, match, app]
    expect(locations).to contain_exactly('/sidekiq', '')
  end

  it 'redirects / to the dashboard' do
    get '/'
    expect(last_response.status).to eq(302)
  end
end
