# frozen_string_literal: true

require "listen"

module Llv
  # Follows a log file from EOF (or from start). Emits each new line to the
  # supplied block on a background thread. Handles truncation/rotation by
  # re-opening the file when its size shrinks or its inode changes.
  class Tailer
    def initialize(path, from_start: false)
      @path = File.expand_path(path)
      @from_start = from_start
      @buffer = +""
      @position = 0
      @inode = nil
      @stop = false
    end

    def each_line(&block)
      @on_line = block
      open_initial
      emit_existing if @from_start
      @position = File.size(@path)
      @inode = File.stat(@path).ino

      @listener = Listen.to(File.dirname(@path), only: Regexp.new("\\A#{Regexp.escape(File.basename(@path))}\\z")) do
        check_for_changes
      end
      @listener.start

      # Also poll occasionally as a fallback (some editors swap files in ways listen misses).
      @poll = Thread.new do
        until @stop
          sleep 0.5
          check_for_changes
        end
      end

      self
    end

    def stop
      @stop = true
      @listener&.stop
      @poll&.join(1)
    end

    private

    def open_initial
      raise ArgumentError, "log file not found: #{@path}" unless File.exist?(@path)
    end

    def emit_existing
      File.open(@path, "rb") do |io|
        io.each_line { |line| dispatch(line) }
      end
    end

    def check_for_changes
      return unless File.exist?(@path)

      stat = File.stat(@path)
      if @inode && stat.ino != @inode
        @position = 0
        @inode = stat.ino
        @buffer = +""
      elsif stat.size < @position
        # truncation
        @position = 0
        @buffer = +""
      end

      return if stat.size == @position

      File.open(@path, "rb") do |io|
        io.seek(@position)
        chunk = io.read(stat.size - @position)
        @position = io.pos
        next unless chunk

        @buffer << chunk
        while (idx = @buffer.index("\n"))
          line = @buffer.slice!(0..idx)
          dispatch(line)
        end
      end
    end

    def dispatch(line)
      return if line.nil? || line.empty?

      # File reads use binary mode so chunk boundaries don't split multibyte
      # codepoints, but downstream code (regexes for `↳`, ANSI translation,
      # JSON.generate) all need a valid UTF-8 string. Force the encoding and
      # scrub anything invalid.
      utf8 = line.dup.force_encoding(Encoding::UTF_8)
      utf8.scrub!("?") unless utf8.valid_encoding?

      @on_line.call(utf8)
    rescue StandardError => e
      warn "llv tailer: #{e.class}: #{e.message}"
    end
  end
end
