# frozen_string_literal: true

module Llv
  # Turns a raw log line into a structured Event. Stateful per-stream so that
  # untagged HTTP lines (when the host app hasn't configured
  # `config.log_tags = [:request_id]`) can still be grouped via Started/Completed
  # bracketing.
  class Parser
    Event = Struct.new(
      :group_id,    # e.g. "http:<uuid>", "job:<uuid>", "http_synth:1", "untagged"
      :group_kind,  # :http | :job | :untagged
      :group_title, # presentational, may be nil until a "Started"/"Performing"
      :type,        # :request_started | :processing | :parameters | :sql | :sql_source |
                    # :render | :cache | :request_completed | :job_enqueued |
                    # :job_performing | :job_performed | :job_retry_stopped | :other
      :payload,     # Hash of captured fields per type
      :raw,         # original line content (after stripping leading tags), SGR intact
      :plain,       # ANSI-stripped version of raw, for matching/measurement
      keyword_init: true
    )

    # Rails::TaggedLogging emits "[tag] " (single space) for each tag, so we
    # only consume one space after each bracket — anything more is the
    # message's own indentation and is meaningful for classification.
    TAG_RE = /\A(\[[^\]]*\] )+/
    UUID_RE = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

    CLASSIFIERS = [
      [
        :request_started,
        # The optional bracketed segment matches `[WebSocket]` for ActionCable
        # upgrade lines and similar transport markers Rails sometimes emits.
        /\AStarted\s+(?<method>[A-Z]+)\s+"(?<path>[^"]+)"(?:\s+\[[^\]]+\])?\s+for\s+(?<ip>\S+)\s+at\s+(?<at>.+)\z/
      ],
      [
        :processing,
        /\AProcessing by\s+(?<controller>\S+)\s+as\s+(?<format>\S+)\z/
      ],
      [
        :parameters,
        /\A\s*Parameters:\s*(?<params>.+)\z/
      ],
      [
        :sql_source,
        /\A\s*↳\s+(?<source>.+)\z/
      ],
      [
        :sql,
        /\A\s+(?<label>[A-Z][A-Za-z0-9_:]*\s+(?:Load|Count|Exists\??|Pluck|Update|Insert|Create|Destroy|Delete|Maximum|Minimum|Sum|Average))\s+\((?<duration>[\d.]+)(?<unit>ms|s)\)\s+(?<query>.+)\z/
      ],
      [
        :sql,
        /\A\s+(?<label>SQL|TRANSACTION|SCHEMA|CACHE)\s+\((?<duration>[\d.]+)(?<unit>ms|s)\)\s+(?<query>.+)\z/
      ],
      [
        :render,
        /\A\s*Rendered\s+(?<template>.+)\z/
      ],
      [
        :cache,
        /\ACACHE\s+(?<result>HIT|MISS)\s+(?<key>.+)\z/
      ],
      [
        :request_completed,
        /\ACompleted\s+(?<status>\d+)\s+(?<status_text>[A-Za-z ]+?)\s+in\s+(?<duration_ms>[\d.]+)ms(?:\s+\((?<details>[^)]+)\))?/
      ],
      [
        :job_enqueued,
        /\AEnqueued\s+(?<job>\S+)\s+\(Job ID:\s+(?<job_id>[\w-]+)\)\s+to\s+(?<adapter>[^(]+)\((?<queue>[^)]+)\)/
      ],
      [
        :job_performing,
        /\APerforming\s+(?<job>\S+)\s+\(Job ID:\s+(?<job_id>[\w-]+)\)\s+from\s+(?<adapter>[^(]+)\((?<queue>[^)]+)\)/
      ],
      [
        :job_performed,
        /\APerformed\s+(?<job>\S+)\s+\(Job ID:\s+(?<job_id>[\w-]+)\)\s+from\s+(?<adapter>[^(]+)\((?<queue>[^)]+)\)\s+in\s+(?<duration_ms>[\d.]+)ms/
      ],
      [
        :job_retry_stopped,
        /\AStopped retrying\s+(?<job>\S+)\s+\(Job ID:\s+(?<job_id>[\w-]+)\)/
      ]
    ].freeze

    def initialize
      @untagged_seq = 0
      @open_untagged_http = nil
    end

    def parse(raw_line)
      raw = raw_line.chomp
      plain = Ansi.strip(raw)
      tag_match = plain.match(TAG_RE)
      tag_prefix_len = tag_match ? tag_match[0].length : 0
      tags = tag_match ? tag_match[0].scan(/\[([^\]]*)\]/).flatten : []

      raw_body = raw[tag_prefix_len..] || ""
      plain_body = plain[tag_prefix_len..] || ""

      group_id, group_kind, title = identify_group(tags)
      type, payload = classify(plain_body)

      # Tags after a request id (`[ActionCable]`, `[queries]`) are part of the
      # message as far as the reader is concerned, so put them back once the
      # line has been classified without them.
      if group_id&.start_with?("http:") && tags.length > 1
        request_tag_len = tags.first.length + 3 # brackets and trailing space
        raw_body = raw[request_tag_len..]
        plain_body = plain[request_tag_len..]
      end

      group_id, group_kind, title = adjust_for_untagged(group_id, group_kind, title, type, payload)

      title ||= derive_title(type, payload)

      # An HTTP request to /cable is ActionCable. Treat it as its own kind so
      # the UI can filter it out — these connections are long-lived and noisy.
      if group_kind == :http && cable_path?(title, payload)
        group_kind = :cable
      end

      Event.new(
        group_id: group_id,
        group_kind: group_kind,
        group_title: title,
        type: type,
        payload: payload,
        raw: raw_body,
        plain: plain_body
      )
    end

    private

    def identify_group(tags)
      return [nil, :untagged, nil] if tags.empty?

      if tags.first == "ActiveJob" && tags.length >= 3
        job_class = tags[1]
        job_uuid = tags[2]
        return ["job:#{job_uuid}", :job, job_class]
      end

      if tags.first.match?(UUID_RE)
        return ["http:#{tags.first}", :http, nil]
      end

      [nil, :untagged, nil]
    end

    def classify(body)
      CLASSIFIERS.each do |type, regex|
        m = body.match(regex)
        next unless m

        payload = m.named_captures.transform_keys(&:to_sym)
        payload = normalise_payload(type, payload)
        return [type, payload]
      end

      [:other, {}]
    end

    def normalise_payload(type, payload)
      case type
      when :sql
        if payload[:unit] == "s" && payload[:duration]
          payload[:duration_ms] = (payload[:duration].to_f * 1000).round(2)
        elsif payload[:duration]
          payload[:duration_ms] = payload[:duration].to_f
        end
        payload.delete(:unit)
        payload.delete(:duration)
      when :request_completed, :job_performed
        payload[:duration_ms] = payload[:duration_ms].to_f if payload[:duration_ms]
        payload[:status] = payload[:status].to_i if payload[:status]
      end
      payload
    end

    def adjust_for_untagged(group_id, group_kind, title, type, payload)
      return [group_id, group_kind, title] unless group_kind == :untagged

      case type
      when :request_started
        @untagged_seq += 1
        @open_untagged_http = "http_synth:#{@untagged_seq}"
        ["#{@open_untagged_http}", :http, "#{payload[:method]} #{payload[:path]}"]
      when :request_completed
        if @open_untagged_http
          finishing = @open_untagged_http
          @open_untagged_http = nil
          [finishing, :http, nil]
        else
          ["untagged", :untagged, nil]
        end
      else
        if @open_untagged_http
          [@open_untagged_http, :http, nil]
        else
          ["untagged", :untagged, nil]
        end
      end
    end

    def derive_title(type, payload)
      case type
      when :request_started
        "#{payload[:method]} #{payload[:path]}" if payload[:method]
      when :job_performing, :job_performed, :job_enqueued, :job_retry_stopped
        payload[:job]
      end
    end

    def cable_path?(title, payload)
      path = payload[:path] || title&.split(" ", 2)&.last
      path&.start_with?("/cable")
    end
  end
end
