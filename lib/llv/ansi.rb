# frozen_string_literal: true

require "cgi"

module Llv
  # Translates a small subset of ANSI SGR escape codes (the ones Rails actually
  # emits in development.log) into either nothing (strip) or HTML spans (to_html).
  module Ansi
    SGR = /\e\[([0-9;]*)m/

    FG = {
      30 => "black", 31 => "red", 32 => "green", 33 => "yellow",
      34 => "blue", 35 => "magenta", 36 => "cyan", 37 => "white",
      90 => "bright-black", 91 => "bright-red", 92 => "bright-green",
      93 => "bright-yellow", 94 => "bright-blue", 95 => "bright-magenta",
      96 => "bright-cyan", 97 => "bright-white"
    }.freeze

    BG = {
      40 => "black", 41 => "red", 42 => "green", 43 => "yellow",
      44 => "blue", 45 => "magenta", 46 => "cyan", 47 => "white"
    }.freeze

    module_function

    def strip(str)
      str.gsub(SGR, "")
    end

    # Truncate `str` to at most `max_visible` printable characters, ignoring
    # SGR escape codes for measurement and preserving every SGR encountered up
    # to the cut so colours don't bleed past the truncation. Adds an ellipsis
    # and a final reset when the string is shortened.
    def truncate(str, max_visible)
      return str if max_visible <= 0
      return str if strip(str).length <= max_visible

      out = +""
      visible = 0
      cut = false

      scan(str) do |segment|
        case segment
        in [:sgr, codes]
          out << "\e[#{codes.join(";")}m"
        in [:text, text]
          break if cut

          remaining = max_visible - visible
          if text.length <= remaining
            out << text
            visible += text.length
          else
            out << text[0, [remaining - 1, 0].max]
            out << "…"
            visible = max_visible
            cut = true
          end
        end
      end

      out << "\e[0m" if cut
      out
    end

    # Turn raw text containing SGR codes into HTML. Adjacent text under the same
    # state is wrapped in one <span class="..."> per state-change boundary.
    def to_html(str)
      out = +""
      state = { bold: false, italic: false, underline: false, fg: nil, bg: nil }
      open = false

      scan(str) do |segment|
        case segment
        in [:text, text]
          next if text.empty?

          out << open_span(state) unless open || empty_state?(state)
          open = true unless empty_state?(state)
          out << CGI.escape_html(text)
        in [:sgr, codes]
          if open
            out << "</span>"
            open = false
          end
          apply(state, codes)
        end
      end

      out << "</span>" if open
      out
    end

    # Yields [:text, "..."] and [:sgr, [int, ...]] segments in order.
    def scan(str)
      pos = 0
      str.scan(SGR) do
        match = Regexp.last_match
        if match.begin(0) > pos
          yield [:text, str[pos...match.begin(0)]]
        end
        codes = match[1].to_s.split(";").map { |c| c.empty? ? 0 : c.to_i }
        codes = [0] if codes.empty?
        yield [:sgr, codes]
        pos = match.end(0)
      end
      yield [:text, str[pos..]] if pos < str.length
    end

    def apply(state, codes)
      i = 0
      while i < codes.length
        code = codes[i]
        case code
        when 0
          state[:bold] = false
          state[:italic] = false
          state[:underline] = false
          state[:fg] = nil
          state[:bg] = nil
        when 1 then state[:bold] = true
        when 3 then state[:italic] = true
        when 4 then state[:underline] = true
        when 22 then state[:bold] = false
        when 23 then state[:italic] = false
        when 24 then state[:underline] = false
        when 30..37, 90..97
          state[:fg] = FG[code]
        when 39
          state[:fg] = nil
        when 40..47
          state[:bg] = BG[code]
        when 49
          state[:bg] = nil
        end
        i += 1
      end
    end

    def empty_state?(state)
      !state[:bold] && !state[:italic] && !state[:underline] && state[:fg].nil? && state[:bg].nil?
    end

    def open_span(state)
      classes = []
      classes << "ansi-bold" if state[:bold]
      classes << "ansi-italic" if state[:italic]
      classes << "ansi-underline" if state[:underline]
      classes << "ansi-fg-#{state[:fg]}" if state[:fg]
      classes << "ansi-bg-#{state[:bg]}" if state[:bg]
      %(<span class="#{classes.join(" ")}">)
    end
  end
end
