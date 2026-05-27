# frozen_string_literal: true

require "optparse"

module Llv
  class CLI
    DEFAULTS = {
      port: 9292,
      host: "127.0.0.1",
      limit: 500,
      # Replay the whole file by default — when you launch llv you almost
      # always want to see what's already there. Pass --tail to opt out.
      from_start: true,
      tui: false,
      open_browser: true
    }.freeze

    def self.start(argv)
      new(argv).run
    end

    def initialize(argv)
      @argv = argv.dup
      @options = DEFAULTS.dup
    end

    def run
      parse!
      path = @argv.shift
      unless path
        warn "usage: llv [options] PATH/TO/development.log"
        exit 1
      end

      store = GroupStore.new(limit: @options[:limit])
      parser = Parser.new
      tailer = Tailer.new(path, from_start: @options[:from_start])

      # Tailer#each_line returns immediately after starting the listener +
      # poll threads, so we don't need an extra wrapper thread.
      tailer.each_line do |line|
        event = parser.parse(line)
        store.ingest(event)
      end

      @tailer = tailer
      if @options[:tui]
        require_relative "tui"
        install_traps
        Tui::Program.new(store: store).run
      else
        require_relative "web"
        start_web(store)
      end
    ensure
      @tailer&.stop
    end

    def install_traps
      shutdown = lambda do |_signo = nil|
        $stderr.puts "\nllv: stopping"
        # Process.exit! is the only way out of Puma's Launcher loop once it has
        # decided to "gracefully" stop and is blocked on its own threads.
        Process.exit!(0)
      end
      Signal.trap("INT", &shutdown)
      Signal.trap("TERM", &shutdown)
    end

    private

    def parse!
      OptionParser.new do |o|
        o.banner = "usage: llv [options] PATH/TO/development.log"
        o.on("--tui", "Use the terminal UI instead of the browser") { @options[:tui] = true }
        o.on("--tail", "Only show lines appended after launch (default: replay the whole file first)") { @options[:from_start] = false }
        o.on("--from-start", "Replay the entire log file (this is the default)") { @options[:from_start] = true }
        o.on("--limit N", Integer, "Max number of items to keep in memory (default: 500)") { |n| @options[:limit] = n }
        o.on("--port PORT", Integer, "Web server port (default: 9292)") { |p| @options[:port] = p }
        o.on("--host HOST", "Web server host (default: 127.0.0.1)") { |h| @options[:host] = h }
        o.on("--no-open", "Don't open the browser automatically") { @options[:open_browser] = false }
        o.on("-h", "--help", "Show this help") do
          puts o
          exit
        end
      end.parse!(@argv)
    end

    def start_web(store)
      Web.store = store
      # Disable Sinatra's own INT/TERM traps. We can't stop Puma::Launcher from
      # installing its handlers, so we run Puma on a background thread and
      # install our own traps *after* Puma is up — last-trap-wins.
      Web.set :traps, false
      # Puma's rack handler auto-loads ./config/puma.rb from CWD by default;
      # that's the host Rails app's config when llv is invoked from inside
      # one (Podia's puma.rb requires `barnes`, which isn't in our bundle).
      # Pass ['-'] to tell Puma to skip the file lookup entirely.
      Web.set :server_settings, { config_files: ["-"] }
      url = "http://#{@options[:host]}:#{@options[:port]}/"
      puts "llv listening on #{url}"

      server_thread = Thread.new do
        Web.run!(host: @options[:host], port: @options[:port], quiet: true)
      rescue StandardError => e
        $stderr.puts "llv web server error: #{e.class}: #{e.message}"
      end

      # Give Puma a moment to install its launcher signal handlers, then
      # override them with ours.
      sleep 0.5
      install_traps

      if @options[:open_browser]
        Thread.new do
          require "launchy"
          Launchy.open(url)
        rescue StandardError
          # the URL is printed above; user can open it manually
        end
      end

      server_thread.join
    end
  end
end
