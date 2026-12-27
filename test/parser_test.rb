# frozen_string_literal: true

require_relative "test_helper"

class ParserTest < Minitest::Test
  def setup
    @parser = Llv::Parser.new
  end

  # ------ HTTP, tagged via Rails::TaggedLogging request_id ----------------

  def test_tagged_http_started
    event = @parser.parse("[abcdef12-3456-7890-abcd-ef0123456789] Started GET \"/dashboard\" for 127.0.0.1 at 2026-05-27 10:23:45 +0000\n")
    assert_equal "http:abcdef12-3456-7890-abcd-ef0123456789", event.group_id
    assert_equal :http, event.group_kind
    assert_equal :request_started, event.type
    assert_equal "GET", event.payload[:method]
    assert_equal "/dashboard", event.payload[:path]
    assert_equal "GET /dashboard", event.group_title
  end

  def test_tagged_http_processing
    event = @parser.parse("[abcdef12-3456-7890-abcd-ef0123456789] Processing by DashboardsController#show as HTML\n")
    assert_equal :processing, event.type
    assert_equal "DashboardsController#show", event.payload[:controller]
    assert_equal "HTML", event.payload[:format]
  end

  def test_tagged_http_completed
    event = @parser.parse("[abcdef12-3456-7890-abcd-ef0123456789] Completed 200 OK in 45ms (Views: 12.3ms | ActiveRecord: 0.5ms)\n")
    assert_equal :request_completed, event.type
    assert_equal 200, event.payload[:status]
    assert_equal "OK", event.payload[:status_text]
    assert_in_delta 45.0, event.payload[:duration_ms]
  end

  def test_sql_with_ansi_keeps_raw_and_strips_plain
    line = "[abcdef12-3456-7890-abcd-ef0123456789]   \e[1m\e[36mUser Load (0.5ms)\e[0m  \e[1m\e[34mSELECT \"users\".* FROM \"users\"\e[0m\n"
    event = @parser.parse(line)
    assert_equal :sql, event.type
    assert_includes event.raw, "\e["
    refute_includes event.plain, "\e["
    assert_equal "User Load", event.payload[:label]
    assert_in_delta 0.5, event.payload[:duration_ms]
  end

  def test_sql_source
    event = @parser.parse("[abcdef12-3456-7890-abcd-ef0123456789]   ↳ app/controllers/dashboards_controller.rb:12:in `show'\n")
    assert_equal :sql_source, event.type
    assert_match(/dashboards_controller\.rb:12/, event.payload[:source])
  end

  def test_render
    event = @parser.parse("[abcdef12-3456-7890-abcd-ef0123456789]   Rendered dashboards/show.html.erb (Duration: 12.3ms | Allocations: 100)\n")
    assert_equal :render, event.type
    assert_match(/dashboards\/show/, event.payload[:template])
  end

  # ------ ActiveJob, already tagged by Rails -----------------------------

  def test_active_job_performing
    line = "[ActiveJob] [Podia::StripeEvents::SubscriptionUpdatedJob] [40cbccf2-18c7-4ce9-9958-4d7c4099d1dc] Performing Podia::StripeEvents::SubscriptionUpdatedJob (Job ID: 40cbccf2-18c7-4ce9-9958-4d7c4099d1dc) from Sidekiq(default) enqueued at 2026-05-14T13:50:00Z with arguments: {}\n"
    event = @parser.parse(line)
    assert_equal "job:40cbccf2-18c7-4ce9-9958-4d7c4099d1dc", event.group_id
    assert_equal :job, event.group_kind
    assert_equal :job_performing, event.type
    assert_equal "Podia::StripeEvents::SubscriptionUpdatedJob", event.group_title
  end

  def test_active_job_performed
    line = "[ActiveJob] [Podia::StripeEvents::SubscriptionUpdatedJob] [40cbccf2-18c7-4ce9-9958-4d7c4099d1dc] Performed Podia::StripeEvents::SubscriptionUpdatedJob (Job ID: 40cbccf2-18c7-4ce9-9958-4d7c4099d1dc) from Sidekiq(default) in 294.68ms\n"
    event = @parser.parse(line)
    assert_equal :job_performed, event.type
    assert_in_delta 294.68, event.payload[:duration_ms]
  end

  def test_active_job_retry_stopped
    line = "[ActiveJob] [SomeJob] [aaaa-bbbb] Stopped retrying SomeJob (Job ID: aaaa-bbbb) due to a Foo::IgnoredError\n"
    event = @parser.parse(line)
    assert_equal :job_retry_stopped, event.type
  end

  # ------ Untagged heuristic grouping ------------------------------------

  def test_untagged_http_groups_via_started_completed
    a = @parser.parse("Started GET \"/foo\" for 127.0.0.1 at 2026-05-27 10:23:45 +0000\n")
    b = @parser.parse("Processing by FooController#index as HTML\n")
    c = @parser.parse("Completed 200 OK in 5ms\n")
    d = @parser.parse("Started POST \"/bar\" for 127.0.0.1 at 2026-05-27 10:23:46 +0000\n")

    assert_equal :http, a.group_kind
    assert_equal a.group_id, b.group_id
    assert_equal a.group_id, c.group_id
    refute_equal a.group_id, d.group_id
  end

  def test_cache_log_line
    event = @parser.parse("CACHE HIT user/42/dashboard\n")
    assert_equal :cache, event.type
    assert_equal "HIT", event.payload[:result]
  end

  def test_unrecognised_line_is_other
    event = @parser.parse("garbage line\n")
    assert_equal :other, event.type
  end

  def test_cable_path_marks_group_as_cable_kind
    event = @parser.parse("[abcdef12-3456-7890-abcd-ef0123456789] Started GET \"/cable\" for 127.0.0.1 at 2026-05-27 10:23:45 +0000\n")
    assert_equal :cable, event.group_kind
    assert_equal "http:abcdef12-3456-7890-abcd-ef0123456789", event.group_id
  end

  def test_cable_websocket_path_also_marks_as_cable
    event = @parser.parse("[abcdef12-3456-7890-abcd-ef0123456789] Started GET \"/cable\" [WebSocket] for 127.0.0.1 at 2026-05-27 10:23:45 +0000\n")
    assert_equal :cable, event.group_kind
  end

  def test_non_cable_http_stays_http
    event = @parser.parse("[abcdef12-3456-7890-abcd-ef0123456789] Started GET \"/dashboard\" for 127.0.0.1 at 2026-05-27 10:23:45 +0000\n")
    assert_equal :http, event.group_kind
  end

  def test_request_id_followed_by_other_tags_groups_with_the_request
    ["[ActionCable] Broadcasting to account_changes:1: {tables: []}",
     "[queries]   collection tasks: 4 queries, 6.1 ms in SQL"].each do |message|
      event = @parser.parse("[abcdef12-3456-7890-abcd-ef0123456789] #{message}\n")
      assert_equal "http:abcdef12-3456-7890-abcd-ef0123456789", event.group_id
      assert_equal message, event.plain
      assert_equal message, event.raw
    end
  end

  def test_job_enqueued_inside_a_request_is_still_classified
    event = @parser.parse("[abcdef12-3456-7890-abcd-ef0123456789] [ActiveJob] Enqueued MailJob (Job ID: 11111111-2222-3333-4444-555555555555) to Async(default)\n")
    assert_equal "http:abcdef12-3456-7890-abcd-ef0123456789", event.group_id
    assert_equal :job_enqueued, event.type
  end
end
