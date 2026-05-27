# frozen_string_literal: true

require "sinatra/base"
require "json"

module Llv
  class Web < Sinatra::Base
    PUBLIC = File.expand_path("public", __dir__)

    set :public_folder, PUBLIC
    set :static, true
    set :logging, false
    set :show_exceptions, false

    class << self
      attr_accessor :store
    end

    helpers do
      def store
        self.class.store
      end

      def json_response(obj)
        content_type :json
        JSON.generate(obj, allow_nan: false)
      end

      def serialise_group(group)
        return nil unless group

        group.merge(
          lines: group[:lines].map do |line|
            {
              type: line.type,
              payload: line.payload,
              html: Ansi.to_html(line.raw),
              plain: line.plain,
              at: line.at
            }
          end
        )
      end
    end

    get "/" do
      send_file File.join(PUBLIC, "index.html")
    end

    get "/groups" do
      limit = (params[:limit] || 200).to_i.clamp(1, 1000)
      kind  = params[:kind]&.to_sym
      kind = nil unless %i[http job untagged].include?(kind)
      json_response(groups: store.list(limit: limit, kind: kind))
    end

    get "/groups/:id" do
      group = store.fetch(params[:id])
      halt 404, json_response(error: "not found") unless group
      json_response(group: serialise_group(group))
    end

    get "/events" do
      content_type "text/event-stream"
      cache_control :no_cache
      headers["X-Accel-Buffering"] = "no"

      stream(:keep_open) do |out|
        queue = Queue.new
        handle = store.subscribe do |type, group|
          queue << [type, group]
        end

        keepalive = Thread.new do
          loop do
            sleep 15
            queue << [:keepalive, nil]
          end
        end

        begin
          loop do
            type, group = queue.pop
            if type == :keepalive
              out << ": keepalive\n\n"
            else
              data = group.respond_to?(:summary) ? group.summary : { id: group.id }
              out << "event: #{type}\n"
              out << "data: #{JSON.generate(data)}\n\n"
            end
          end
        ensure
          keepalive.kill
          store.unsubscribe(handle)
        end
      end
    end

    error JSON::GeneratorError do
      status 500
      json_response(error: "encoding error")
    end
  end
end
