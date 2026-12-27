# frozen_string_literal: true

require_relative "test_helper"
require "llv/web"
require "rack/mock"
require "timeout"

class WebTest < Minitest::Test
  def setup
    @previous_store = Llv::Web.store
    @store = Llv::GroupStore.new(limit: 1)
    @parser = Llv::Parser.new
    Llv::Web.store = @store
  end

  def teardown
    Llv::Web.store = @previous_store
  end

  def feed(path)
    @store.ingest(@parser.parse("Started GET \"#{path}\" for 127.0.0.1 at 2026-01-01 00:00:00 +0000\n"))
  end

  def test_events_stream_survives_group_eviction
    feed("/a")
    evicted_id = @store.list.first[:id]

    output = read_events(until_event: "group_created") { feed("/b") }

    assert_includes output, "event: group_evicted\ndata: {\"id\":\"#{evicted_id}\""
    assert_includes output, "\"title\":\"GET /b\""
  end

  private

  # The stream never ends by itself, so stop once the wanted event's data has
  # arrived. The block runs after the stream has subscribed to the store.
  def read_events(until_event:)
    env = Rack::MockRequest.env_for("/events", "HTTP_HOST" => "localhost")
    status, _headers, body = Llv::Web.call(env)
    assert_equal 200, status

    subscribed = Queue.new
    @store.define_singleton_method(:subscribe) do |&block|
      super(&block).tap { subscribed << true }
    end
    feeder = Thread.new do
      subscribed.pop
      yield
    end

    output = +""
    Timeout.timeout(5) do
      body.each do |chunk|
        output << chunk
        break if output.match?(/^event: #{until_event}\ndata: .*\n\n/)
      end
    end
    output
  ensure
    feeder&.kill
  end
end
