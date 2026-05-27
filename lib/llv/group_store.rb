# frozen_string_literal: true

require "monitor"

module Llv
  # Thread-safe store of grouped log items. Maintains insertion order
  # newest-first, evicts oldest beyond `limit`, and publishes events to any
  # number of subscribers (web SSE, TUI, tests).
  class GroupStore
    include MonitorMixin

    Group = Struct.new(
      :id, :kind, :title, :started_at, :finished_at, :status, :duration_ms, :lines,
      keyword_init: true
    ) do
      def summary
        {
          id: id,
          kind: kind,
          title: title,
          started_at: started_at,
          finished_at: finished_at,
          status: status,
          duration_ms: duration_ms,
          line_count: lines.length
        }
      end

      def to_h_full
        summary.merge(lines: lines.map(&:dup))
      end
    end

    Line = Struct.new(:type, :payload, :raw, :plain, :at, keyword_init: true)

    def initialize(limit: 500)
      super()
      @limit = limit
      @by_id = {}
      @order = []   # newest first
      @subscribers = []
      @seq = 0
    end

    def ingest(event)
      synchronize do
        gid = event.group_id || "untagged"
        new_group = !@by_id.key?(gid)
        group = @by_id[gid] ||= build_group(gid, event)

        if new_group
          @order.unshift(gid)
          enforce_limit
        end

        update_title(group, event)
        update_lifecycle(group, event)
        append_line(group, event)

        broadcast(new_group ? :group_created : :group_updated, group)
        broadcast(:group_completed, group) if event.type == :request_completed || event.type == :job_performed
        group
      end
    end

    def list(limit: nil, kind: nil)
      synchronize do
        ids = @order
        ids = ids.select { |id| @by_id[id].kind == kind } if kind
        ids = ids.first(limit) if limit
        ids.map { |id| @by_id[id].summary }
      end
    end

    def fetch(id)
      synchronize { @by_id[id]&.to_h_full }
    end

    def subscribe(&block)
      synchronize { @subscribers << block }
      block
    end

    def unsubscribe(handle)
      synchronize { @subscribers.delete(handle) }
    end

    def size
      synchronize { @order.length }
    end

    private

    def build_group(gid, event)
      Group.new(
        id: gid,
        kind: event.group_kind,
        title: event.group_title || default_title(event),
        started_at: Time.now,
        finished_at: nil,
        status: nil,
        duration_ms: nil,
        lines: []
      )
    end

    def default_title(event)
      case event.group_kind
      when :http then "HTTP request"
      when :job then "Job"
      else "Untagged"
      end
    end

    def update_title(group, event)
      group.title = event.group_title if event.group_title && (group.title.nil? || group.title == default_title(event))
    end

    def update_lifecycle(group, event)
      case event.type
      when :request_started
        group.started_at = Time.now
      when :request_completed
        group.finished_at = Time.now
        group.status = event.payload[:status]
        group.duration_ms = event.payload[:duration_ms]
      when :job_performing
        group.started_at = Time.now
      when :job_performed
        group.finished_at = Time.now
        group.status = "ok"
        group.duration_ms = event.payload[:duration_ms]
      when :job_retry_stopped
        group.status = "stopped"
      end
    end

    def append_line(group, event)
      group.lines << Line.new(
        type: event.type,
        payload: event.payload,
        raw: event.raw,
        plain: event.plain,
        at: (@seq += 1)
      )
    end

    def enforce_limit
      while @order.length > @limit
        evicted = @order.pop
        @by_id.delete(evicted)
        broadcast(:group_evicted, Group.new(id: evicted))
      end
    end

    def broadcast(type, group)
      @subscribers.each do |sub|
        begin
          sub.call(type, group)
        rescue StandardError
          # don't let one bad subscriber kill ingestion
        end
      end
    end
  end
end
