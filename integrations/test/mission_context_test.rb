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
