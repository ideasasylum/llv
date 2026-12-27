# frozen_string_literal: true

require_relative "test_helper"

class GroupStoreTest < Minitest::Test
  def setup
    @store = Llv::GroupStore.new(limit: 3)
    @parser = Llv::Parser.new
  end

  def feed(line)
    @store.ingest(@parser.parse(line))
  end

  def test_newest_first_ordering
    feed("[aaaa1111-1111-1111-1111-aaaaaaaaaaaa] Started GET \"/a\" for 127.0.0.1 at 2026-01-01 00:00:00 +0000\n")
    feed("[bbbb2222-2222-2222-2222-bbbbbbbbbbbb] Started POST \"/b\" for 127.0.0.1 at 2026-01-01 00:00:01 +0000\n")
    feed("[cccc3333-3333-3333-3333-cccccccccccc] Started PUT \"/c\" for 127.0.0.1 at 2026-01-01 00:00:02 +0000\n")

    titles = @store.list.map { |s| s[:title] }
    assert_equal ["PUT /c", "POST /b", "GET /a"], titles
  end

  def test_request_completion_records_status_and_duration
    feed("[aaaa1111-1111-1111-1111-aaaaaaaaaaaa] Started GET \"/a\" for 127.0.0.1 at 2026-01-01 00:00:00 +0000\n")
    feed("[aaaa1111-1111-1111-1111-aaaaaaaaaaaa] Completed 201 Created in 12.3ms\n")

    summary = @store.list.first
    assert_equal 201, summary[:status]
    assert_in_delta 12.3, summary[:duration_ms]
  end

  def test_interleaved_groups_keep_their_own_lines
    feed("[aaaa1111-1111-1111-1111-aaaaaaaaaaaa] Started GET \"/a\" for 127.0.0.1 at 2026-01-01 00:00:00 +0000\n")
    feed("[bbbb2222-2222-2222-2222-bbbbbbbbbbbb] Started POST \"/b\" for 127.0.0.1 at 2026-01-01 00:00:00 +0000\n")
    feed("[aaaa1111-1111-1111-1111-aaaaaaaaaaaa]   User Load (0.5ms)  SELECT 1\n")
    feed("[bbbb2222-2222-2222-2222-bbbbbbbbbbbb]   Post Load (0.7ms)  SELECT 2\n")
    feed("[aaaa1111-1111-1111-1111-aaaaaaaaaaaa] Completed 200 OK in 5ms\n")
    feed("[bbbb2222-2222-2222-2222-bbbbbbbbbbbb] Completed 200 OK in 7ms\n")

    a = @store.fetch("http:aaaa1111-1111-1111-1111-aaaaaaaaaaaa")
    b = @store.fetch("http:bbbb2222-2222-2222-2222-bbbbbbbbbbbb")

    a_lines = a[:lines].map(&:type)
    b_lines = b[:lines].map(&:type)
    assert_equal %i[request_started sql request_completed], a_lines
    assert_equal %i[request_started sql request_completed], b_lines
  end

  def test_ring_buffer_evicts_oldest
    5.times do |i|
      id = "#{i.to_s.rjust(4, "0")}1111-1111-1111-1111-aaaaaaaaaaaa"
      feed("[#{id}] Started GET \"/#{i}\" for 127.0.0.1 at 2026-01-01 00:00:0#{i} +0000\n")
    end
    summaries = @store.list
    assert_equal 3, summaries.length
    assert_equal ["GET /4", "GET /3", "GET /2"], summaries.map { |s| s[:title] }
  end

  def test_evicted_groups_can_be_summarised_by_subscribers
    evicted = []
    @store.subscribe { |type, group| evicted << group.summary if type == :group_evicted }

    4.times { |i| feed("Started GET \"/#{i}\" for 127.0.0.1 at 2026-01-01 00:00:00 +0000\n") }

    assert_equal ["GET /0"], evicted.map { |s| s[:title] }
  end

  def test_publishes_events_to_subscribers
    events = []
    @store.subscribe { |type, group| events << [type, group.id] }

    feed("[aaaa1111-1111-1111-1111-aaaaaaaaaaaa] Started GET \"/a\" for 127.0.0.1 at 2026-01-01 00:00:00 +0000\n")
    feed("[aaaa1111-1111-1111-1111-aaaaaaaaaaaa] Completed 200 OK in 5ms\n")

    types = events.map(&:first)
    assert_includes types, :group_created
    assert_includes types, :group_updated
    assert_includes types, :group_completed
  end

  def test_active_job_lifecycle
    job_id = "40cbccf2-18c7-4ce9-9958-4d7c4099d1dc"
    feed("[ActiveJob] [Some::Job] [#{job_id}] Performing Some::Job (Job ID: #{job_id}) from Sidekiq(default) enqueued at 2026 with arguments: {}\n")
    feed("[ActiveJob] [Some::Job] [#{job_id}] Performed Some::Job (Job ID: #{job_id}) from Sidekiq(default) in 12.5ms\n")

    summary = @store.list.first
    assert_equal :job, summary[:kind]
    assert_equal "Some::Job", summary[:title]
    assert_equal "ok", summary[:status]
    assert_in_delta 12.5, summary[:duration_ms]
  end
end
