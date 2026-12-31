# frozen_string_literal: true
require "minitest/autorun"
require "tmpdir"
require "open3"
require_relative "../shared/lib/engram_agent"

class MissionContextTest < Minitest::Test
  RUNTIMES = ["../shared", "../../plugins/engram/scripts/shared"].map { |dir| File.expand_path(dir, __dir__) }.freeze
  GOALS = "## GOAL SHEET, May\nShip one release.\n### Measure\nVerify the signature.\n"
  ACTIVE = "## Release\n**Status:** ACTIVE\n**Goal:** One build\nInternal draft\n"
  FIRST = "<goal-sheet>\n#{GOALS.strip}\n</goal-sheet>"
  LEDGER = "<mission-ledger>\nACTIVE MISSIONS (resolve work against these names and aliases before starting):\n\n" \
           "## Release\n**Status:** ACTIVE\n**Goal:** One build\n\n" \
           "If this work matches none, record the matching mission in the configured source.\n</mission-ledger>"

  def test_every_order_of_optional_sections
    other = "## GOAL SHEETS\nNeighbor\n## Separate\n**Status:** PAUSED\n"
    later = "## GOAL SHEET\nSecond\n"
    parts = [GOALS, later, ACTIVE, other]
    (0..parts.size).each do |count|
      parts.permutation(count) do |ordered|
        goal = ordered.find { |section| [GOALS, later].include?(section) }
        expected = []
        expected << "<goal-sheet>\n#{goal.strip}\n</goal-sheet>" if goal
        expected << LEDGER if ordered.include?(ACTIVE)
        assert_equal expected.join("\n\n"), EngramAgent.mission_sections(ordered.join), "First goal sheet precedes active missions"
      end
    end
  end

  def test_heading_and_section_boundaries
    assert_equal FIRST, EngramAgent.mission_sections("Preamble\n" + GOALS + "## Other\nPrivate\n")
    assert_equal FIRST, EngramAgent.mission_sections(GOALS + "##\tNext\nPrivate\n")
    assert_equal FIRST, EngramAgent.mission_sections(GOALS.sub("## ", "##\t"))
    assert_equal "", EngramAgent.mission_sections("### GOAL SHEET\n## goal sheet\n## GOAL SHEET2\n")
    assert_equal "<goal-sheet>\n## GOAL SHEET\n</goal-sheet>", EngramAgent.mission_sections("## GOAL SHEET")
    marked = "## GOAL SHEET\n**Status:** ACTIVE\n"
    assert_equal "<goal-sheet>\n#{marked.strip}\n</goal-sheet>", EngramAgent.mission_sections(marked)
  end

  def invoke(program, payload = nil)
    args = [program]
    args << "session-start" if payload
    out, err, status = Open3.capture3(@env, *args, stdin_data: JSON.generate(payload), chdir: @home, unsetenv_others: true)
    assert_equal [0, ""], [status.exitstatus, err]
    out
  end

  def test_the_goal_sheet_and_its_path_are_utf8_without_a_locale
    Dir.mktmpdir do |home|
      file = File.join(home, "café.md")
      body = "## GOAL SHEET\nOpen the café.\n"
      expected = "<goal-sheet>\n#{body.strip}\n</goal-sheet>\n"
      RUNTIMES.each do |root|
        cmd = File.join(root, "bin/mission-inject-hook")
        [nil, "C", "en_US.UTF-8"].each do |locale|
          env = {"HOME" => home, "PATH" => ENV.fetch("PATH"), "ENGRAM_MISSIONS_FILE" => file}
          env["LC_ALL"] = locale if locale
          call = lambda do
            out, err, status = Open3.capture3(env, cmd, chdir: home, unsetenv_others: true)
            [status.exitstatus, out, err]
          end
          File.binwrite(file, body)
          assert_equal [0, expected, ""], call.call, "Read the goal sheet without relying on a locale"
          skipped = [0, "", "engram-agent: mission injection skipped: EncodingError: invalid UTF-8 in mission input\n"]
          env["ENGRAM_MISSIONS_FILE"] = file.b + "\xff".b
          assert_equal skipped, call.call
          env["ENGRAM_MISSIONS_FILE"] = file
          File.binwrite(file, body.b + "\xff".b)
          assert_equal skipped, call.call
          File.binwrite(file, body)
          assert_equal [0, expected, ""], call.call
        end
      end
    end
  end

  def test_the_first_character_past_the_sheet_limit_is_marked
    frame = "<goal-sheet>\n## GOAL SHEET\n\n</goal-sheet>"
    count = 4096 - frame.length
    notice = "\nRead the full goal sheet in ENGRAM_MISSIONS_FILE. [clipped]"
    [count - 1, count, count + 1].each do |size|
      markdown = "## GOAL SHEET\n" + "é" * size + "\n"
      expected = size > count ? "é" * (count - notice.length) + notice : "é" * size
      sheet = "<goal-sheet>\n## GOAL SHEET\n#{expected}\n</goal-sheet>"
      assert_equal sheet, EngramAgent.mission_sections(markdown), "Keep the goal sheet within its limit"
      assert_equal sheet + "\n\n" + LEDGER, EngramAgent.mission_sections(markdown + ACTIVE)
    end
  end

  def session_text(root, codex, source)
    payload = {"cwd" => @home, "session_id" => "sample", "source" => source}
    payload["transcript_path"] = File.join(@home, "sessions/2026/01/02/rollout-example.jsonl") if codex
    out = invoke(File.join(root, "bin/engram-agent"), payload)
    return out.chomp unless codex
    event = JSON.parse(out).fetch("hookSpecificOutput")
    assert_equal "SessionStart", event.fetch("hookEventName")
    event.fetch("additionalContext")
  end

  def in_session
    Dir.mktmpdir do |dir|
      @home = File.join(dir, "josé")
      FileUtils.mkdir_p(File.join(@home, ".agents/memories"))
      sync = File.join(@home, "engram")
      File.write(sync, "#!/bin/sh\ntest \"$*\" = 'sync --quiet'\n")
      File.chmod(0700, sync)
      path = File.join(@home, "missions.md")
      @env = {"HOME" => @home, "PATH" => ENV.fetch("PATH"), "ENGRAM_BIN" => sync,
              "ENGRAM_LEDGER" => @home, "ENGRAM_MISSIONS_FILE" => path, "ENGRAM_READER_NAME" => "Zoë"}
      yield path
    end
  end

  def test_both_session_clients_join_accented_parts_in_every_locale
    in_session do |path|
      RUNTIMES.product([false, true]).each do |root, codex|
        checkpoint = File.join(@home, codex ? ".codex" : ".claude", "checkpoints/sample.md")
        [nil, "C", "en_US.UTF-8"].each do |locale|
          @env["LC_ALL"] = locale
          File.write(path, "## GOAL SHEET\nOpen the café.\n" + ACTIVE)
          text = session_text(root, codex, "startup")
          assert_includes text, "for Zoë"
          if codex
            assert_includes text, "# Memory Index"
          else
            assert_equal 1, Dir.glob(File.join(@home, ".claude/projects/*/memory/MEMORY.md")).size
          end
          assert_includes text, "Open the café.\n</goal-sheet>\n\n" + LEDGER
          assert text.end_with?("Checkpoint file for this session: #{checkpoint}")
          File.write(path, ACTIVE.sub("One build", "Open the café"))
          text = session_text(root, codex, "startup")
          assert_includes text, LEDGER.sub("One build", "Open the café")
          refute_includes text, "<goal-sheet>"
        end
      end
    end
  end

  def test_a_long_index_cannot_hide_the_goal_or_checkpoint_path
    parts = {index: "i" * 300, reminder: "reader".b, sheet: FIRST, active: LEDGER,
             checkpoint: "Résumé".b, path: "/josé/sample.md".b}
    tail = ["reader", FIRST, LEDGER, "Résumé", "/josé/sample.md"].join("\n\n")
    full = "i" * 300 + "\n\n" + tail
    assert_equal full, EngramAgent.session_text(parts, full.length)
    assert_equal full, EngramAgent.session_text(parts, full.length + 1)
    note = "\n[engram context clipped] Read the full index in the engram ledger."
    clipped = "i" * (299 - note.length) + note + "\n\n" + tail
    assert_equal clipped, EngramAgent.session_text(parts, full.length - 1)
    assert EngramAgent.session_text(parts, tail.length).end_with?(tail)
    assert_equal "", EngramAgent.session_text(parts, 0)
    assert_equal "�", EngramAgent.display_text("\xff".b)
    assert_equal "Résumé".b, parts[:checkpoint]
  end

  def test_clipping_uses_complete_markers_and_a_complete_heading
    ending = "\nRead the full goal sheet in ENGRAM_MISSIONS_FILE. [clipped]\n</goal-sheet>"
    heading = "<goal-sheet>\n## GOAL SHEET"
    minimum = heading.length + ending.length
    long = heading + "x" * 100
    ["", "[clipped]", "[clipped]"].each_with_index do |expected, i|
      assert_equal expected, EngramAgent.fit_part(long, 8 + i, ending)
    end
    assert_equal "[clipped]", EngramAgent.fit_part(long, minimum - 1, ending)
    assert_equal heading + ending, EngramAgent.fit_part(long, minimum, ending)
    assert_equal heading + "x" + ending, EngramAgent.fit_part(long, minimum + 1, ending)
    ordinary = "\n[engram context clipped]"
    assert_equal "[clipped]", EngramAgent.fit_part(long, ordinary.length - 1, ordinary)
    assert_equal ordinary, EngramAgent.fit_part(long, ordinary.length, ordinary)
  end

  def test_the_restored_checkpoint_counts_characters_before_clipping
    [5999, 6000, 6001].each do |count|
      body = "é" * count
      expected = count > 6000 ? "é" * 6000 + " …[clipped]" : body
      assert_equal expected, EngramAgent.clip(body.b, 6000), "Decode the checkpoint before counting"
    end
    assert_equal "é�", EngramAgent.clip("é".b + "\xff".b, 6000)
  end

  def test_large_goal_preserves_active_missions_and_checkpoint
    in_session do |path|
      File.write(path, "## GOAL SHEET\n" + "é" * 28_000 + "\n" + ACTIVE)
      [false, true].each do |codex|
        checkpoint = File.join(@home, codex ? ".codex" : ".claude", "checkpoints/sample.md")
        FileUtils.mkdir_p(File.dirname(checkpoint))
        File.binwrite(checkpoint, "Résumé: ".b + "c" * 5_600 + "\xff".b)
        @env["LC_ALL"] = "C"
        text = session_text(RUNTIMES.first, codex, "compact")
        assert_operator(codex ? text.bytesize : text.length, :<=, codex ? 10_000 : 9999)
        assert_includes text, "[clipped]\n</goal-sheet>\n\n" + LEDGER
        assert_includes text, "Résumé: " + "c" * 5_600 + "�"
        assert text.end_with?("Checkpoint file for this session: #{checkpoint}")
        assert_equal 9999, text.length unless codex
        assert_includes text, "Read the full goal sheet in ENGRAM_MISSIONS_FILE."
        @env["ENGRAM_CONTEXT_MAX_CHARS"] = "7500"
        shorter = session_text(RUNTIMES.first, codex, "compact")
        assert_operator shorter.length, :<=, 7500
        assert_operator shorter.bytesize, :<=, 10_000 if codex
        assert_includes shorter, "[clipped]\n</goal-sheet>\n\n" + LEDGER
        assert_includes shorter, "Résumé: " + "c" * 5_600 + "�"
        assert shorter.end_with?("Checkpoint file for this session: #{checkpoint}")
        @env.delete("ENGRAM_CONTEXT_MAX_CHARS")
        startup = session_text(RUNTIMES.first, codex, "startup")
        refute_includes startup, "<post-compaction-checkpoint>"
        assert_includes startup, LEDGER
      end
    end
  end

  def test_the_default_session_limit_with_a_full_index
    in_session do |path|
      File.write(path, ACTIVE + GOALS)
      page = File.join(@home, ".agents/memories/20261001101500_sample.md")
      File.write(page, "---\nid: 20261001101500\ntitle: #{"m" * 24_000}\n---\nshort body\n")
      text = session_text(RUNTIMES.first, true, "startup")
      assert_equal 10_000, text.bytesize
      assert_includes text, "[engram context clipped]"
      assert_includes text, FIRST + "\n\n" + LEDGER
      assert text.end_with?("Checkpoint file for this session: #{@home}/.codex/checkpoints/sample.md")
    end
  end

  def test_a_large_ledger_keeps_every_heading_with_the_sheet_and_checkpoint
    in_session do |path|
      headings = (1..22).map { |number| "## Work #{number}" }
      details = headings.map { |heading| "#{heading}\n**Status:** ACTIVE\n**Goal:** " + "x" * 1090 + "\n" }.join
      File.write(path, "## GOAL SHEET\nFocus on the first goal.\n" + "g" * 9600 + "\n" + details)
      @env["LC_ALL"] = "C"
      direct = invoke(File.join(RUNTIMES.first, "bin/mission-inject-hook"))
      assert_includes direct, "x" * 1090
      [false, true].each do |codex|
        checkpoint = File.join(@home, codex ? ".codex" : ".claude", "checkpoints/sample.md")
        FileUtils.mkdir_p(File.dirname(checkpoint))
        File.write(checkpoint, "Resume work.\n" + "c" * 5900)
        text = session_text(RUNTIMES.first, codex, "compact")
        assert_operator(codex ? text.bytesize : text.length, :<=, codex ? 10_000 : 9999)
        assert_includes text, "<goal-sheet>\n## GOAL SHEET\nFocus on the first goal."
        assert_includes text, "</goal-sheet>\n\n<mission-ledger>"
        assert_equal headings, text.lines.grep(/^## Work /).map(&:strip), "Keep every active mission heading"
        assert_includes text, "ACTIVE MISSIONS [clipped]"
        assert_includes text, "Read the full mission details in ENGRAM_MISSIONS_FILE."
        assert_includes text, "Resume work.\n" + "c" * 5900
        assert text.end_with?("Checkpoint file for this session: #{checkpoint}")
        File.write(checkpoint.sub(/\.md\z/, ".auto.md"), "d" * 6000)
        both = session_text(RUNTIMES.first, codex, "compact")
        assert_operator(codex ? both.bytesize : both.length, :<=, codex ? 10_000 : 9999)
        assert_includes both, "Focus on the first goal."
        assert_equal headings, both.lines.grep(/^## Work /).map(&:strip)
        assert_includes both, "Resume work."
        assert both.end_with?("Checkpoint file for this session: #{checkpoint}")
      end
    end
  end

  def test_all_sheet_edges_through_both_session_clients
    in_session do |path|
      frame = "<goal-sheet>\n## GOAL SHEET\n\n</goal-sheet>"
      note = "\nRead the full goal sheet in ENGRAM_MISSIONS_FILE. [clipped]"
      [4095, 4096, 4097, 40_000].each do |length|
        body = "é" * (length - frame.length)
        File.write(path, "## GOAL SHEET\n#{body}\n" + ACTIVE)
        content = length <= 4096 ? body : body[0, 4096 - frame.length - note.length] + note
        expected = "<goal-sheet>\n## GOAL SHEET\n#{content}\n</goal-sheet>"
        [false, true].each do |codex|
          text = session_text(RUNTIMES.first, codex, "startup")
          assert_includes text, expected + "\n\n" + LEDGER, "Keep the exact sheet at each client limit"
          assert_operator(codex ? text.bytesize : text.length, :<=, codex ? 10_000 : 9999)
        end
      end
    end
  end

  def test_character_and_byte_limits_are_independent
    parts = {index: "", reminder: "", sheet: "", active: "", checkpoint: "", path: ""}
    [9999, 10_000, 10_001].each do |size|
      text = "a" * size
      result = EngramAgent.session_text(parts.merge(index: text), 24_000, codex: true)
      assert_equal [size, 10_000].min, result.bytesize, "Codex has its own final byte"
      assert_equal size > 10_000, result.include?("[engram context clipped]")
    end
    [9998, 9999, 10_000].each do |length|
      text = "é" * length
      result = EngramAgent.session_text(parts.merge(index: text), 24_000)
      assert_equal [length, 9999].min, result.length
      assert_equal length > 9999, result.include?("[engram context clipped]")
    end
    [9999, 10_000, 10_001, 10_002].each do |bytes|
      text = "é" * (bytes / 2) + "x" * (bytes % 2)
      result = EngramAgent.session_text(parts.merge(index: text), 24_000, codex: true)
      assert result.valid_encoding?
      assert_equal bytes > 10_000, result.include?("[engram context clipped]")
      assert_equal text, result if bytes <= 10_000
      assert_includes 9999..10_000, result.bytesize
    end
  end

  def test_a_multibyte_ledger_crosses_only_the_codex_byte_limit
    details = ACTIVE.sub("One build", "é" * 5100)
    active = EngramAgent.mission_sections(details)
    parts = {index: "", reminder: "Read this.", sheet: FIRST, active: active,
             checkpoint: "", path: "/example/checkpoint.md"}
    complete = [parts[:reminder], FIRST, active, parts[:path]].join("\n\n")
    assert_equal complete, EngramAgent.session_text(parts, 24_000)
    compact = EngramAgent.session_text(parts, 24_000, codex: true)
    assert_includes compact, "ACTIVE MISSIONS [clipped]"
    assert_includes compact, "## Release\n"
    assert_includes compact, FIRST
    assert compact.end_with?(parts[:path])
    assert_equal complete, EngramAgent.session_text(parts, 24_000)
  end

  def test_each_reserved_preview_counts_characters
    [255, 256, 257].each do |length|
      frame = "<goal-sheet>\n## GOAL SHEET\n\n</goal-sheet>"
      sheet = frame.sub("\n\n") { "\n" + "é" * (length - frame.length) + "\n" }
      checkpoint = "R" + "é" * (length - 1)
      parts = {index: "", reminder: "", sheet: sheet, active: "", checkpoint: checkpoint, path: "/unit/file"}
      overview = EngramAgent.session_outline(parts, 9999, 10_000)
      [:sheet, :checkpoint].each do |key|
        text = overview.fetch(key)
        assert_equal [length, 256].min, text.length
        assert_equal length > 256, text.include?("[clipped]")
        assert_equal parts.fetch(key), text if length <= 256
      end
      full = [sheet, checkpoint, parts[:path]].join("\n\n")
      assert_equal full, EngramAgent.session_text(parts.to_a.reverse.to_h, 24_000, codex: true)
    end
  end

  def test_the_last_heading_that_fits_and_an_oversized_heading
    prefix = "<mission-ledger>\nACTIVE MISSIONS [clipped]\nRead the full mission details in ENGRAM_MISSIONS_FILE.\n"
    note = prefix + "</mission-ledger>"
    parts = {index: "", reminder: "Read the card.", sheet: FIRST, checkpoint: "Resume.", path: "/unit/file"}
    [false, true].product(["a", "é"]).each do |codex, letter|
      block = prefix + "\n## #{letter}\n</mission-ledger>"
      exact = [parts[:reminder], FIRST, block, parts[:checkpoint], parts[:path]].join("\n\n")
      space = codex ? 10_000 - exact.bytesize : 9999 - exact.length
      [0, 1, 40_000].each do |extra|
        title = "## " + letter + "x" * (space + extra)
        ledger = EngramAgent.mission_sections("#{title}\n**Status:** ACTIVE\n**Plan:** Today\n")
        expected = extra.zero? ? prefix + "\n#{title}\n</mission-ledger>" : note
        complete = [parts[:reminder], FIRST, expected, parts[:checkpoint], parts[:path]].join("\n\n")
        text = EngramAgent.session_text(parts.merge(active: ledger), 24_000, codex: codex)
        assert_equal complete, text, "A full heading list or a visible location for the active missions"
      end
      assert_includes EngramAgent.session_text(parts.merge(active: LEDGER), 24_000, codex: codex), LEDGER
    end
  end

  def test_restored_work_remains_visible_when_the_heading_list_nearly_fills_the_client
    [true, false].each do |codex|
      # With the location, other blocks and separators this leaves 30 or 31 characters.
      title = "## " + "h" * 9720
      ledger = EngramAgent.mission_sections("#{title}\n**Status:** ACTIVE\n**Plan:** Today\n")
      parts = {index: "", reminder: "Read the card.", sheet: FIRST, active: ledger,
               checkpoint: "Resume the saved work." + "x" * 5000, path: "/unit/file"}
      text = EngramAgent.session_text(parts, 24_000, codex: codex)
      assert_includes text, "Resume the saved work."
      assert_includes text, "Read the full mission details in ENGRAM_MISSIONS_FILE."
      assert_includes text, FIRST
      assert text.end_with?(parts[:path])
    end
  end

  def test_configured_home_relative_missions_and_accented_index_entries
    in_session do |path|
      file = File.join(@home, "sesión.md")
      File.write(file, GOALS + ACTIVE)
      config = File.join(@home, ".config/engram/agent.env")
      FileUtils.mkdir_p(File.dirname(config))
      File.write(config, "ENGRAM_MISSIONS_FILE=~/sesión.md\nENGRAM_READER_NAME=Zoë\n")
      page = File.join(@home, ".agents/memories/20261010000000_record.md")
      File.write(page, "---\nid: 20261010000000\ntitle: Éclair\n---\nRenée\n")
      @env.delete("ENGRAM_READER_NAME")
      @env.delete("ENGRAM_MISSIONS_FILE")
      RUNTIMES.product([nil, "C", "en_US.UTF-8"], [true, false]).each do |root, locale, codex|
        @env["LC_ALL"] = locale
        text = session_text(root, codex, "startup")
        assert_includes text, FIRST
        assert_includes text, "for Zoë"
        if codex
          assert_includes text, "Éclair"
        else
          index = Dir.glob(File.join(@home, ".claude/projects/*/memory/MEMORY.md")).fetch(0)
          assert_includes File.read(index), "Éclair"
          generated = File.join(File.dirname(index), "20261010000000-record.md")
          assert_includes File.read(generated), "Renée"
        end
      end
      File.write(path, ACTIVE)
      @env["ENGRAM_MISSIONS_FILE"] = path
      assert_equal LEDGER + "\n", invoke(File.join(RUNTIMES.first, "bin/mission-inject-hook"))
    end
  end

  def test_a_relative_project_finds_the_accented_repository_in_every_locale
    RUNTIMES.product([nil, "C", "en_US.UTF-8"]).each do |root, locale|
      in_session do |path|
        @env["CLAUDE_PROJECT_DIR"] = "."
        @env["LC_ALL"] = locale
        File.write(path, GOALS)
        view = File.join(@home, ".claude/projects", File.realpath(@home).tr("/", "-"), "memory/MEMORY.md")
        refute File.exist?(view)
        assert_includes session_text(root, false, "startup"), FIRST
        assert_includes File.read(view), "# Memory Index"
      end
    end
  end

  def test_hook_input_is_utf8_before_the_json_parser_converts_its_encoding
    event = {"cwd" => "/sample/café", "session_id" => "sample", "source" => "compact"}
    json = JSON.method(:parse)
    convert = ->(input) { json.call(input.encode(Encoding::UTF_8)) }
    JSON.stub(:parse, convert) do
      read = lambda do |bytes|
        input = bytes.dup.force_encoding(Encoding::US_ASCII)
        STDIN.stub(:read, input) { EngramAgent.read_payload }
      end
      assert_equal event, read.call(JSON.generate(event)), "Preserve a named session in an ASCII launch"
      ["", "{", "[]", "null", "{\"cwd\":\"\xff\"}".b].each do |bad|
        assert_equal({}, read.call(bad))
        assert_equal event, read.call(JSON.generate(event))
      end
    end
  end

  def test_the_same_accented_request_reaches_checkpoint_restore_and_stop
    in_session do
      @env["LC_ALL"] = "C"
      path = File.join(@home, ".codex/checkpoints/sample.md")
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "Resume café.")
      request = JSON.generate("cwd" => @home, "session_id" => "sample",
                              "transcript_path" => File.join(@home, "sessions/2026/01/02/rollout-sample.jsonl"))
      RUNTIMES.product([["checkpoint", "restore"], ["reflect"]]).each do |root, args|
        program = File.join(root, "bin/engram-agent")
        out, err, status = Open3.capture3(@env, program, *args, stdin_data: request, chdir: @home, unsetenv_others: true)
        assert_equal [0, ""], [status.exitstatus, err]
        if args.first == "reflect"
          assert_equal({"continue" => true}, JSON.parse(out))
        else
          result = JSON.parse(out).fetch("hookSpecificOutput")
          assert_equal "SessionStart", result.fetch("hookEventName")
          assert_includes result.fetch("additionalContext"), "Resume café."
        end
      end
    end
  end

  def test_the_two_distributions_and_both_session_formats
    files = RUNTIMES.map { |root| File.binread(File.join(root, "lib/engram_agent.rb")) }
    assert_equal files.first, files.last
    Dir.mktmpdir do |home|
      @home = home
      FileUtils.mkdir_p(File.join(home, ".agents/memories"))
      path = File.join(home, "missions.md")
      sync = File.join(home, "engram")
      File.write(sync, "#!/bin/sh\ntest \"$*\" = 'sync --quiet'\n")
      File.chmod(0700, sync)
      RUNTIMES.each do |root|
        @env = { "HOME" => home, "PATH" => ENV.fetch("PATH"), "ENGRAM_BIN" => sync, "ENGRAM_LEDGER" => home }
        program = File.join(root, "bin/mission-inject-hook")
        agent = File.join(root, "bin/engram-agent")
        FileUtils.rm_f(path)
        assert_equal "", invoke(program)
        @env["ENGRAM_MISSIONS_FILE"] = path
        assert_equal "", invoke(program)
        File.write(path, "")
        assert_equal "", invoke(program)
        File.write(path, GOALS)
        assert_equal FIRST + "\n", invoke(program)
        File.write(path, ACTIVE + GOALS)
        expected = FIRST + "\n\n" + LEDGER
        assert_equal expected + "\n", invoke(program)
        payload = { "cwd" => home, "session_id" => "sample" }
        assert_includes invoke(agent, payload), expected
        payload["transcript_path"] = File.join(home, "sessions/2026/01/02/rollout-sample.jsonl")
        result = JSON.parse(invoke(agent, payload)).fetch("hookSpecificOutput")
        assert_equal "SessionStart", result.fetch("hookEventName")
        assert_includes result.fetch("additionalContext"), expected
        File.write(path, ACTIVE)
        plain = JSON.parse(invoke(agent, payload)).dig("hookSpecificOutput", "additionalContext")
        assert_includes plain, LEDGER
        refute_includes plain, "<goal-sheet>"
        payload.delete("transcript_path")
        without_sheet = invoke(agent, payload)
        assert_includes without_sheet, LEDGER
        refute_includes without_sheet, "<goal-sheet>"
      end
    end
  end
end
