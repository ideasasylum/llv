# frozen_string_literal: true

require_relative "test_helper"

class AnsiTest < Minitest::Test
  def test_strip_removes_all_sgr_codes
    raw = "\e[1m\e[36mPodiaSubscription Count (0.6ms)\e[0m  \e[1m\e[34mSELECT 1\e[0m"
    assert_equal "PodiaSubscription Count (0.6ms)  SELECT 1", Llv::Ansi.strip(raw)
  end

  def test_to_html_wraps_segments_in_spans_with_classes
    html = Llv::Ansi.to_html("\e[1m\e[36mfoo\e[0m bar")
    assert_match %r{<span class="[^"]*ansi-bold[^"]*ansi-fg-cyan[^"]*">foo</span>}, html
    assert_match(/<\/span> bar\z/, html)
  end

  def test_to_html_escapes_html_entities
    html = Llv::Ansi.to_html("\e[1m<a>\e[0m & \"quoted\"")
    refute_includes html, "<a>"
    assert_includes html, "&lt;a&gt;"
    assert_includes html, "&amp;"
    assert_includes html, "&quot;"
  end

  def test_to_html_returns_plain_text_when_no_sgr
    assert_equal "hello", Llv::Ansi.to_html("hello")
  end

  def test_to_html_handles_reset_in_middle
    html = Llv::Ansi.to_html("\e[31mred\e[0mplain\e[34mblue\e[0m")
    assert_match %r{<span class="ansi-fg-red">red</span>plain<span class="ansi-fg-blue">blue</span>}, html
  end

  def test_truncate_leaves_short_strings_alone
    raw = "\e[1m\e[36mshort\e[0m"
    assert_equal raw, Llv::Ansi.truncate(raw, 10)
  end

  def test_truncate_preserves_sgr_state_at_cut
    raw = "\e[1m\e[36mhello world\e[0m"
    out = Llv::Ansi.truncate(raw, 5)
    # visible portion should be "hell…" — 5 printable chars, ending with an
    # ellipsis, with SGR opened and closed.
    assert_equal 5, Llv::Ansi.strip(out).length
    assert_includes Llv::Ansi.strip(out), "…"
    assert_includes out, "\e[1m"
    assert_includes out, "\e[36m"
    assert out.end_with?("\e[0m"), "expected final reset, got: #{out.inspect}"
  end

  def test_truncate_keeps_sgr_codes_emitted_before_the_cut
    # All the colour codes appear before any visible chars — they should all
    # show up in the output so the colour state is correct at the truncation.
    raw = "\e[1m\e[36m\e[42mxxxxxxxx\e[0m"
    out = Llv::Ansi.truncate(raw, 3)
    assert_equal 3, Llv::Ansi.strip(out).length
    assert_includes out, "\e[1m"
    assert_includes out, "\e[36m"
    assert_includes out, "\e[42m"
  end
end
